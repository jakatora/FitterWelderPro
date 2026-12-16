import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../config/backend_config.dart';
import '../config/feature_flags.dart';
import '../feedback/redact.dart' show truncateUtf16;
import 'api_client.dart';
import 'account_service.dart';
import 'legal_consent.dart';
import 'premium_service.dart';
import 'user_profile.dart';

part 'weld_game.dart';

// Public chat for Fitter Welder Pro. Polls the Railway backend at
// /api/fitter/chat — no accounts; device_id + install secret identify the
// install (nagłówki X-Device-Id / X-Install-Secret), nickname signs messages.
// MVP keeps it simple: 4 hardcoded rooms (the same set the backend exposes),
// HTTP polling for new messages (8s while a room is open), POST to send.
//
// Podpis pod wiadomością bierzemy z profilu (imię i nazwisko) — patrz
// [getNickname]. Nie ma osobnej ksywki i nie zapisujemy jej w
// SharedPreferences: jedno źródło prawdy zamiast kopii, która rozjeżdża się
// po pierwszej zmianie nazwy.
//
// Tożsamość autora (nowy backend, 2026-09-24): cudze wiadomości przychodzą z
// `author_id` (nieodwracalny pseudonim) zamiast surowego device_id, a własne
// rozpoznajemy po polu `mine`. Stary backend tych pól nie zna — wtedy
// porównujemy device_id jak dotąd. Obie wersje działają z tym samym kodem.
//
// Blokowanie autorów jest lokalne — patrz services/blocked_users.dart.

class ChatRoom {
  final String id;
  final String namePl;
  final String nameEn;
  final String descPl;
  final String descEn;
  const ChatRoom({
    required this.id,
    required this.namePl,
    required this.nameEn,
    required this.descPl,
    required this.descEn,
  });

  factory ChatRoom.fromJson(Map<String, dynamic> j) => ChatRoom(
        id: j['id'] as String,
        namePl: j['pl'] as String? ?? j['id'] as String,
        nameEn: j['en'] as String? ?? j['id'] as String,
        descPl: j['desc_pl'] as String? ?? '',
        descEn: j['desc_en'] as String? ?? '',
      );
}

class BoardQuestion {
  final bool canSelect;
  final ChatMessage? answer;
  const BoardQuestion({required this.canSelect, this.answer});

  static BoardQuestion? parse(Object? raw, String room) {
    if (!room.startsWith('thread-') || raw is! Map<String, dynamic>) return null;
    final value = raw['answer'];
    final answer = value is Map<String, dynamic> && value['room'] == room
        ? ChatMessage.fromJson(value)
        : null;
    return BoardQuestion(canSelect: raw['can_select'] == true, answer: answer);
  }
}

class ChatMessageBatch {
  final List<ChatMessage> messages;
  final DateTime? retainedSince;
  final bool supportsIdCursor;
  final BoardQuestion? question;
  final CommunityScore? score;
  final String? visibility;
  final bool replaceHistory;
  const ChatMessageBatch(this.messages,
      {this.retainedSince, this.supportsIdCursor = false, this.question, this.score,
      this.visibility, this.replaceHistory = false});
}

class ChatMessage {
  final int id;
  final String room;

  /// Stary backend: surowy device_id autora. Nowy backend: dla cudzych
  /// wiadomości = [authorId], dla własnych = surowy device_id czytelnika.
  final String deviceId;

  /// Stabilny pseudonim autora (`a_` + 32 hex) — `null` na starym backendzie.
  final String? authorId;

  /// `true` = wiadomość czytelnika. `null`, gdy serwer tego pola nie odsyła
  /// (stary backend) — wtedy rozstrzyga porównanie device_id.
  final bool? mine;

