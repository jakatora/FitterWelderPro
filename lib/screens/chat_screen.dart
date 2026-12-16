import '../widgets/field_caption.dart';
import '../widgets/local_record_scope.dart' show LocalRecordSession;
import '../widgets/board_draft_recovery.dart';
import 'trade_following_screen.dart';
import 'message_glossary_screen.dart';
import '../widgets/trade_avatar.dart';
import 'community_activity_screen.dart';
import 'product_feedback_screen.dart';
import 'trade_contacts_screen.dart';
import '../services/trade_contacts.dart';
import '../services/board_photo.dart';
import '../widgets/account_session_popup.dart' show showOwnerBoundDialog, ownerBoundPageRoute;
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import '../services/board_post_draft.dart';
import '../widgets/workshop_app_bar.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/workspace_body.dart';
import '../config/app_links.dart';
import '../config/backend_config.dart';
import '../i18n/app_language.dart';
import '../widgets/number_field.dart' show numberInputFormatters, numberKeyboard;
import '../services/blocked_users.dart';
import '../services/api_client.dart' show ApiException;
import '../services/chat_service.dart';
import '../services/content_filter.dart';
import '../services/premium_service.dart';
import '../utils/haptic.dart';
import '../utils/community_time.dart';
import '../utils/search_text.dart';
import '../widgets/community_gate.dart';
import 'account_screen.dart';
import '../services/board_bookmarks.dart';
import '../database/local_record_owner.dart';
import '../services/account_service.dart';
import '../services/trade_fields.dart';
import '../theme/app_theme.dart' show kMinTapTarget, kTextMut;

part 'community_board_screen.dart';
part 'weld_game.dart';

Future<void> openActivityPost(BuildContext context,int id) async {
  final batch=await ChatService.instance.listMessageBatch('board',beforeId:id+1,limit:1);
  if (!context.mounted || !activityRouteActive(context)) {
    throw StateError('Notification route is no longer active');
  }
  final post=batch.messages.where((m)=>m.id==id && !BlockedUsers.instance.isBlockedAny([m.authorId,m.deviceId])
    && !ReportedMessages.instance.isReported(m.id)).firstOrNull;
  if(post==null){
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(context.tr(pl:'Wpis jest niedostępny.',en:'Post unavailable.'))));
    return;
  }
  await Navigator.push(context,MaterialPageRoute(builder:(_)=>_RoomView(post:post,
    room:ChatRoom(id:'thread-$id',namePl:'Komentarze',nameEn:'Comments',descPl:'',descEn:''))));
}

// Public chat (Fitter Welder Pro). Two-screen flow:
//   1. ChatScreen — list of rooms
//   2. _RoomView  — messages + compose for the selected room
// Polling every 8s while a room is on-screen; on send the message is
// optimistically appended so the user sees immediate feedback even before
// the backend confirms (the next poll will dedup against id).

const _kAccent =
    Color(0xFF715078); // purple accent — distinct from premium gold
// P3-13 — chevron polish (brighter than _kTextMut so the affordance reads
// under workshop fluorescents) + brighter edit-nickname icon.

// Kolory tekstu w dymkach — publiczne, bo pilnuje ich test kontrastu
// (test/screens/chat_message_actions_test.dart, WCAG AA ≥ 4,5:1). Fiolet
// akcentu (#AB47BC) na karcie miał 3,7:1, a kTextMut na własnym dymku 3,3:1.

/// Tło własnego dymka: fiolet akcentu w 50% na tle ekranu.
const Color kChatMineBubble = Color(0x80AB47BC);

/// Podpis autora nad cudzą wiadomością (≈ 7,4:1 na karcie).
const Color kChatAuthorName = Color(0xFFCE93D8);

/// Godzina we własnym dymku (≈ 6,9:1 na fiolecie).
const Color kChatTimeOnMine = Color(0xFFD9CCE0);

/// Godzina w cudzym dymku (≈ 5,5:1 na karcie).
const Color kChatTimeOnOthers = kTextMut;

// Podpis pod wiadomością pochodzi z profilu (imię i nazwisko). Nie ma osobnej,
// dowolnie zmiennej ksywki — nie ma więc czego walidować. Kto chce zmienić to,
// co widzą inni, robi to w jednym miejscu: w profilu.

// P1-42 — 30s heartbeat throttle while the app is in background. When the
// Timer fires AppLifecycleState.paused we instead schedule a single
// poll at most every 30s so we keep up with light traffic without
// draining a backgrounded phone.
const Duration _kBackgroundHeartbeat = Duration(seconds: 30);

class ChatScreen extends StatefulWidget {
  final Future<List<ChatRoom>> Function()? loadRooms;

  const ChatScreen({super.key, this.loadRooms});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  List<ChatRoom>? _rooms;
  bool _loading = true;
  bool _failed = false;
  bool _usingStandardRooms = false;
  int _directoryRequest = 0;

  @override
  void initState() {
    super.initState();
    // Wejście na czat = moment na powiązanie sekretu instalacji z device_id
    // (POST /device/register). Tylko po zgodzie na zasady — sprawdza to
    // registerDeviceIfConsented. Stary backend (404) i brak sieci: po cichu.
    unawaited(ChatService.instance.registerDeviceIfConsented());
    unawaited(AccountService.instance.load().catchError((Object _) {}));
    _loadRooms();
  }

  Future<void> _loadRooms() async {
    final request = ++_directoryRequest;
    setState(() { _loading = true; _failed = false; });
    try {
      final rooms = await (widget.loadRooms?.call() ?? ChatService.instance.listRooms());
      if (!mounted || request != _directoryRequest) return;
      setState(() {
        _rooms = rooms;
        _usingStandardRooms = false;
        _loading = false;
      });
    } catch (error) {
      debugPrint('ChatScreen.loadRooms error: ${error.runtimeType}');
      if (!mounted || request != _directoryRequest) return;
      setState(() {
        if (_rooms == null && widget.loadRooms == null) {
          _rooms = ChatService.standardRooms;
          _usingStandardRooms = true;
        }
        _failed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (!BackendConfig.chatBackendLive) {
      return _ChatComingSoon();
    }
    final identity = ListenableBuilder(
      listenable: AccountService.instance,
      builder: (_, __) {
        final name = AccountService.instance.chatDisplayName;
        if (name == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(
            context.tr(pl: 'Piszesz jako $name', en: 'Posting as $name'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        );
      },
    );
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context, feedbackId: 'chat',
        backgroundColor: colors.surface,
        title: Text(context.tr(pl: 'Czat', en: 'Chat')),
        actions: [
          IconButton(
            icon: Icon(Icons.person_outline, color: colors.onSurface),
            tooltip: context.tr(pl: 'Twój profil', en: 'Your profile'),
            onPressed: _openProfile,
          ),
        ],
      ),
      body: WorkspaceBody(maxWidth: 776, child: _loading && _rooms == null
          ? const Center(child: CircularProgressIndicator())
          : _failed && (_rooms?.isEmpty ?? true)
              ? _ErrorRetry(onRetry: _loadRooms)
              : RefreshIndicator(
                  onRefresh: _loadRooms,
                  child: (_rooms?.isEmpty ?? true)
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.all(24),
                          children: [
                            identity,
                            const SizedBox(height: 48),
                            Icon(Icons.forum_outlined,
                                color: colors.onSurfaceVariant, size: 40),
                            const SizedBox(height: 16),
                            Text(
                              context.tr(
                                  pl: 'Brak dostępnych pokojów',
                                  en: 'No rooms available'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: colors.onSurface),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              context.tr(
                                  pl: 'Spróbuj odświeżyć listę za chwilę.',
                                  en: 'Try refreshing the list in a moment.'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 14, color: colors.onSurfaceVariant),
                            ),
                            const SizedBox(height: 16),
                            Center(
                              child: OutlinedButton.icon(
                                onPressed: _loadRooms,
                                icon: const Icon(Icons.refresh),
                                label: Text(context.tr(
                                    pl: 'Odśwież listę', en: 'Refresh list')),
                              ),
                            ),
                          ],
                        )
                      : ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            identity,
                            if (_failed) Padding(
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Semantics(liveRegion:true, child:Text(
                                  _usingStandardRooms
                                    ? context.tr(pl:'Nie udało się pobrać aktualnej listy. Widać standardowe pokoje.', en:'Could not load the current list. Showing the standard rooms.')
                                    : context.tr(pl:'Nie udało się odświeżyć listy. Widać ostatnio pobrane pokoje.', en:'Could not refresh the list. Showing the last loaded rooms.'),
                                  style:TextStyle(color:colors.onSurfaceVariant),
                                )),
                                TextButton.icon(onPressed:_loadRooms,icon:const Icon(Icons.refresh),label:Text(context.tr(pl:'Spróbuj ponownie',en:'Retry'))),
                              ]),
                            ),
                            for (final room in _rooms!)
                              _RoomTile(
                                name: context.language == AppLanguage.pl ? room.namePl : room.nameEn,
                                desc: context.language == AppLanguage.pl ? room.descPl : room.descEn,
                                onTap: () => _openRoom(room),
                              ),
                          ],
                        ),
                )),
    );
  }

  Future<void> _openRoom(ChatRoom room) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => _RoomView(room: room)),
    );
  }

  /// Tożsamość na czacie edytuje się w profilu — nie ma osobnej ksywki.
  Future<void> _openProfile() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AccountScreen()),
    );
    if (mounted) setState(() {});
  }
}