  final String nickname;
  final Map<String, dynamic>? professionalProfile;
  final String text;
  final DateTime createdAt;
  final int flags;
  final int likes;
  final int comments;
  final bool liked;
  final bool hasPhoto;
  final bool isQuestion;
  final bool isWeld;
  final bool answered;
  const ChatMessage({
    required this.id,
    required this.room,
    required this.deviceId,
    required this.nickname,
    required this.text,
    required this.createdAt,
    required this.flags,
    this.hasPhoto=false,
    this.isQuestion = false,
    this.isWeld = false,
    this.answered = false,
    this.likes=0, this.comments=0, this.liked=false,
    this.authorId,
    this.professionalProfile,
    this.mine,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> j) {
    final author = j['author_id'];
    final mine = j['mine'];
    return ChatMessage(
      id: j['id'] as int,
      room: j['room'] as String,
      deviceId: j['device_id'] as String,
      authorId: author is String && author.isNotEmpty ? author : null,
      mine: mine is bool ? mine : null,
      nickname: j['nickname'] as String,
      professionalProfile: j['professional_profile'] is Map
          ? Map<String, dynamic>.from(j['professional_profile'] as Map)
          : null,
      text: j['text'] as String,
      createdAt:
          DateTime.tryParse(j['created_at'] as String? ?? '') ?? DateTime.now(),
      flags: j['flags'] as int? ?? 0,
      hasPhoto:j['has_photo'] == true,
      isQuestion: j['is_question'] == true,
      isWeld: j['is_weld'] == true,
      answered: j['answered'] == true,
      likes:j['likes'] as int? ?? 0, comments:j['comments'] as int? ?? 0, liked:j['liked'] == true,
    );
  }

  ChatMessage withActivity(Map<String,dynamic> activity) => ChatMessage(
    id:id,room:room,deviceId:deviceId,nickname:nickname,text:text,createdAt:createdAt,flags:flags,
    isQuestion: isQuestion, isWeld: isWeld,
    answered: activity['answered'] as bool? ?? answered,
    hasPhoto:hasPhoto,authorId:authorId,mine:mine,professionalProfile:professionalProfile,
    likes:activity['likes'] as int,comments:activity['comments'] as int,liked:activity['liked'] as bool,
  );

  /// Klucz blokady: `author_id`, a na starym backendzie device_id.
  String get blockKey => authorId ?? deviceId;

  /// Czy to wiadomość czytelnika. Kolejność: pole `mine` od serwera,
  /// potem `author_id` z rejestracji, na końcu porównanie device_id (stary
  /// backend). Pusty [myDeviceId] nigdy nie pasuje — inaczej przed
  /// wczytaniem tożsamości wszystko wyglądałoby na własne.
  bool isMine({required String myDeviceId, String? myAuthorId}) {
    final fromServer = mine;
    if (fromServer != null) return fromServer;
    if (myAuthorId != null && authorId != null && authorId == myAuthorId) {
      return true;
    }
    return myDeviceId.isNotEmpty && deviceId == myDeviceId;
  }
}

/// Dlaczego zapis na czacie (wiadomość, zgłoszenie) się nie udał.
enum ChatFailure {
  accountRequired,

  /// 429 — limit wiadomości/zgłoszeń. Czekać, nie ponawiać od razu.
  rateLimited,

  /// 400/422 — treść odrzucona (link, niedozwolone słowo, zły format).
  rejected,

  /// 401/400 `INSTALL_SECRET_*` — serwer nie uznał tej instalacji.
  installSecret,

  /// Brak sieci / timeout.
  offline,

  /// 5xx i wszystko inne — warto ponowić.
  server,
}

/// Mapuje wyjątek z [ChatService] na [ChatFailure]. Surowy wyjątek zostaje
/// dla `debugPrint` — użytkownik dostaje tylko zrozumiały komunikat.
ChatFailure classifyChatError(Object error) {
  if (error is AccountException) return ChatFailure.accountRequired;
  if (error is ApiException) {
    if (error.isInstallSecretError) return ChatFailure.installSecret;
    if (error.statusCode == 429) return ChatFailure.rateLimited;
    if (error.statusCode == 400 || error.statusCode == 422) {
      return ChatFailure.rejected;
    }
    return ChatFailure.server;
  }
  if (error is SocketException ||
      error is TimeoutException ||
      error is http.ClientException) {
    return ChatFailure.offline;
  }
  return ChatFailure.server;
}

class ChatService {
  ChatService._();
  static final ChatService instance = ChatService._();

  void _requireChatSession(AccountService account, int revision) {
    if (!identical(account, AccountService.instance) ||
        account.sessionRevision != revision) {
      throw AccountException(
          'Sesja zmieniła się. Spróbuj ponownie. / Session changed. Please try again.');
    }
  }

  Future<Map<String, dynamic>> _accountError(
      Object error, AccountService account, int revision) async {
    _requireChatSession(account, revision);
    if (error is ApiException &&
        error.statusCode == 401 &&
        !error.isInstallSecretError) {
      await account.invalidateSession();
      throw AccountException(
          'Sesja wygasła. Zaloguj się ponownie / Session expired. Sign in again.');
    }
    throw error;
  }

  /// Default rooms used while the network call hasn't returned yet (e.g.
  /// first open). The backend returns the same set; we keep this list in
  /// sync so the UI has something to show offline.
  static const List<ChatRoom> standardRooms = [
    ChatRoom(
      id: 'general',
      namePl: 'Ogólny',
      nameEn: 'General',
      descPl: 'Wszystko o robocie, pytania, śmieszki.',
      descEn: 'Anything goes — questions, banter, war stories.',
    ),
    ChatRoom(
      id: 'welding',
      namePl: 'Spawanie',
      nameEn: 'Welding',
      descPl: 'WPS-y, parametry, materiały, NDT, kalibracja.',
      descEn: 'WPS, parameters, materials, NDT, calibration.',
    ),
    ChatRoom(
      id: 'fitting',
      namePl: 'Montaż rurociągów',
      nameEn: 'Pipe fitting',
      descPl: 'Iso, prefabrykacja, montaż, supporty.',
      descEn: 'Isometric work, prefab, erection, supports.',
    ),
    ChatRoom(
      id: 'jobs',
      namePl: 'Praca / brygady',
      nameEn: 'Jobs / crews',
      // Bez „wymiany CV": czat jest publiczny, a polityka prosi, żeby nie
      // publikować telefonów ani adresów. Kontakt — prywatnymi kanałami.
      descPl: 'Szukam ekipy, szukam roboty. Kontakt ustalcie prywatnie — '
          'bez telefonów i adresów na czacie.',
      descEn: 'Looking for a crew or for work. Swap contact details '
          'privately — no phone numbers or addresses in chat.',
    ),
  ];

  /// The account owns the public display name; older guest profiles stay local.
  Future<String> getNickname() async {
    final accountName = AccountService.instance.chatDisplayName;
    if (accountName != null) return accountName;
    final profile = await UserProfileService.instance.get();
    final full = profile?.fullName.trim() ?? '';
    if (full.length >= 2) {
      return truncateUtf16(full, kFullNameMaxLength);
    }
    // Bramka przed czatem (widgets/community_gate.dart) wymusza imię i
    // nazwisko, więc tutaj trafiamy tylko po awarii odczytu profilu — wtedy
    // nie blokujemy czatu.
    await PremiumService.instance.init();
    final id = PremiumService.instance.deviceId;
    final suffix =
        id.length >= 4 ? id.substring(id.length - 4).toUpperCase() : 'XXXX';
    return 'Monter $suffix';
  }

  /// Fetch the canonical rooms list from the backend (with the fallback list
  /// returned immediately on first call so the UI doesn't flash empty).
  Future<List<ChatRoom>> listRooms() async {
    if (!BackendConfig.chatBackendLive) return standardRooms;
    final body = await ApiClient.instance.getJson(
      BackendConfig.chatRooms,
      timeout: const Duration(seconds: 8),
    );
    final rooms = body['rooms'];
    if (rooms is! List) throw const FormatException('Missing room list.');
    return [
      for (final item in rooms) ChatRoom.fromJson(item as Map<String, dynamic>),
    ];
  }

  /// Fetch messages for [room]. If [sinceIso] is provided, returns only
  /// newer ones (used by the polling loop on the room screen). Without
  /// [sinceIso] returns the last 50 messages.
  Future<List<ChatMessage>> listMessages(String room,
      {String? sinceIso, int limit = 100}) async =>
      (await listMessageBatch(room, sinceIso: sinceIso, limit: limit)).messages;