class _ChatComingSoon extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context, feedbackId: 'chat',
        backgroundColor: colors.surface,
        title: ListenableBuilder(
            listenable: AccountService.instance,
            builder: (_, __) =>
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(context.tr(pl: 'Czat', en: 'Chat'),
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w700)),
                  if (AccountService.instance.account?['displayName']
                      case final String name when name.trim().isNotEmpty)
                    Text(
                        name,
                        style: const TextStyle(fontSize: 12),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                ])),
      ),
      body: WorkspaceBody(maxWidth: 620, child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.forum_outlined, size: 56, color: actionColor),
              const SizedBox(height: 16),
              Text(
                context.tr(pl: 'Czat wkrótce', en: 'Chat coming soon'),
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: colors.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                context.tr(
                  pl: 'Backend nie jest jeszcze włączony.',
                  en: 'Backend is not yet enabled.',
                ),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
      )),
    );
  }
}

class _ErrorRetry extends StatelessWidget {
  final VoidCallback onRetry;
  const _ErrorRetry({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off, color: colors.onSurfaceVariant, size: 40),
            const SizedBox(height: 12),
            Text(
              context.tr(
                  pl: 'Brak połączenia z czatem', en: 'Chat unreachable'),
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: colors.onSurface),
            ),
            const SizedBox(height: 4),
            Text(
              context.tr(
                pl: 'Sprawdź połączenie internetowe i spróbuj ponownie.',
                en: 'Check your internet connection and try again.',
              ),
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: Text(context.tr(pl: 'Spróbuj ponownie', en: 'Retry')),
            ),
          ],
        ),
      ),
    );
  }
}

class _RoomTile extends StatelessWidget {
  final String name;
  final String desc;
  final VoidCallback onTap;
  const _RoomTile(
      {required this.name, required this.desc, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    // Margines NA ZEWNĄTRZ InkWell — wcześniej był w środku i rozlew
    // dotknięcia wychodził poza kartę.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            Haptic.tap();
            onTap();
          },
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: actionColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.tag, color: actionColor, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: colors.onSurface)),
                      const SizedBox(height: 2),
                      Text(desc,
                          style: TextStyle(
                              fontSize: 12, color: colors.onSurfaceVariant, height: 1.3)),
                    ],
                  ),
                ),
                // P3-13 — brighter chevron so the affordance reads off the card.
                Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Room view ────────────────────────────────────────────────────────────

class _RoomView extends StatefulWidget {
  final ChatRoom room;
  final ChatMessage? post;
  const _RoomView({required this.room, this.post});

  @override
  State<_RoomView> createState() => _RoomViewState();
}

class _RoomViewState extends State<_RoomView> with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _ctrl = TextEditingController();
  Timer? _copyFeedback;
  final List<ChatMessage> _messages = [];
  // P1-42 — composite (id + createdAt-iso) seen-set so identical-timestamp
  // burst posts from different ids still dedupe correctly even if the
  // backend recycles ids or returns the same message across two polls.
  final Set<String> _seenKeys = <String>{};
  bool _loading = true;
  bool _sending = false;
  bool _supportsIdCursor = false;
  int _lastFetchedId = 0;

  /// Treść i klucz idempotencji ostatniej NIEUDANEJ wysyłki — patrz [_send].
  String? _draftOwner;
  String? _pendingText;
  String? _pendingKey;
  VoidCallback? _retrySend;
  AccountService? _pendingAccount;
  int? _pendingRevision;
  late final AccountService _observedAccount;
  late int _observedAccountRevision;

  /// Bramka imienia i zasad jest właśnie na ekranie — drugie stuknięcie
  /// „Wyślij" nie może otworzyć jej drugi raz.
  bool _gating = false;
  // P3-13 — polling loading dot in AppBar. Goes true around each poll so the
  // user can see "the app is alive and watching the channel".
  bool _polling = false;
  int _messageRequestSequence = 0;
  int _lastAppliedMessageRequest = 0;
  bool _pollFailed = false;
  final _postGone = ValueNotifier(false);
  String? _visibility;
  // A full snapshot can race with a locally confirmed send. Preserve only
  // those confirmations, never rows from a superseded poll.
  final _confirmedDuringRead = <String, int>{};
  ChatMessage? _dictionarySource;
  ValueNotifier<bool>? _dictionaryGone;

  bool _stillVisible(ChatMessage original) {
    bool same(ChatMessage m) => m.id == original.id && m.room == original.room &&
        m.text == original.text && m.createdAt == original.createdAt;
    final selected = _pickedReply;
    return !_postGone.value && (_visibleMessages.any(same) ||
        (selected != null && same(selected)));
  }

  void _checkDictionary() {
    final original = _dictionarySource;
    if (original != null && !_stillVisible(original)) {
      _dictionaryGone?.value = true;
    }
  }

  bool _retireThread(Object error) {
    if (widget.post == null || error is! ApiException || error.statusCode != 404) {
      return false;
    }
    _postGone.value = true;
    _checkDictionary();
    _confirmedDuringRead.clear();
    setState(() {
      _lastAppliedMessageRequest = ++_messageRequestSequence;
      _messages.clear();
      _seenKeys.clear();
      _updateQuestion(null);
      _retrySend = null;
      _pendingText = null;
      _pendingKey = null;
      _pendingAccount = null;
      _pendingRevision = null;
      _polling = _sending = _loading = false;
    });
    return true;
  }

  bool _retentionConfirmed = false;
  BoardQuestion? _question;
  bool _choosingAnswer = false;
  bool _answerOnly = false;

  ChatMessage? get _pickedReply {
    final answer = _question?.answer;
    if (answer == null ||
        BlockedUsers.instance.isBlockedAny([answer.authorId, answer.deviceId]) ||
        ReportedMessages.instance.isReported(answer.id)) {
      return null;
    }
    return answer;
  }

  void _updateQuestion(BoardQuestion? next) {
    _question = next;
    if (_pickedReply == null) _answerOnly = false;
  }

  Future<void> _selectReply(ChatMessage reply) async {
    final state = _question;
    final post = widget.post;
    if (state == null || post == null || !state.canSelect ||
        _choosingAnswer || _isMine(reply) || reply.room != widget.room.id) {
      return;
    }
    final revision = _observedAccountRevision;
    final expected = state.answer?.id;
    final next = expected == reply.id ? null : reply.id;
    setState(() => _choosingAnswer = true);
    try {
      final result = await ChatService.instance.chooseAnswer(post.id, next, expected);
      if (!mounted || _postGone.value || revision != _observedAccountRevision) return;
      setState(() {
        _lastAppliedMessageRequest = ++_messageRequestSequence;
        _polling = false;
        _updateQuestion(result);
        _checkDictionary();
      });
    } catch (error) {
      if (!mounted || revision != _observedAccountRevision) return;
      final conflict = error is ApiException && error.statusCode == 409;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(conflict
            ? context.tr(pl: 'Wybór zmienił się. Sprawdź aktualną odpowiedź.',
                en: 'The selection changed. Check the current answer.')
            : context.tr(pl: 'Nie potwierdzono zmiany. Sprawdź wątek i spróbuj ponownie.',
                en: 'Change not confirmed. Check the thread and try again.')),
      ));
      await _refresh();
    } finally {
      if (mounted && revision == _observedAccountRevision) {
        setState(() => _choosingAnswer = false);
      }
    }
  }
  bool _hasNewMessages = false;
  String? _error;
  Timer? _poller;
  String _myDeviceId = '';
  String? _myAuthorId;
  // P1-42 — lifecycle pause + 30s heartbeat throttle while backgrounded.
  AppLifecycleState _lifecycle = AppLifecycleState.resumed;
  DateTime? _lastBackgroundPoll;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _observedAccount = AccountService.instance;
    _observedAccountRevision = _observedAccount.sessionRevision;
    _observedAccount.addListener(_onAccountChanged);
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  void _onAccountChanged() {
    final revision = _observedAccount.sessionRevision;
    if (!mounted) return;
    final owner = _observedAccount.localOwnerId;
    if (_draftOwner != null && owner != null && _draftOwner != owner) {
      _draftOwner = null;
      _ctrl.clear();
    }
    if (revision == _observedAccountRevision) return;
    if (_postGone.value) _ctrl.clear();
    _observedAccountRevision = revision;
    _copyFeedback?.cancel();
    _copyFeedback = null;
    // Discard responses and per-reader 'mine' flags from the former session.
    _lastAppliedMessageRequest = ++_messageRequestSequence;
    setState(() {
      _messages.clear();
      _seenKeys.clear();
      _retrySend = null;
      _pendingText = null;
      _pendingKey = null;
      _pendingAccount = null;
      _pendingRevision = null;
      _lastFetchedId = 0;
      _visibility = null;
      _confirmedDuringRead.clear();
      _dictionaryGone?.value = true;
      _supportsIdCursor = false;
      _retentionConfirmed = false;
      _updateQuestion(null);
      _choosingAnswer = false;
      _hasNewMessages = false;
      _loading = true;
    });
    unawaited(_refresh(initial: true));
  }

  /// Wiadomości bez tych od zablokowanych autorów. Filtrujemy po stronie
  /// klienta i po identyfikatorze autora (`author_id`, a na starym backendzie
  /// device_id), nie po nazwie — nazwę można zmienić, blokada ma przetrwać.
  ///
  /// Wiadomości zgłoszone z tego telefonu też znikają od razu — serwer ukrywa
  /// je wszystkim dopiero po 3 zgłoszeniach.
  List<ChatMessage> get _visibleMessages => _messages
      .where((m) =>
          !BlockedUsers.instance.isBlockedAny([m.authorId, m.deviceId]) &&
          !ReportedMessages.instance.isReported(m.id))
      .toList();

  /// Własna wiadomość: pole `mine` od serwera, a na starym backendzie
  /// porównanie device_id (patrz [ChatMessage.isMine]).
  bool _isMine(ChatMessage m) =>
      m.isMine(myDeviceId: _myDeviceId, myAuthorId: _myAuthorId);

  Future<void> _bootstrap() async {
    // Pokój otwiera się po bramce zgody, a odpytywanie i tak wysyła
    // identyfikator — tworzymy go (jeśli trzeba) i zapisujemy od razu, żeby
    // porównanie „moje / cudze" nie trafiło na tymczasowy.
    await PremiumService.instance.ensureIdentity();
    if (!mounted) return;
    await BlockedUsers.instance.load();
    if (!mounted) return;
    await ReportedMessages.instance.load();
    if (!mounted) return;
    // P1-43 — read PremiumService.deviceId (NOT nickname) so the isMine
    // check is stable across nickname edits. Guarded against empty in the
    // bubble too.
    _myDeviceId = PremiumService.instance.deviceId;
    _myAuthorId = PremiumService.instance.authorId;
    await _refresh(initial: true);
    if (!mounted) return;
    _poller = Timer.periodic(const Duration(seconds: 8), (_) => _onTick());
  }

  @override
  void didChangeMetrics() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    // Keep the newest message visible only if the user was already at the
    // bottom. Reading older messages must not be interrupted by the keyboard.
    if (position.extentAfter > 24 || position.isScrollingNotifier.value) return;
    final previousPixels = position.pixels;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final current = _scroll.position;
      if (current.isScrollingNotifier.value || current.pixels < previousPixels - 1) return;
      _scroll.jumpTo(current.maxScrollExtent);
    });
  }

  // P1-42 — pause polling on AppLifecycleState.paused, resume on resumed
  // with an immediate delta poll then the regular periodic cadence.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    if (state == AppLifecycleState.resumed) {
      // Fire one immediate catch-up; the periodic Timer keeps running.
      _pollDelta();
    }
  }

  // The 8s Timer always fires; we route through _onTick to skip work when
  // the app is paused/inactive (battery) and throttle background polls to
  // a 30s heartbeat.
  void _onTick() {
    if (!mounted) return;
    if (_lifecycle == AppLifecycleState.paused ||
        _lifecycle == AppLifecycleState.inactive ||
        _lifecycle == AppLifecycleState.hidden) {
      final last = _lastBackgroundPoll;
      if (last != null &&
          DateTime.now().difference(last) < _kBackgroundHeartbeat) {
        return; // throttle: at most one poll per 30 s while backgrounded
      }
      _lastBackgroundPoll = DateTime.now();
    }
    _pollDelta();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _copyFeedback?.cancel();
    _postGone.dispose();
    _observedAccount.removeListener(_onAccountChanged);
    _poller?.cancel();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  // P1-42 — composite key for dedupe: identical-timestamp messages with
  // distinct ids still get through; identical id+timestamp pairs get
  // filtered as duplicates of the same logical post.
  String _keyOf(ChatMessage m) =>
      '${m.id}|${m.createdAt.toUtc().millisecondsSinceEpoch}';

  int _compareMessages(ChatMessage a, ChatMessage b) {
    final byTime = a.createdAt.compareTo(b.createdAt);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  bool _applySnapshot(ChatMessageBatch batch, int request) {
    final cutoff = batch.retainedSince;
    final msgs = batch.messages.where((m) =>
        cutoff == null || !m.createdAt.toUtc().isBefore(cutoff)).toList();
    final firstMessages = _messages.isEmpty && msgs.isNotEmpty;
    setState(() {
      final received = msgs.map(_keyOf).toSet();
      final arrivedDuringRefresh = _messages.where((m) =>
          (_confirmedDuringRead[_keyOf(m)] ?? -1) >= request &&
          !received.contains(_keyOf(m)) &&
          (cutoff == null || !m.createdAt.toUtc().isBefore(cutoff))).toList();
      _confirmedDuringRead.removeWhere((key, started) =>
          started < request || received.contains(key));
      _visibility = batch.visibility;
      _retentionConfirmed = cutoff != null;
      _updateQuestion(batch.question);
      _supportsIdCursor = batch.supportsIdCursor;
      _lastFetchedId = batch.messages.fold<int>(
          0, (highest, message) => message.id > highest ? message.id : highest);
      _messages
        ..clear()
        ..addAll(msgs)
        ..addAll(arrivedDuringRefresh)
        ..sort(_compareMessages);
      // P1-42 — rebuild the composite-key seen-set from scratch on full
      // refresh so we don't grow it unbounded across reconnects.
      _seenKeys
        ..clear()
        ..addAll(_messages.map(_keyOf));
      _checkDictionary();
      if (_messages.isEmpty) _hasNewMessages = false;
      _loading = false;
      _polling = false;
      _pollFailed = false;
      _error = null;
    });
    return firstMessages;
  }

  Future<void> _refresh({bool initial = false}) async {
    if (_postGone.value) return;
    final request = ++_messageRequestSequence;
    if (mounted) setState(() => _polling = true);
    try {
      final batch = await ChatService.instance
          .listMessageBatch(widget.room.id, limit: 100);
      if (!mounted || request < _lastAppliedMessageRequest) return;
      _lastAppliedMessageRequest = request;
      final firstMessages = _applySnapshot(batch, request);
      if (initial || firstMessages) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients ||
              _scroll.position.isScrollingNotifier.value) {
            return;
          }
          _scrollToBottom();
        });
      }
    } catch (e) {
      if (!mounted || request < _lastAppliedMessageRequest) return;
      if (_retireThread(e)) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _polling = false;
        _pollFailed = true;
      });
    }
  }

  void _onScroll() {
    if (!_hasNewMessages || !_scroll.hasClients ||
        _scroll.position.extentAfter > 24) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_hasNewMessages || !_scroll.hasClients ||
          _scroll.position.extentAfter > 24) {
        return;
      }
      setState(() => _hasNewMessages = false);
    });
  }

  Future<void> _pollDelta() async {
    if (!mounted || _postGone.value) return;
    // P1-42 — empty-room first-message: if we have no messages yet, do a
    // full refresh instead of bailing. Otherwise the first post ever made
    // to a brand-new room is invisible until the user pulls-to-refresh.
    if (_messages.isEmpty) {
      await _refresh();
      return;
    }
    final request = ++_messageRequestSequence;
    if (mounted) setState(() => _polling = true);
    // The server filters with created_at > since. Re-read the last
    // millisecond so a second message with the same timestamp is not missed;
    // the composite seen-set below removes messages already displayed.
    final last = _messages.last.createdAt.toUtc()
        .subtract(const Duration(milliseconds: 1)).toIso8601String();
    try {
      final batch = await ChatService.instance.listMessageBatch(widget.room.id,
          sinceIso: last, afterId: _supportsIdCursor ? _lastFetchedId : null,
          visibility: _visibility,
          limit: 100);
      if (!mounted || request < _lastAppliedMessageRequest) return;
      _lastAppliedMessageRequest = request;
      if (batch.replaceHistory) {
        final tail = !_scroll.hasClients || (_scroll.position.extentAfter <= 96 &&
            !_scroll.position.isScrollingNotifier.value);
        _applySnapshot(batch, request);
        if (tail) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _scroll.hasClients &&
                !_scroll.position.isScrollingNotifier.value) {
              _scrollToBottom();
            }
          });
        }
        return;
      }
      if (_visibility != batch.visibility) {
        // Upgrade or failover between API versions. Never merge across revisions.
        await _refresh();
        return;
      }
      final cutoff = batch.retainedSince;
      // A removed selection can mean moderation or deletion. Deltas alone
      // cannot retire a comment that was already on this device.
      if (_question?.answer != null &&
          _question?.answer?.id != batch.question?.answer?.id) {
        await _refresh();
        return;
      }
      // P1-42 — dedupe on composite (id + createdAt) so identical-timestamp
      // burst posts with distinct ids still come through; identical id+ts
      // pairs (the same logical message we already have) get filtered.
      final fresh = batch.messages.where((m) =>
          !_seenKeys.contains(_keyOf(m)) &&
          (cutoff == null || !m.createdAt.toUtc().isBefore(cutoff))).toList();
      final position = _scroll.hasClients ? _scroll.position : null;
      final followLatest = position == null ||
          (position.extentAfter <= 96 && !position.isScrollingNotifier.value);
      final previousOffset = position?.pixels;
      setState(() {
        _retentionConfirmed = cutoff != null;
        _updateQuestion(batch.question);
        if (batch.supportsIdCursor) {
          for (final message in batch.messages) {
            if (message.id > _lastFetchedId) _lastFetchedId = message.id;
          }
        }
        _supportsIdCursor = batch.supportsIdCursor;
        if (followLatest) {
          _hasNewMessages = false;
        } else if (fresh.any((m) =>
            !BlockedUsers.instance.isBlockedAny([m.authorId, m.deviceId]) &&
            !ReportedMessages.instance.isReported(m.id))) {
          _hasNewMessages = true;
        }
        if (cutoff != null) {
          _messages.removeWhere((m) => m.createdAt.toUtc().isBefore(cutoff));
          _seenKeys
            ..clear()
            ..addAll(_messages.map(_keyOf));
        }
        _messages.addAll(fresh);
        _messages.sort(_compareMessages);
        _seenKeys.addAll(fresh.map(_keyOf));
        _confirmedDuringRead.removeWhere((_, started) => started < request);
        _checkDictionary();
        _polling = false;
        _pollFailed = false;
      });
      if (fresh.isNotEmpty && followLatest) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final current = _scroll.position;
          if (current.isScrollingNotifier.value ||
              (previousOffset != null &&
                  (current.pixels - previousOffset).abs() > 1)) {
            return;
          }
          _scrollToBottom();
        });
      }
     } catch (error) {
      if (mounted && request >= _lastAppliedMessageRequest) {
        if (_retireThread(error)) return;
        setState(() {
          _polling = false;
          _pollFailed = true;
        });
      }
    }
  }

  Future<void> _scrollToBottom() async {
    if (!_scroll.hasClients) return;
    final target = _scroll.position.maxScrollExtent;
    await _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    // ListView lazily measures rows, so the estimated end may move during
    // animation. Do not override a gesture that interrupted the animation.
    if (!position.isScrollingNotifier.value &&
        (position.pixels - target).abs() <= 1 && position.extentAfter > 1) {
      _scroll.jumpTo(position.maxScrollExtent);
    }
  }

  Future<void> _send({String? retryText, String? retryDraft, String? retryKey,
      AccountService? retryAccount, int? retryRevision}) async {
    if (!mounted) return;
    bool retryIsCurrent() => retryKey == null ||
        (identical(AccountService.instance, retryAccount) &&
            retryAccount?.sessionRevision == retryRevision &&
            _ctrl.text == retryDraft &&
            _pendingText == retryText && _pendingKey == retryKey);
    void notifyStaleRetry() {
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(context.tr(
        pl: 'Nie ponowiono wiadomości — konto lub oczekująca wiadomość się zmieniły.',
        en: 'Message not retried — the account or pending message changed.',
      ))));
    }
    if (!retryIsCurrent()) {
      notifyStaleRetry();
      return;
    }
    final draftOwner = _draftOwner;
    final draft = retryDraft ?? _ctrl.text;
    final text = retryText ?? draft.trim();
    if (text.isEmpty || _sending) return;
    if (text.length > 400) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
        pl: 'Wiadomość jest za długa. Skróć ją; niektóre emoji liczą się jako kilka znaków.',
        en: 'The message is too long. Shorten it; some emoji count as multiple characters.',
      ))));
      return;
    }
    // Filtr treści obraźliwych — pierwsza z trzech rzeczy, których Apple wymaga
    // przy treściach od użytkowników (obok zgłaszania i blokowania). Zatrzymujemy
    // przy wysyłce, żeby taka wiadomość w ogóle nie trafiła do innych.
    if (ContentFilter.isObjectionable(text)) {
      Haptic.error();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: Theme.of(context).colorScheme.errorContainer,
        content: Text(context.tr(
          pl: 'Ta wiadomość łamie zasady czatu. Bez wyzwisk.',
          en: 'This message breaks the chat rules. No insults.',
        ), style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer)),
        duration: const Duration(seconds: 4),
      ));
      return;
    }
    await AccountService.instance.load();
    if (!mounted) return;
    if (!retryIsCurrent()) {
      notifyStaleRetry();
      return;
    }
    if (AccountService.instance.account == null) {
      if (_gating) return;
      _gating = true;
      try {
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AccountScreen()));
      } finally {
        _gating = false;
      }
      if (!mounted || AccountService.instance.account == null) return;
    }

    // Ostatnia linia obrony przed wysłaniem bez podpisu i bez zasad. Zwykle
    // przepuszcza od razu — wejście na czat (ekran główny) już przeszło
    // bramkę. Łapie wejścia z pominięciem bramki i zmianę zasad (podniesione
    // kLegalVersion) w trakcie sesji.
    if (!hasCommunityAccess) {
      if (_gating) return;
      _gating = true;
      try {
        final ok = await ensureCommunityAccess(context);
        if (!ok || !mounted) return;
      } finally {
        _gating = false;
      }
    }
    if (!retryIsCurrent()) {
      notifyStaleRetry();
      return;
    }
    if (draftOwner != null && draftOwner != AccountService.instance.localOwnerId) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
        pl: 'Zmieniono konto. Napisz nową wiadomość z tego profilu.',
        en: 'The account changed. Write a new message from this profile.',
      ))));
      return;
    }
    if (_sending || _postGone.value) return;
    setState(() {
      _sending = true;
      _retrySend = null;
    });
    // Klucz idempotencji: ta sama treść po nieudanej próbie („Ponów" albo
    // ponowne „Wyślij") idzie z TYM SAMYM kluczem. Jeśli pierwsza próba
    // jednak doszła, serwer zwróci ją zamiast zapisać drugi raz.
    final account = AccountService.instance;
    final accountRevision = account.sessionRevision;
    final sameSession = identical(_pendingAccount, account) &&
        _pendingRevision == accountRevision;
    final key = retryKey ??
        (sameSession && _pendingText == text ? _pendingKey : null) ??
        ChatService.newIdempotencyKey();
    _pendingText = text;
    _pendingKey = key;
    _pendingAccount = account;
    _pendingRevision = accountRevision;
    final offsetAtSend = _scroll.hasClients ? _scroll.position.pixels : null;
    try {
      final msg = await ChatService.instance
          .postMessage(room: widget.room.id, text: text, idempotencyKey: key);
      if (!mounted || _postGone.value) return;
      if (!identical(AccountService.instance, account) ||
          account.sessionRevision != accountRevision) {
        throw StateError('Account changed while sending');
      }
      if (_ctrl.text == draft) {
        _draftOwner = null;
        _ctrl.clear();
      }
      _pendingText = null;
      _pendingKey = null;
      _pendingAccount = null;
      _pendingRevision = null;
      final position = _scroll.hasClients ? _scroll.position : null;
      final movedWhileSending = position != null &&
          (position.isScrollingNotifier.value ||
              (offsetAtSend != null && (position.pixels - offsetAtSend).abs() > 1));
      final offsetAtResponse = position?.pixels;
      var added = false;
      setState(() {
        // Po ponowieniu serwer może odesłać wiadomość, którą odpytywanie
        // zdążyło już pokazać — drugi raz jej nie dokładamy.
        if (_seenKeys.add(_keyOf(msg))) {
          _messages.add(msg);
          _confirmedDuringRead[_keyOf(msg)] = _messageRequestSequence;
          _messages.sort(_compareMessages);
          added = true;
          if (movedWhileSending) _hasNewMessages = true;
        }
        _sending = false;
      });
      if (!movedWhileSending) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final current = _scroll.position;
          if (current.isScrollingNotifier.value ||
              (offsetAtResponse != null && (current.pixels - offsetAtResponse).abs() > 1)) {
            if (added) setState(() => _hasNewMessages = true);
            return;
          }
          _scrollToBottom();
        });
      }
    } catch (e) {
      // Surowy wyjątek tylko do logu — monter dostaje zrozumiały komunikat.
      debugPrint('ChatRoom.send error: $e');
      if (!mounted) return;
      setState(() => _sending = false);
      if (!identical(AccountService.instance, account) ||
          account.sessionRevision != accountRevision) {
        _pendingText = null;
        _pendingKey = null;
        _pendingAccount = null;
        _pendingRevision = null;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
          pl: 'Konto zmieniło się podczas wysyłania. Sprawdź, czy wiadomość dotarła, zanim wyślesz ją ponownie.',
          en: 'The account changed while sending. Check whether the message arrived before sending it again.',
        ))));
        return;
      }
      if (_postGone.value || _retireThread(e)) return;
      // Map the most common reasons (rate limit, banned text, rejected
      // install secret) to actionable messages; everything else falls
      // through to a generic retry hint.
      final failure = classifyChatError(e);
      final String message;
      switch (failure) {
        case ChatFailure.accountRequired:
          message = context.tr(
              pl: 'Sesja wygasła. Naciśnij Wyślij, aby zalogować się ponownie.',
              en: 'Session expired. Tap Send to sign in again.');
        case ChatFailure.rateLimited:
          message = context.tr(
            pl: 'Zwolnij — max 8 wiadomości na minutę.',
            en: 'Slow down — max 8 messages per minute.',
          );
        case ChatFailure.rejected:
          message = context.tr(
            pl: 'Wiadomość odrzucona (link lub niedozwolone słowo). Spróbuj inaczej.',
            en: 'Message rejected (link or banned word). Try rewording.',
          );
        case ChatFailure.installSecret:
          message = _installSecretMessage(context);
        case ChatFailure.offline:
        case ChatFailure.server:
          message = context.tr(
            pl: 'Nie udało się wysłać. Sprawdź połączenie i spróbuj ponownie.',
            en: 'Send failed. Check your connection and try again.',
          );
      }
      // Keep the draft visible. Editing it dismisses this action, so retry
      // can never submit an older text in place of the newly typed message.
      final isRetryable =
          failure == ChatFailure.offline || failure == ChatFailure.server;
      if (isRetryable && _ctrl.text == draft) {
        setState(() {
          _retrySend = () => _send(
              retryText: text, retryDraft: draft, retryKey: key,
              retryAccount: account, retryRevision: accountRevision);
        });
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        duration:
            Duration(seconds: failure == ChatFailure.installSecret ? 10 : 6),
      ));
    }
  }

  /// Przytrzymanie wiadomości daje realny wybór. Apple przy treściach od
  /// użytkowników (wytyczna 1.2) wymaga i zgłaszania treści, i blokowania
  /// osób — apka miała tylko to pierwsze. Monter powiedziałby prościej:
  /// „chcę tego gościa po prostu nie widzieć".
  Future<void> _messageActions(ChatMessage m) async {
    final colors = Theme.of(context).colorScheme;
    final revision = _observedAccountRevision;
    final mine = _isMine(m);

    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: colors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sctx) => SafeArea(
        child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  m.nickname,
                  style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 13,
                      fontWeight: FontWeight.w600),
                ),
              ),
            ),
            if (m.text.trim().isNotEmpty)
              ListTile(
                leading: Icon(Icons.translate, color: colors.primary),
                title: Text(context.tr(pl: 'Przetłumacz terminy', en: 'Translate terms')),
                onTap: () => Navigator.pop(sctx, 'translate'),
              ),
            ListTile(
              leading: Icon(Icons.copy_outlined, color: colors.primary),
              title: Text(context.tr(pl: 'Kopiuj tekst', en: 'Copy text')),
              onTap: () => Navigator.pop(sctx, 'copy'),
            ),
            if (!mine) ...[
              ListTile(
                leading:
                    Icon(Icons.flag_outlined, color: Theme.of(context).colorScheme.tertiary),
                title:
                    Text(context.tr(pl: 'Zgłoś wiadomość', en: 'Report message')),
                subtitle: Text(
                  context.tr(pl: 'Trafi do moderacji', en: 'Sent to moderation'),
                  style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
                ),
                onTap: () => Navigator.pop(sctx, 'report'),
              ),
              ListTile(
                leading: Icon(Icons.block, color: Theme.of(context).colorScheme.error),
                title:
                    Text(context.tr(pl: 'Zablokuj autora', en: 'Block author')),
                subtitle: Text(
                  context.tr(
                      pl: 'Przestaniesz widzieć jego wiadomości',
                      en: 'You stop seeing their messages'),
                  style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
                ),
                onTap: () => Navigator.pop(sctx, 'block'),
              ),
              const SizedBox(height: 8),
            ],
          ],
        )),
      ),
    );

    if (!mounted || _postGone.value || action == null || revision != _observedAccountRevision) return;
    if (!_stillVisible(m)) return;
    if (action == 'translate') {
      final removed = ValueNotifier(false);
      _dictionarySource = m;
      _dictionaryGone = removed;
      try {
        await showMessageGlossary(context, m, unavailable: removed);
      } finally {
        _dictionarySource = null;
        _dictionaryGone = null;
        removed.dispose();
      }
      return;
    }
    if (action == 'copy') {
      try {
        await Clipboard.setData(ClipboardData(text: m.text));
        if (!mounted || revision != _observedAccountRevision) return;
        // Keep the composer available for an immediate paste.
        _copyFeedback?.cancel();
        setState(() {
          _copyFeedback = Timer(const Duration(milliseconds: 1600), () {
            if (mounted) setState(() => _copyFeedback = null);
          });
        });
      } catch (_) {
        if (!mounted || revision != _observedAccountRevision) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(pl: 'Nie udało się skopiować tekstu.', en: 'Could not copy the text.')),
        ));
      }
    } else if (mine) {
      return;
    } else if (action == 'report') {
      await _reportMessage(m);
    } else if (action == 'block') {
      await _blockAuthor(m);
    }
  }

  Future<void> _blockAuthor(ChatMessage m) async {
    final revision = _observedAccountRevision;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        scrollable: true,
        title: Text(context.tr(
            pl: 'Zablokować osobę „${m.nickname}”?', en: 'Block ${m.nickname}?')),
        content: Text(context.tr(
          pl: 'Wiadomości tej osoby zostaną ukryte na tym urządzeniu. '
              'Możesz ją odblokować w swoim profilu. Osoba zablokowana nie dostanie powiadomienia.',
          en: 'You will no longer see their messages. The block stays on your '
              'device. They will not be notified. You can unblock them in your profile.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(dctx).colorScheme.error,
                foregroundColor: Theme.of(dctx).colorScheme.onError),
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(context.tr(pl: 'Zablokuj', en: 'Block')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || revision != _observedAccountRevision) return;
    // Nowy backend: author_id (stabilny pseudonim). Stary: device_id.
    final persisted = await BlockedUsers.instance.block(m.blockKey, m.nickname);
    if (!mounted || revision != _observedAccountRevision) return;
    Haptic.saved();
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(persisted
          ? context.tr(pl: 'Zablokowano osobę „${m.nickname}”.', en: 'Blocked ${m.nickname}.')
          : context.tr(
              pl: 'Zablokowano w tej sesji. Nie udało się zapisać blokady na później.',
              en: 'Blocked for this session. Could not save the block for later.')),
    ));
  }

  Future<void> _reportMessage(ChatMessage m) async {
    final revision = _observedAccountRevision;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        scrollable: true,
        title: Text(context.tr(pl: 'Zgłoś wiadomość', en: 'Report message')),
        content: Text(context.tr(
          pl: 'Po przyjęciu zgłoszenia ukryjemy tę wiadomość na urządzeniu. '
              'Zgłoszenie trafi do kolejki moderacji.',
          en: 'Once your report is received, the message will be hidden '
              'on this device and queued for moderation.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(context.tr(pl: 'Zgłoś', en: 'Report')),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _sendReport(m, revision, ChatService.newIdempotencyKey());
    }
  }

  final _reporting = <(int, int)>{};
  Future<void> _sendReport(ChatMessage m, int revision, String key) async {
    if (!mounted || revision != _observedAccountRevision || !_stillVisible(m) ||
        !_reporting.add((revision, m.id))) {
      return;
    }
    try {
      await ChatService.instance.report(m.id, idempotencyKey: key);
      if (!mounted || revision != _observedAccountRevision) return;
      // Ukrywamy dopiero po przyjęciu zgłoszenia — gdy nie doszło, monter
      // widzi komunikat i wiadomość, którą może zgłosić jeszcze raz.
      final hiddenPersisted = await ReportedMessages.instance.add(m.id);
      if (!mounted || revision != _observedAccountRevision) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(hiddenPersisted
            ? context.tr(
                pl: 'Zgłoszono. Ta wiadomość jest już dla Ciebie ukryta.',
                en: 'Reported. This message is now hidden for you.')
            : context.tr(
                pl: 'Zgłoszono. Wiadomość ukryta w tej sesji; nie udało się zapisać ukrycia na później.',
                en: 'Reported. Hidden for this session; could not save it for later.')),
      ));
    } catch (e) {
      debugPrint('ChatRoom.report error: $e');
      if (!mounted || revision != _observedAccountRevision) return;
      final failure = classifyChatError(e);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        action: failure == ChatFailure.offline || failure == ChatFailure.server
            ? SnackBarAction(
                label: context.tr(pl: 'Ponów', en: 'Retry'),
                onPressed: () {
                  if (mounted && activityRouteActive(context)) {
                    _sendReport(m, revision, key);
                  }
                },
              )
            : null,
        content: Text(switch (failure) {
          ChatFailure.accountRequired => context.tr(
              pl: 'Zaloguj się ponownie w Profil → Konto.',
              en: 'Sign in again under Profile → Account.'),
          ChatFailure.installSecret => _installSecretMessage(context),
          ChatFailure.rateLimited => context.tr(
              pl: 'Wyczerpano dzienny limit zgłoszeń. Spróbuj jutro.',
              en: 'Daily report limit reached. Try tomorrow.',
            ),
          _ => context.tr(
              pl: 'Nie potwierdzono zgłoszenia.',
              en: 'Report not confirmed.',
            ),
        }),
      ));
    } finally {
      _reporting.remove((revision, m.id));
    }
  }

  /// Serwer odrzucił sekret instalacji (401 `INSTALL_SECRET_*`): ktoś inny
  /// podał się za ten identyfikator albo telefon zgubił sekret. Ponowienie nic
  /// nie da, więc mówimy wprost, co zrobić.
  String _installSecretMessage(BuildContext context) => context.tr(
        pl: 'Serwer czatu nie rozpoznał tej instalacji aplikacji i nie przyjął '
            'wiadomości. Uruchom aplikację ponownie. Jeśli to nie pomoże, '
            'napisz do nas: ${AppLinks.supportEmail}.',
        en: 'The chat server did not recognise this app installation and '
            'refused the message. Restart the app. If that does not help, '
            'write to us: ${AppLinks.supportEmail}.',
      );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    final name = context.language == AppLanguage.pl
        ? widget.room.namePl
        : widget.room.nameEn;
    if (_postGone.value) {
      return Scaffold(
        appBar: workshopAppBar(context, title: Text(name)),
        body: SafeArea(child: WorkspaceBody(maxWidth: 560, child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(context.tr(pl: 'Wpis jest już niedostępny.',en: 'This post is no longer available.'),
              style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text(context.tr(pl: 'Nie można dodać komentarza.',en: 'Comments are closed.')),
            if (_ctrl.text.trim().isNotEmpty) ...[
              const SizedBox(height: 20),
              Text(context.tr(pl: 'Możesz skopiować swój tekst przed wyjściem.',
                  en: 'You can copy your text before leaving.')),
              const SizedBox(height: 8),
              SelectableText(_ctrl.text, style: Theme.of(context).textTheme.bodyLarge),
            ],
            const SizedBox(height: 24),
            FilledButton(onPressed: () => Navigator.pop(context),
              child: Text(context.tr(pl: 'Wróć',en: 'Go back'))),
          ],
        ))),
      );
    }
    final picked = _pickedReply;
    final selectedOnly = _answerOnly && picked != null;
    final visibleMessages = selectedOnly ? [picked] : _visibleMessages;
    final notices = <Widget>[
          if (picked != null)
            TextButton.icon(
              key: const ValueKey('question-filter'),
              icon: Icon(selectedOnly ? Icons.forum_outlined : Icons.check_circle_outline),
              onPressed: () => setState(() => _answerOnly = !selectedOnly),
              label: Text(selectedOnly
                  ? context.tr(pl: 'Wszystkie komentarze', en: 'All comments')
                  : context.tr(pl: 'Pokaż wybraną odpowiedź', en: 'Show selected answer')),
            ),
          if (widget.post case final post? when !_pollFailed)
            ListTile(dense:true, title:Text(post.nickname,maxLines:1,overflow:TextOverflow.ellipsis),
              subtitle:Text(post.text.isEmpty && post.hasPhoto ? context.tr(pl: 'Zdjęcie', en: 'Photo') : post.text,maxLines:1,overflow:TextOverflow.ellipsis),
              onTap: () => showDialog<void>(
                context: context,
                useRootNavigator: false,
                builder: (dialog) => ValueListenableBuilder<bool>(
                  valueListenable: _postGone,
                  builder: (context, gone, _) => AlertDialog(
                    title: gone ? null : Text(post.nickname),
                    content: SingleChildScrollView(
                      child: gone
                          ? Text(context.tr(pl: 'Wpis jest już niedostępny.', en: 'This post is no longer available.'))
                          : Column(mainAxisSize: MainAxisSize.min, children: [
                              if (post.hasPhoto) _BoardPhoto(post.id),
                              if (post.text.isNotEmpty) SelectableText(post.text),
                            ]),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog),
                        child: Text(context.tr(pl: 'Zamknij', en: 'Close')),
                      ),
                    ],
                  ),
                ),
              )),
          if (_pollFailed && _messages.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                context.tr(
                  pl: 'Nie udało się odświeżyć wiadomości. Ponawiam próbę automatycznie.',
                  en: 'Could not refresh messages. Trying again automatically.',
                ),
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
            ),
          if (_retentionConfirmed)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                context.tr(
                  pl: 'Wiadomości są cyklicznie usuwane po miesiącu.',
                  en: 'Messages are periodically deleted after one month.',
                ),
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
            ),
    ];
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context, feedbackId: 'chat',
        backgroundColor: colors.surface,
        title: Row(
          children: [
            Icon(Icons.tag, color: actionColor, size: 18),
            const SizedBox(width: 6),
            // Nazwa pokoju przychodzi z serwera — długa nie może przepełnić
            // paska.
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
            ),
            // P3-13 — polling loading dot in AppBar (visible only while a
            // poll is in flight). Tells the user the channel is being
            // watched without dominating the title row.
            if (_polling) ...[
              const SizedBox(width: 10),
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(actionColor),
                ),
              ),
            ],
          ],
        ),
      ),
      body: WorkspaceBody(maxWidth: 920, child: LayoutBuilder(builder: (_, constraints) {
        // When the keyboard takes most of the screen, leave space for the last
        // message. Retention and connection notes remain in the room history.
        final compactRetry = _retrySend != null && constraints.maxHeight < 220;
        final inlineNotices = notices.isNotEmpty &&
            constraints.maxHeight < ((_retrySend == null ? 290 : 420) +
                (picked == null ? 0 : 160));
        final scale = MediaQuery.textScalerOf(context);
        final minimumField = scale.scale(16) * 1.5 + scale.scale(12) * 1.5 + 32;
        final fieldHeight = math.min(constraints.maxHeight - 11,
            math.max(minimumField, constraints.maxHeight * .52));
        return Column(children: [
          if (!inlineNotices) ...notices,
          Expanded(
            child: Stack(children: [
              Positioned.fill(child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null && _messages.isEmpty
                    ? _ErrorRetry(onRetry: () => _refresh(initial: true))
                    : RefreshIndicator(
                        onRefresh: () => _refresh(),
                        // P1-42 — render the empty-room CTA inside a
                        // scrollable so pull-to-refresh keeps working at
                        // zero messages.
                        child: visibleMessages.isEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: [
                                  if (inlineNotices) ...notices,
                                  SizedBox(height: constraints.maxHeight < 290 ? 12 : 80),
                                  // Pokój nie jest pusty, jeśli wszystko
                                  // ukryły blokady i zgłoszenia — „bądź
                                  // pierwszy" wprowadzałoby w błąd.
                                  if (widget.post != null && _messages.isEmpty)
                                    Center(child:Text(context.tr(pl:'Napisz pierwszy komentarz.',en:'Write the first comment.')))
                                  else _EmptyRoomCta(
                                      allHidden: _messages.isNotEmpty),
                                ],
                              )
                            : ListView.builder(
                                key: const Key('chat-message-list'),
                                controller: _scroll,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                itemCount: visibleMessages.length + (inlineNotices ? 1 : 0),
                                itemBuilder: (_, index) {
                                  if (inlineNotices && index == 0) return Column(children: notices);
                                  final i = index - (inlineNotices ? 1 : 0);
                                  final message = visibleMessages[i];
                                  final date = message.createdAt.toLocal();
                                  final firstOfDay = i == 0 ||
                                      !DateUtils.isSameDay(
                                          date, visibleMessages[i - 1]
                                              .createdAt.toLocal());
                                  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                    if (firstOfDay)
                                      _ChatDateSeparator(date: date),
                                    _MessageBubble(
                                      message: message,
                                      // Identity is checked only after the
                                      // current device ID is available.
                                      isMine: _isMine(message),
                                      onActions: () => _messageActions(message),
                                    ),
                                    if (picked?.id == message.id)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                        child: Text(
                                          context.tr(pl: 'Wybrana przez autora pytania', en: 'Selected by the person who asked'),
                                          style: Theme.of(context).textTheme.labelLarge?.copyWith(color: colors.primary),
                                        ),
                                      ),
                                    if (_question?.canSelect == true && !_isMine(message))
                                      Align(
                                        alignment: AlignmentDirectional.centerStart,
                                        child: TextButton.icon(
                                          key: ValueKey('select-reply-${message.id}'),
                                          icon: Icon(picked?.id == message.id ? Icons.undo : Icons.check_circle_outline),
                                          label: Text(picked?.id == message.id
                                              ? context.tr(pl: 'Cofnij wybór', en: 'Undo selection')
                                              : _question?.answer == null
                                                  ? context.tr(pl: 'Wybierz odpowiedź', en: 'Select answer')
                                                  : context.tr(pl: 'Zmień wybór na tę odpowiedź', en: 'Choose this answer instead')),
                                          onPressed: _choosingAnswer ? null : () => _selectReply(message),
                                        ),
                                      ),
                                  ]);
                                },
                              ),
                      )),
              if (_copyFeedback != null && !_hasNewMessages)
                Positioned(
                  bottom: 12,
                  left: 12,
                  right: 12,
                  child: IgnorePointer(
                    child: Center(
                      child: Semantics(
                        liveRegion: true,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.inverseSurface,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            child: Text(
                              context.tr(pl: 'Skopiowano tekst', en: 'Text copied'),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: colors.onInverseSurface),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_hasNewMessages && !_loading)
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: FilledButton.icon(
                      key: const Key('chat-new-messages'),
                      onPressed: () {
                        setState(() => _hasNewMessages = false);
                        _scrollToBottom();
                      },
                      icon: const Icon(Icons.arrow_downward),
                      label: Text(context.tr(pl: 'Nowe wiadomości', en: 'New messages')),
                    ),
                  ),
                ),
            ]),
          ),
          if (_retrySend != null && !compactRetry)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: constraints.maxHeight * .3),
              child: SingleChildScrollView(
                primary: false,
                child: ColoredBox(
                  color: colors.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
                    child: Row(children: [
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            context.tr(pl: 'Brak potwierdzenia wysyłki.',
                                en: 'Delivery not confirmed.'),
                            style: TextStyle(color: colors.onErrorContainer, fontSize: 13),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _retrySend,
                        style: TextButton.styleFrom(
                          foregroundColor: colors.onErrorContainer,
                          minimumSize: const Size(48, 48),
                        ),
                        child: Text(context.tr(pl: 'Ponów', en: 'Retry')),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          _Composer(
            controller: _ctrl,
            hint:widget.post==null?null:context.tr(pl:'Napisz komentarz…',en:'Write a comment…'),
            fieldHeight: math.max(0, fieldHeight),
            onChanged: (value) {
              if (_retrySend != null) setState(() => _retrySend = null);
              _draftOwner = value.isEmpty ? null
                  : AccountService.instance.localOwnerId ?? _draftOwner;
            },
            sending: _sending,
            retrying: compactRetry,
            onSend: compactRetry ? _retrySend! : _send,
          ),
        ]);
      })),
    );
  }
}