  Future<ChatMessageBatch> listMessageBatch(String room,
      {String? sinceIso, int? afterId, int? beforeId, String? visibility, int limit = 100}) async {
    if (!BackendConfig.chatBackendLive) return const ChatMessageBatch([]);
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    await account.load();
    _requireChatSession(account, revision);
    // Nagłówki tożsamości: dzięki nim nowy backend odsyła `mine` i surowy
    // device_id przy NASZYCH wiadomościach. Do pokoju wchodzi się tylko przez
    // bramkę zgody (community_gate.dart), więc nic nie wychodzi przed zgodą.
    final headers = {
      ...await PremiumService.instance.authHeaders(),
      ...await account.headers()
    };
    _requireChatSession(account, revision);
    final body = await ApiClient.instance
        .getJson(
          BackendConfig.chatMessages,
          query: {
            'room': room,
            'limit': '${math.min(limit, 200)}',
            if (room == 'board' && beforeId == null && account.account != null) 'score': '1',
            if (sinceIso != null) 'since': sinceIso,
            if (afterId != null) 'after_id': '$afterId',
            if (afterId != null && visibility != null && room != 'board')
              'visibility': visibility,
            if (beforeId != null) 'before_id': '$beforeId',
          },
          headers: headers,
          timeout: const Duration(seconds: 8),
        )
        .catchError((Object error) => _accountError(error, account, revision));
    _requireChatSession(account, revision);
    final raw = body['messages'] as List<dynamic>? ?? const [];
    final messages = raw
        .map((j) => ChatMessage.fromJson(j as Map<String, dynamic>))
        .toList();
    // Comments share the chat transport. A chat retention marker must
    // never remove a board post or its replies from an open screen.
    final cutoff = room == 'board' || room.startsWith('thread-')
        ? null
        : body['retained_since'];
    final marker = body['visibility'];
    if (marker != null &&
        (marker is! String || !RegExp(r'^[0-9a-f]{16}$').hasMatch(marker))) {
      throw const FormatException('Invalid visibility marker');
    }
    final replace = body['replace_history'] == true;
    if (replace && (room == 'board' || afterId == null ||
        marker == null || body['messages'] is! List)) {
      throw const FormatException('Invalid history replacement');
    }
    return ChatMessageBatch(messages,
        visibility: marker as String?,
        replaceHistory: replace,
        score: body['score'] is Map<String, dynamic> ? CommunityScore.fromJson(body['score']) : null,
        question: BoardQuestion.parse(body['question'], room),
        retainedSince: cutoff is String ? DateTime.tryParse(cutoff)?.toUtc() : null,
        supportsIdCursor: body['cursor_version'] == 1);
  }

  /// Nowy klucz idempotencji (UUID v4) — jeden na wiadomość albo zgłoszenie.
  static String newIdempotencyKey() => const Uuid().v4();

  /// Wysyła wiadomość. [idempotencyKey] identyfikuje TĘ wiadomość: ApiClient
  /// ponawia po timeoucie z tym samym kluczem, a ekran przy „Ponów" podaje
  /// klucz nieudanej próby — serwer (deduplikacja 24 h per urządzenie) nie
  /// zapisze jej drugi raz, nawet gdy pierwsza próba jednak doszła.
  Future<ChatMessage> postMessage({
    required String room,
    required String text,
    Uint8List? photo,
    bool isQuestion = false,
    ({int amps, String process})? weld,
    String? idempotencyKey,
  }) async {
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    await account.load();
    _requireChatSession(account, revision);
    if (account.account == null) {
      throw AccountException(
          'Zaloguj się w Profil → Konto / Sign in under Profile → Account');
    }
    final fullName = account.chatDisplayName;
    if (fullName == null) {
      throw AccountException('Uzupełnij nazwę w Profil → Konto / Add a display name under Profile → Account');
    }
    final nick = truncateUtf16(fullName, kFullNameMaxLength);
    final headers = {
      ...await PremiumService.instance.authHeaders(),
      ...await account.headers()
    };
    _requireChatSession(account, revision);
    final deviceId = PremiumService.instance.deviceId;
    _requireChatSession(account, revision);
    final body = await ApiClient.instance
        .postJson(
          weld != null ? '/api/fitter/chat/board/welds' : isQuestion
              ? '/api/fitter/chat/board/questions'
              : photo == null ? BackendConfig.chatMessages : '/api/fitter/chat/board/photo-posts',
          body: {
            'room': room,
            'device_id': deviceId,
            'nickname': nick,
            'text': text,
            if (photo != null) 'photo': base64Encode(photo),
            if (weld != null) ...{'process':weld.process, 'amps':weld.amps},
          },
          headers: {
            ...headers,
            kIdempotencyKeyHeader: idempotencyKey ?? newIdempotencyKey(),
          },
          timeout: Duration(seconds: photo == null ? 8 : 35),
        )
        .catchError((Object error) => _accountError(error, account, revision));
    _requireChatSession(account, revision);
    return ChatMessage.fromJson(body['message'] as Map<String, dynamic>);
  }