class _ChatDateSeparator extends StatelessWidget {
  const _ChatDateSeparator({required this.date});
  final DateTime date;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final label = context.tr(
        pl: '$day.$month.${date.year}', en: '$month/$day/${date.year}');
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(label,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12)),
          ),
        ),
      ),
    );
  }
}

// P1-42 — empty-room first-message CTA. Renders when _messages.isEmpty so
// the welder knows the channel is alive and that posting first is welcome.
class _EmptyRoomCta extends StatelessWidget {
  /// W pokoju są wiadomości, ale wszystkie ukryły blokady i zgłoszenia.
  final bool allHidden;
  const _EmptyRoomCta({this.allHidden = false});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    if (allHidden) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
        child: Text(
          context.tr(
            pl: 'Wszystkie wiadomości w tym pokoju są ukryte (zablokowani '
                'autorzy albo Twoje zgłoszenia). Blokady zdejmiesz w profilu.',
            en: 'All messages in this room are hidden (blocked authors or '
                'your reports). You can unblock people in your profile.',
          ),
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant, height: 1.4),
          textAlign: TextAlign.center,
        ),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.forum_outlined, size: 48, color: actionColor),
            const SizedBox(height: 12),
            Text(
              context.tr(
                pl: 'Witaj — bądź pierwszy',
                en: 'Welcome — be the first',
              ),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              context.tr(
                pl: 'Napisz pierwszą wiadomość w tym kanale.',
                en: 'Post the first message in this channel.',
              ),
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool isMine;

  /// Menu „Zgłoś / Zablokuj" dla cudzej wiadomości — z widocznego przycisku
  /// ⋮ oraz (skrót) z długiego przytrzymania dymka.
  final VoidCallback onActions;
  const _MessageBubble({
    required this.message,
    required this.isMine,
    required this.onActions,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final time = _formatTime(context, message.createdAt.toLocal());
    // P3-13 — bump own-bubble alpha into 0.45-0.55 band so the welder can
    // distinguish their own posts at a glance under workshop lighting; the
    // previous 0.25 was washed-out on AMOLED panels at low brightness.
    final color = isMine ? (colors.brightness == Brightness.dark ? kChatMineBubble : colors.secondaryContainer) : colors.surface;
    final align = isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final bubble = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: (MediaQuery.sizeOf(context).width * 0.72).clamp(0, 560),
      ),
      child: IntrinsicWidth(
        child: _bubbleBody(context, color, align, time),
      ),
    );
    if (isMine) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: align, children: [
          MergeSemantics(
            child: Semantics(
              onLongPressHint: context.tr(pl: 'Kopiuj tekst', en: 'Copy text'),
              child: GestureDetector(onLongPress: onActions, child: bubble),
            ),
          ),
        ]),
      );
    }
    // Cudza wiadomość: widoczny przycisk ⋮ (≥ 48 dp, z etykietą) obok dymka.
    // Długie przytrzymanie zostaje jako skrót — z podpowiedzią dla czytnika
    // ekranu, a nie jako jedyna droga do zgłoszenia (WCAG 2.5.1, Apple 1.2).
    final actionsLabel = context.tr(
      pl: 'Akcje wiadomości: ${message.nickname}',
      en: 'Message actions: ${message.nickname}',
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: MergeSemantics(
              child: Semantics(
                onLongPressHint:
                    context.tr(pl: 'Zgłoś lub zablokuj', en: 'Report or block'),
                child: GestureDetector(
                  onLongPress: onActions,
                  child: bubble,
                ),
              ),
            ),
          ),
          IconButton(
            key: ValueKey('chat-actions-${message.id}'),
            onPressed: onActions,
            tooltip: actionsLabel,
            icon: Icon(Icons.more_vert, color: colors.onSurfaceVariant, size: 22),
            constraints: const BoxConstraints(
                minWidth: kMinTapTarget, minHeight: kMinTapTarget),
          ),
        ],
      ),
    );
  }

  Widget _bubbleBody(BuildContext context, Color color, CrossAxisAlignment align, String time) {
    final colors = Theme.of(context).colorScheme;
    final timeColor = isMine
        ? (colors.brightness == Brightness.dark ? kChatTimeOnMine : colors.onSecondaryContainer)
        : colors.onSurfaceVariant;
    final profile = message.professionalProfile;
    final profession = profile?['profession'];
    final processes = profile?['processes'];
    final processLabel = processes is List
        ? processes.whereType<String>().map((value) => value.trim())
            .where((value) => value.isNotEmpty).join(' / ')
        : '';
    final parts = <String>[
      if (profession is String && profession.trim().isNotEmpty) profession.trim(),
      if (processLabel.isNotEmpty) processLabel,
    ];
    final profileLabel = parts.join(' · ');
    return Container(
      key: ValueKey('chat-bubble-${message.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(isMine ? 16 : 4),
          bottomRight: Radius.circular(isMine ? 4 : 16),
        ),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: align,
        children: [
          if (!isMine)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                message.nickname,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: (colors.brightness == Brightness.dark ? kChatAuthorName : colors.secondary),
                ),
              ),
            ),
          if (profileLabel.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(profileLabel, style: TextStyle(fontSize: 12, color: timeColor)),
            ),
          Text(
            message.text,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w400,
              color: colors.onSurface,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            time,
            style: TextStyle(
              fontSize: 12,
              color: timeColor,
            ),
          ),
        ],
      ),
    );
  }

  static String _formatTime(BuildContext context, DateTime t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return '$h:$m';
    }
    final d = t.day.toString().padLeft(2, '0');
    final mo = t.month.toString().padLeft(2, '0');
    return context.tr(pl: '$d.$mo $h:$m', en: '$mo/$d $h:$m');
  }
}