  Future<BoardQuestion> chooseAnswer(int postId, int? next, int? expected) async {
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    final headers = {
      ...await PremiumService.instance.authHeaders(),
      ...await account.headers(),
    };
    _requireChatSession(account, revision);
    final body = await ApiClient.instance.postJson(
      '/api/fitter/chat/board/$postId/answer',
      body: {'answer_id': next, 'expected_id': expected},
      headers: headers,
    ).catchError((Object error) => _accountError(error, account, revision));
    _requireChatSession(account, revision);
    final result = BoardQuestion.parse(body['question'], 'thread-$postId');
    if (result == null || result.answer?.id != next) {
      throw const FormatException('Answer not confirmed');
    }
    return result;
  }

  Future<Map<String,dynamic>> setPostLike(int id, bool liked) async {
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    final headers = await account.headers();
    _requireChatSession(account, revision);
    final result=await ApiClient.instance.postJson('/api/fitter/chat/board/$id/like',body:{'liked':liked},headers:headers);
    _requireChatSession(account, revision);
    return result;
  }

  Future<void> deletePost(int id) async {
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    final headers = {...await PremiumService.instance.authHeaders(), ...await account.headers()};
    _requireChatSession(account, revision);
    await ApiClient.instance.deleteJson('${BackendConfig.chatMessages}/$id',headers:headers);
    _requireChatSession(account, revision);
  }

  /// Zgłasza wiadomość do moderacji. Rzuca przy niepowodzeniu — ekran mówi
  /// wtedy, że zgłoszenie nie doszło (wcześniej błąd był połykany, a monter
  /// widział „Zgłoszono." także wtedy, gdy nic nie dotarło na serwer).
  Future<void> report(int messageId, {String? idempotencyKey}) async {
    if (!BackendConfig.chatBackendLive) throw StateError('Chat offline');
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    await account.load();
    _requireChatSession(account, revision);
    final headers = {
      ...await PremiumService.instance.authHeaders(),
      ...await account.headers()
    };
    _requireChatSession(account, revision);
    final deviceId = PremiumService.instance.deviceId;
    final result = await ApiClient.instance
        .postJson(
          BackendConfig.chatReport,
          body: {'id': messageId, 'device_id': deviceId},
          headers: {...headers, kIdempotencyKeyHeader: idempotencyKey ?? newIdempotencyKey()},
          timeout: const Duration(seconds: 8),
        )
        .catchError((Object error) => _accountError(error, account, revision));
    _requireChatSession(account, revision);
    if (result['ok'] != true) throw const FormatException('Report not confirmed');
  }

  /// Rejestruje sekret instalacji na serwerze — ale TYLKO wtedy, gdy monter
  /// ma profil i zaakceptował bieżące zasady czatu. Bez zgody nic nie wychodzi
  /// z telefonu. Wołane przy starcie aplikacji (main.dart) i przy wejściu na
  /// czat (ChatScreen). Zwraca `null`, gdy nic nie wysłano. Nigdy nie rzuca.
  Future<DeviceRegistration?> registerDeviceIfConsented() async {
    if (!kCommunityEnabled || !BackendConfig.chatBackendLive) return null;
    try {
      final account = AccountService.instance;
      final revision = account.sessionRevision;
      await UserProfileService.instance.get();
      await LegalConsent.instance.load();
      bool canRegister() =>
          account.sessionRevision == revision &&
          LegalConsent.instance.isAccepted &&
          (account.chatDisplayName != null || UserProfileService.instance.hasProfile);
      if (!canRegister()) return null;
      final result = await PremiumService.instance.registerDevice(canRegister: canRegister);
      return result == DeviceRegistration.cancelled ? null : result;
    } catch (e) {
      // registerDevice sam nie rzuca; to łapie awarię odczytu profilu/zgody.
      return null;
    }
  }
}