// Both endpoints validate the trimmed message in UTF-16 code units.
InputCounterWidgetBuilder _messageCounter(
  TextEditingController controller, {
  required int showFrom,
}) {
  return (context, {required currentLength, required isFocused, required maxLength}) {
    final serverLength = controller.text.trim().length;
    if (serverLength < showFrom || maxLength == null) return null;
    final colors = Theme.of(context).colorScheme;
    final remaining = (maxLength - serverLength).clamp(0, maxLength);
    return Semantics(
      liveRegion: true,
      label: context.tr(
        pl: serverLength > maxLength ? 'Wiadomość przekracza limit $maxLength znaków' : 'Pozostało znaków: $remaining',
        en: serverLength > maxLength ? 'Message exceeds the $maxLength character limit' : 'Characters remaining: $remaining',
      ),
      child: ExcludeSemantics(
        child: Text(
          '$serverLength / $maxLength',
          style: TextStyle(
            color: serverLength > maxLength ? colors.error : colors.onSurfaceVariant,
            fontSize: 12,
          ),
        ),
      ),
    );
  };
}

class _Composer extends StatelessWidget {
  final TextEditingController controller;
  final bool sending;
  final bool retrying;
  final double fieldHeight;
  final VoidCallback onSend;
  final ValueChanged<String> onChanged;
  final String? hint;
  const _Composer({
    this.hint,
    required this.controller,
    required this.sending,
    required this.retrying,
    required this.fieldHeight,
    required this.onChanged,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 4, 4, 6),
        decoration: BoxDecoration(
          color: colors.surface,
          border:
              Border(top: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.8))),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: ConstrainedBox(constraints: BoxConstraints(
                minHeight: math.min(kMinTapTarget, fieldHeight),
                maxHeight: fieldHeight,
              ), child: TextField(
                controller: controller,
                onChanged: onChanged,
                maxLines: 4,
                minLines: 1,
                maxLength: 400,
                // The server counts UTF-16 code units. Keep overlong pasted
                // text editable and explain the limit instead of discarding it.
                maxLengthEnforcement: MaxLengthEnforcement.none,
                buildCounter: _messageCounter(controller, showFrom: 350),
                textInputAction: TextInputAction.send,
                // P3-13 — composer font 15 → 16 for outdoor readability
                // (sweat / tinted visor / direct sun).
                style: const TextStyle(fontSize: 16),
                onSubmitted: (_) => onSend(),
                decoration: InputDecoration(
                  hintText: hint ?? context.tr(
                      pl: 'Napisz wiadomość…', en: 'Type a message…'),
                  hintStyle: TextStyle(fontSize: 16, color: colors.onSurfaceVariant),
                  isDense: true,
                  border: const OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(20)),
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
              )),
            ),
            const SizedBox(width: 4),
            if (retrying)
              FilledButton.icon(
                onPressed: onSend,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(context.tr(pl: 'Ponów', en: 'Retry')),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.errorContainer,
                  foregroundColor: colors.onErrorContainer,
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              )
            else
              ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) {
                final available = value.text.trim().isNotEmpty && !sending;
                final sendingLabel = context.tr(pl: 'Wysyłanie wiadomości', en: 'Sending message');
                return IconButton.filled(
                  onPressed: available ? onSend : null,
                  tooltip: sending
                      ? sendingLabel
                      : context.tr(pl: 'Wyślij', en: 'Send'),
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: sending
                      ? SizedBox.square(
                          dimension: 19,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            semanticsLabel: sendingLabel,
                          ),
                        )
                      : const Icon(Icons.send_rounded, size: 22),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
