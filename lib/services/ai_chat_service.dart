import '../assistant/ai_clarification.dart';
import '../assistant/correction_memory.dart';
import '../assistant/calculator_question_context.dart';
import '../security/credential_text.dart';
import '../domain/iso_notebook/sketch_summary.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:http/http.dart' as http;

import '../config/backend_config.dart';
import '../i18n/app_language.dart';
import 'help_search.dart';
import 'premium_service.dart';
import 'ai_professional_context.dart';
import 'ai_failure.dart';

// AI chat service — tryb „Odpowiedz" asystenta (lib/screens/ai_chat_screen.dart).
//
// 2026-09: asystent jest dostępny BEZ Premium. Backend pilnuje dziennego
// limitu (429) i budżetu AI (503); gdy włączy flagę AI_CHAT_REQUIRES_PREMIUM,
// odpowiada 402. Każdy z tych przypadków dostaje własny komunikat
// ([AiReplyKind]); brak sieci, 404 i inne błędy → wpis z pomocy offline.
// Co wychodzi z telefonu: treść pytania, najwyżej [kChatHistoryMax] ostatnich
// wpisów rozmowy (pary pytanie → odpowiedź modelu lub potwierdzony wynik aplikacji, bez bieżącego pytania —
// [chatHistoryForRequest]), język interfejsu, device_id i nagłówki
// tożsamości instalacji.
//
// Historia fazy 5a:
// Phase 5a (this stub): client-side interface only. `sendMessage()` returns
// a canned response so the chat UI can be developed and reviewed without
// a live backend. The `aiBackendAvailable` constant is checked by the UI
// to decide whether to show "Coming soon" or a real input box.
//
// Phase 5b will wire this up to:
//   - Cloud Function / Railway endpoint that holds the Anthropic API key
//   - Retrieval over `docs/piping_knowledge.md` (270 KB, 100 iteracji wiedzy)
//   - Claude Haiku 4.5 (default) or Sonnet 4.6 (premium tier-2 maybe)
//
// We deliberately keep the API surface narrow (one async send + a stream of
// new messages) so the consumer screen doesn't depend on transport details.

/// Convenience re-export so the UI doesn't have to know about BackendConfig.
/// Source of truth lives in lib/config/backend_config.dart — flip the flag
/// there to switch between demo and live mode.
bool get kAiBackendAvailable => BackendConfig.aiBackendLive;

// Pole `units` (P1-37) zniknęło z żądania: backend waliduje treść schematem
// {message, history, lang, device_id} i nieznanych pól nie czyta. Podwójne
// jednostki (SI + imperialne) to reguła promptu po stronie serwera.

enum ChatRole { user, assistant, system }

/// Skąd pochodzi odpowiedź asystenta — UI i testy odróżniają odpowiedź modelu
/// od pomocy offline i od komunikatu o limicie (spec §11: błąd AI nie jest
/// przedstawiany jako wiarygodna odpowiedź).
enum AiReplyKind {
  /// Verified response from the native app executor, usable as conversation context.
  nativeAction,

  /// Local clarification/status for display, excluded from verified AI context.
  localDialogue,

  /// Odpowiedź modelu z serwera.
  live,

  /// Brak sieci / stary backend / błąd serwera → wpis z pomocy w aplikacji.
  offlineHelp,

  /// 402 PREMIUM_REQUIRED.
  premiumRequired,

  /// 429 — dzienny limit wyczerpany.
  dailyLimit,

  /// 503 (AI_BUDGET_EXCEEDED itp.) — chwilowo niedostępny.
  unavailable,

  /// Tryb demo (backend wyłączony flagą) albo wiadomość powitalna.
  demo,
}

class ChatMessage {
  final ChatRole role;
  final String text;
  final DateTime timestamp;
  final AiReplyKind kind;

  /// Whether repeating this request can reasonably resolve the failure.
  final bool retryable;

  /// Saved corrections were sent but the server did not acknowledge them.
  final bool memoryUnsupported;

  /// Input origin used locally when interpreting a conversation turn.
  final bool byVoice;

  /// Optional citation list — populated in Phase 5b when retrieval is wired up.
  /// Each entry is the heading of the knowledge-base section the response
  /// drew from (e.g. "Iteration 75 — P91 welding").
  final List<String> citations;
  final bool needsClarification;

  ChatMessage({
    required this.role,
    required this.text,
    DateTime? timestamp,
    this.citations = const [],
    this.kind = AiReplyKind.demo,
    this.retryable = true,
    this.memoryUnsupported = false,
    this.byVoice = false,
    this.needsClarification = false,
  }) : timestamp = timestamp ?? DateTime.now();
}

/// Ile ostatnich wpisów rozmowy (bez bieżącego pytania) idzie do `/ai/chat`.
/// Ten sam limit ma backend (CHAT_HISTORY_MAX) — dłuższą historię przycina.
const int kChatHistoryMax = 6;

/// Same UTF-16 length bound as the server's chat message schema.
const int kChatQuestionMaxChars = 2000;

String chatQuestionTooLongNotice(AppLanguage language) => language ==
        AppLanguage.en
    ? 'Shorten the question to $kChatQuestionMaxChars characters and try again. Nothing was sent.'
    : 'Skróć pytanie do $kChatQuestionMaxChars znaków i spróbuj ponownie. Treść nie została wysłana.';

/// Historia do wysłania: same pary „pytanie → odpowiedź modelu lub potwierdzony wynik aplikacji" (bez
/// powitania, pomocy offline, komunikatów o limitach i bez pytania, które
/// jeszcze nie ma odpowiedzi — czyli bez bieżącego), najwyżej
/// [kChatHistoryMax] ostatnich wpisów, zawsze od pytania użytkownika.
List<ChatMessage> chatHistoryForRequest(List<ChatMessage> all,
    {int max = kChatHistoryMax}) {
  final pairs = <ChatMessage>[];
  for (var i = 0; i + 1 < all.length; i++) {
    final q = all[i];
    final a = all[i + 1];
    if (q.role == ChatRole.user &&
        a.role == ChatRole.assistant &&
        !containsCredentialValue(q.text) &&
        !containsCredentialValue(a.text) &&
        (a.kind == AiReplyKind.live || a.kind == AiReplyKind.nativeAction)) {
      pairs
        ..add(q)
        ..add(a);
      i++;
    }
  }
  final keep = max - max % 2; // pełne pary
  return pairs.length <= keep ? pairs : pairs.sublist(pairs.length - keep);
}

class AiChatService {
  AiChatService._();
  static final AiChatService instance = AiChatService._();

  /// Send a user message and receive the assistant reply asynchronously.
  /// In Phase 5a we return a stub answer pulled from a static demo map so
  /// the UI flow can be reviewed end-to-end.
  Future<ChatMessage> sendMessage(
    String userText, {
    List<ChatMessage> history = const [],
    SketchSummary? isoSummary,
    CalculatorQuestionContext? calculatorContext,
    AiClarification? questionClarification,
    bool speechTranscript = false,
    bool useRememberedCorrections = true,
  }) async {
    final trimmed = userText.trim();
    if (containsCredentialValue(trimmed) ||
        questionClarification?.userTurns.any(containsCredentialValue) == true) {
      return ChatMessage(
          role: ChatRole.assistant,
          text: credentialInputNoticePl,
          kind: AiReplyKind.localDialogue);
    }
    if (trimmed.length > kChatQuestionMaxChars) {
      return ChatMessage(
        role: ChatRole.assistant,
        text: chatQuestionTooLongNotice(AppLanguageController.current),
        kind: AiReplyKind.localDialogue,
      );
    }
    if (trimmed.isEmpty) {
      return ChatMessage(
        role: ChatRole.assistant,
        text: 'Napisz pytanie — np. "Jaki preheat dla P91?".',
      );
    }

    final completeQuestion = questionClarification?.sourceWithReply(trimmed);
    if (questionClarification != null && completeQuestion == null) {
      return ChatMessage(
          role: ChatRole.assistant,
          text: AppLanguageController.isEnglish
              ? 'Give the complete question again.'
              : 'Podaj ponownie całe pytanie.',
          kind: AiReplyKind.localDialogue);
    }
    final fallbackQuestion = completeQuestion ?? trimmed;
    if (!kAiBackendAvailable) {
      // Simulated latency so the typing indicator feels real.
      await Future<void>.delayed(const Duration(milliseconds: 700));
      return _demoReply(fallbackQuestion);
    }

    // Live mode (Phase 5b): POST conversation to Railway backend, which
    // proxies the configured Anthropic Claude Haiku with retrieval over the bundled
    // piping_knowledge.md (270 KB, 100 iteracji). Server is responsible for
    // holding the Anthropic API key, doing the embeddings retrieval, and
    // returning a structured response including citations.
    final url = Uri.parse('${BackendConfig.baseUrl}${BackendConfig.aiChat}');
    try {
      // Asystent to płatna funkcja: nowy backend wymaga device_id + sekretu
      // instalacji (tryb strict) i aktywnego Premium.
      final identity = await PremiumService.instance.authHeaders();
      final profile = await AiProfessionalContext.instance.capture();
      CorrectionMemorySnapshot? memory;
      if (useRememberedCorrections) {
        try {
          memory = await CorrectionMemoryStore.instance.capture(trimmed,
              priorUserTurns: questionClarification?.userTurns ?? const []);
        } catch (_) {
          // An unreadable memory is never sent as context or silently rewritten.
        }
      }
      profile.requireCurrent();
      memory?.requireCurrent();
      final resp = await http
          .post(
            url,
            headers: {
              'Content-Type': 'application/json',
              ...identity,
              ...profile.headers,
            },
            body: jsonEncode({
              ...profile.body,
              'message': trimmed,
              if (questionClarification != null)
                'question_clarification': {
                  'user_turns': questionClarification.userTurns
                },
              'conversation_mode': true,
              if (speechTranscript) 'speech_transcript': true,
              if (isoSummary != null) 'iso_summary': isoSummary.toJson(),
              if (calculatorContext != null)
                'calculator_context': calculatorContext.toJson(),
              if (memory != null && memory.records.isNotEmpty)
                'remembered_corrections': memory.records.map((r) => r.toJson()).toList(),
              'history': chatHistoryForRequest(history)
                  .map((m) => {
                        'role': m.role.name,
                        'text': m.text,
                      })
                  .toList(),
              // Bieżący język interfejsu — backend przyjmuje 'pl' albo 'en'.
              'lang': AppLanguageController.current.name,
              'device_id': PremiumService.instance.deviceId,
            }),
          )
          // Grounded answer plus one bounded research request (25 s each).
          .timeout(const Duration(seconds: 60));
      profile.requireCurrent();
      memory?.requireCurrent();
      if (resp.statusCode != 200) {
        debugPrint('AiChatService: backend ${resp.statusCode}');
        final failure = AiFailure.fromHttp(resp.statusCode, resp.bodyBytes);
        switch (resp.statusCode) {
          // Limity i płatność to NIE awaria — mówimy wprost, co się stało i
          // co dalej, zamiast udawać odpowiedź.
          case 402:
            return _notice(AiReplyKind.premiumRequired);
          case 429:
            if (failure.code == 'API_RATE_LIMITED') {
              return ChatMessage(
                  role: ChatRole.assistant,
                  text: failure.message(AppLanguageController.current),
                  kind: AiReplyKind.unavailable);
            }
            return _notice(AiReplyKind.dailyLimit);
          case 503:
            if (failure.code == 'AI_BUSY' ||
                failure.code == 'AI_BUDGET_EXCEEDED' ||
                failure.code == 'AI_DEPLOYMENT_HOLD') {
              final help = offlineReply(fallbackQuestion, serviceUnavailable: true);
              if (help.citations.isNotEmpty) {
                return ChatMessage(
                  role: ChatRole.assistant,
                  text: '${failure.message(AppLanguageController.current)}\n\n${help.text}',
                  citations: help.citations,
                  kind: AiReplyKind.offlineHelp,
                );
              }
            }
            return ChatMessage(
                role: ChatRole.assistant,
                text: failure.message(AppLanguageController.current),
                kind: AiReplyKind.unavailable);
        }
        // 401 (brak/zły sekret instalacji), 404 (stary backend bez trasy),
        // inne 4xx/5xx → pomoc offline z aplikacji.
        final help = offlineReply(fallbackQuestion);
        return ChatMessage(
            role: ChatRole.assistant,
            text:
                '${failure.message(AppLanguageController.current)}\n\n${help.text}',
            citations: help.citations,
            kind: AiReplyKind.offlineHelp);
      }
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid chat response');
      }
      final body = decoded;
      final text = body['text'];
      final rawCitations = body['citations'];
      final needsClarification = body['needs_clarification'];
      if (text is! String ||
          text.trim().isEmpty ||
          needsClarification != null && needsClarification is! bool ||
          rawCitations != null &&
              (rawCitations is! List ||
                  rawCitations.any((citation) => citation is! String))) {
        throw const FormatException('Invalid chat response');
      }
      if (questionClarification != null &&
          body['question_clarification_used'] != true) {
        return ChatMessage(
            role: ChatRole.assistant,
            text: AppLanguageController.isEnglish
                ? 'The earlier details could not be included. Please ask the complete question again.'
                : 'Nie udało się uwzględnić wcześniejszych szczegółów. Zadaj całe pytanie ponownie.',
            kind: AiReplyKind.localDialogue);
      }
      if (memory != null && memory.records.isNotEmpty &&
          body['remembered_corrections_received'] != true) {
        return ChatMessage(
            role: ChatRole.assistant,
            text: AppLanguageController.isEnglish
                ? 'The server could not confirm that it used your saved corrections. You can review them in Assistant memory or choose to ask without saved corrections.'
                : 'Serwer nie potwierdził uwzględnienia zapisanych poprawek. Możesz je sprawdzić w Pamięci asystenta lub wybrać pytanie bez zapisanych poprawek.',
            kind: AiReplyKind.unavailable,
            retryable: false,
            memoryUnsupported: true);
      }
      if (calculatorContext != null &&
          body['calculator_context_used'] != true) {
        return ChatMessage(
            role: ChatRole.assistant,
            text: AppLanguageController.isEnglish
                ? 'The server has not confirmed calculator context support. Ask again after the backend update.'
                : 'Serwer nie potwierdził obsługi danych kalkulatora. Zapytaj ponownie po aktualizacji backendu.',
            kind: AiReplyKind.unavailable,
            retryable: false);
      }
      if (isoSummary != null && body['iso_summary_used'] != true) {
        return ChatMessage(
            role: ChatRole.assistant,
            text: AppLanguageController.isEnglish
                ? 'The server has not confirmed ISO drawing context support. Update the backend or use the native drawing summary.'
                : 'Serwer nie potwierdził obsługi kontekstu rysunku ISO. Zaktualizuj backend lub użyj podsumowania rysunku w aplikacji.',
            kind: AiReplyKind.unavailable,
            retryable: false);
      }
      final cites = rawCitations == null
          ? const <String>[]
          // App context labels are not web sources. Keep them on one line so
          // a newline followed by a URL cannot be mistaken for a web citation.
          : (rawCitations as List).cast<String>()
              .map((label) => label.replaceAll(RegExp(r'\s+'), ' ').trim())
              .where((label) => label.isNotEmpty)
              .toList();
      final sources = <String>[];
      final rawSources = body['web_sources'];
      if (rawSources != null) {
        if (rawSources is! List || rawSources.length > 6) {
          throw const FormatException('Invalid web sources');
        }
        for (final source in rawSources) {
          if (source is! Map ||
              source['title'] is! String ||
              source['url'] is! String) {
            throw const FormatException('Invalid web source');
          }
          final uri = Uri.tryParse(source['url'] as String);
          if (uri == null ||
              uri.scheme != 'https' ||
              uri.host.isEmpty ||
              uri.userInfo.isNotEmpty) {
            throw const FormatException('Invalid source URL');
          }
          final label = (source['title'] as String)
              .replaceAll(RegExp(r'\s+'), ' ').trim();
          sources.add('[${sources.length + 1}] ${label.isEmpty ? uri.host : label}\n$uri');
        }
      }
      final researchStatus = body['research_status'];
      // A link alone is not evidence that the server verified the answer.
      // Older ordinary answers without web sources remain compatible.
      if (sources.isNotEmpty && researchStatus != 'verified_sources') {
        throw const FormatException('Unverified web sources');
      }
      if (researchStatus != null &&
          (researchStatus != 'verified_sources' &&
                  researchStatus != 'unverified' ||
              researchStatus == 'verified_sources' && sources.isEmpty ||
              researchStatus == 'unverified' && sources.isNotEmpty ||
              needsClarification == true)) {
        throw const FormatException('Inconsistent research result');
      }
      if (researchStatus == 'unverified') {
        // Keep the server's explanation, but let the user retry explicitly.
        // Failed searches must not become completed knowledge turns.
        return ChatMessage(
          role: ChatRole.assistant,
          text: text,
          kind: AiReplyKind.unavailable,
        );
      }
      return ChatMessage(
        role: ChatRole.assistant,
        text: text,
        citations: [...cites, ...sources],
        kind: AiReplyKind.live,
        needsClarification: needsClarification == true,
      );
    } on CorrectionMemoryChanged {
      return ChatMessage(
        role: ChatRole.assistant,
        text: AppLanguageController.isEnglish
            ? 'Assistant memory changed while preparing the answer. Please ask again.'
            : 'Pamięć asystenta zmieniła się podczas przygotowywania odpowiedzi. Zapytaj ponownie.',
        kind: AiReplyKind.unavailable,
      );
    } on FormatException {
      return ChatMessage(
        role: ChatRole.assistant,
        text: AppLanguageController.isEnglish
            ? 'The server did not return a valid answer. Try again.'
            : 'Serwer nie zwrócił poprawnej odpowiedzi. Spróbuj ponownie.',
        kind: AiReplyKind.unavailable,
      );
    } catch (e) {
      // Network down, timeout, TLS failure, etc. — pomoc offline, żeby monter
      // dostał coś użytecznego zamiast czerwonego wyjątku.
      debugPrint('AiChatService offline: $e');
      return offlineReply(fallbackQuestion);
    }
  }

  ChatMessage _notice(AiReplyKind kind) {
    final en = AppLanguageController.isEnglish;
    final text = switch (kind) {
      AiReplyKind.premiumRequired => en
          ? 'AI answers are currently a Premium feature. The "Do it" mode, '
              'calculators and in-app help stay free.'
          : 'Odpowiedzi AI są teraz dostępne w Premium. Tryb „Wykonaj", '
              'kalkulatory i pomoc w aplikacji działają bez opłat.',
      AiReplyKind.dailyLimit => en
          ? 'Daily question limit reached — try again tomorrow. The "Do it" '
              'mode keeps working offline.'
          : 'Dzienny limit pytań wyczerpany — jutro znowu. Tryb „Wykonaj" '
              'działa dalej, także bez internetu.',
      _ => en
          ? 'The assistant is temporarily unavailable. Try again later.'
          : 'Asystent chwilowo niedostępny. Spróbuj ponownie później.',
    };
    return ChatMessage(role: ChatRole.assistant, text: text, kind: kind);
  }

  /// Odpowiedź bez serwera: najlepiej pasujący wpis z pomocy w aplikacji
  /// (help_entries.dart), wyraźnie opisany jako pomoc offline, nie AI.
  ChatMessage offlineReply(String userText, {bool serviceUnavailable = false}) {
    final lang = AppLanguageController.current;
    final en = lang == AppLanguage.en;
    final prefix = serviceUnavailable
        ? (en ? '(In-app help, not an AI answer.)'
              : '(Pomoc z aplikacji, nie odpowiedź AI.)')
        : (en ? '(Offline mode — in-app help, not an AI answer.)'
              : '(Tryb offline — pomoc z aplikacji, nie odpowiedź AI.)');
    // Generic question words alone must not select an unrelated help entry.
    const questionWords = {
      'jak', 'jaka', 'jakie', 'jaki', 'czy', 'co', 'czym', 'dlaczego', 'czemu', 'kiedy', 'ile', 'jest', 'sa',
      'na', 'do', 'dla', 'przy', 'w', 'z', 'ze', 'od', 'o', 'po', 'mi', 'mnie', 'prosze',
      'powiedz', 'wyjasnij', 'what', 'how', 'can', 'could', 'i', 'you',
      'the', 'a', 'an', 'is', 'are', 'does', 'to', 'for', 'in', 'on',
      'of', 'please', 'tell', 'me', 'explain', 'why', 'when', 'which',
    };
    final terms = normalizeForSearch(userText).split(' ')
        .where((term) => term.length >= 2 && !questionWords.contains(term)).toSet();
    final query = terms.join(' ');
    // A single shared word in a longer unrelated question is too weak.
    final requiredMatches = terms.length <= 1 ? 1 : 2;
    bool supportedByWords(HelpSearchResult hit) {
      final words = normalizeForSearch(
          '${hit.entry.question(lang)} ${hit.entry.answer(lang)} ${hit.entry.tags.join(' ')}')
          .split(' ').toSet();
      var matches = 0;
      for (final original in terms) {
        final nominal = RegExp(r'^(dn|nps)\d+$').firstMatch(original);
        final term = nominal?.group(1) ?? original;
        final anchored = words.any((word) => word == term ||
            term.length >= 5 && word.length >= 5 &&
                word.substring(0, 5) == term.substring(0, 5));
        if (anchored) matches++;
      }
      return matches >= requiredMatches;
    }
    final normalizedQuestion = normalizeForSearch(userText);
    final asksGasSelection = RegExp(r'\b(gaz\w*|gas)\b')
            .hasMatch(normalizedQuestion) &&
        (RegExp(r'\b(dob\w*|wybi\w*|wybr\w*|wybor\w*|polec\w*|choose|choos\w*|select\w*|recommend\w*)\b')
                .hasMatch(normalizedQuestion) ||
            RegExp(r'\b(jaki|jaka|jakie|which|what)\s+(?:shielding\s+)?(?:gaz\w*|gas)\b')
                .hasMatch(normalizedQuestion));
    final asksOtherGasProperty = RegExp(
            r'\b(przeplyw\w*|flow\w*|cisnieni\w*|pressure\w*|por(?:y|ow|ami|ach|a|owatosc\w*)?|porosity|dlaczego|czemu|why)\b')
        .hasMatch(normalizedQuestion);
    final hits = searchHelp(query, lang)
        .where((hit) =>
            !(hit.entry.id == 'gas-selection' &&
                (!asksGasSelection || asksOtherGasProperty)) &&
            hit.matchedTerms.length >= requiredMatches && supportedByWords(hit))
        .toList();
    if (hits.isEmpty) {
      return ChatMessage(
        role: ChatRole.assistant,
        kind: AiReplyKind.offlineHelp,
        text: '$prefix\n\n${en ? 'I found nothing on this in the offline help. '
            'Ask again when you are online, or open Help (?) on the home screen.' : 'Nie znalazłem tego w pomocy offline. '
            'Zapytaj ponownie, gdy będzie internet, albo otwórz Pomoc (?) na ekranie głównym.'}',
      );
    }
    // Explicit gas-selection intent is more specific than shared terms such
    // as TIG or "dobór", which can also rank unrelated equipment guidance.
    final gasHit = asksGasSelection && !asksOtherGasProperty
        ? hits.indexWhere((hit) => hit.entry.id == 'gas-selection')
        : -1;
    final hit = gasHit < 0 ? hits.first : hits[gasHit];
    return ChatMessage(
      role: ChatRole.assistant,
      kind: AiReplyKind.offlineHelp,
      text:
          '$prefix\n\n${en ? 'Closest help entry — it may not cover the whole question.' : 'Najbliższy wpis pomocy — może nie obejmować całego pytania.'}\n\n${hit.entry.question(lang)}\n\n${hit.entry.answer(lang)}',
      citations: [hit.category.title(lang)],
    );
  }

  /// Odpowiedzi trybu demo (backend wyłączony flagą) — do testów.
  @visibleForTesting
  ChatMessage demoReplyForTest(String userText) => _demoReply(userText);

  // ── Demo replies ────────────────────────────────────────────────────────
  ChatMessage _demoReply(String userText) {
    final lower = userText.toLowerCase();
    String reply;
    List<String> citations = const [];

    // Deliberately small library — just enough to demo the UX. The full
    // retrieval-augmented model arrives in Phase 5b.
    if (lower.contains('preheat') && lower.contains('p91')) {
      // P1-37: dual units — temp °C/°F, PWHT hold time per mm + per inch wall.
      reply =
          'P91 preheat 200-300°C / 390-570°F (wymagany), interpass ≤350°C / ≤660°F, '
          'PWHT wg B31.3 (2014+): 705-775°C / 1300-1425°F (projekty często zawężają do 730-760°C), '
          '1 h na 25 mm ścianki, min. 30 min — plan cyklu w „Obróbka cieplna po spawaniu”. '
          'Filler: ER90S-B9 / E9015-B9 (low-H). NIE używać B3 filler — creep mismatch. '
          'Pełen tekst: Iteration 75 w bazie wiedzy.';
      citations = ['Iteration 75 — P91/P22 alloy welding'];
    } else if (lower.contains('nace') ||
        lower.contains('mr0175') ||
        lower.contains('sour')) {
      // P1-37: split hardness limits — HRC is the base-metal cap, HV10 the
      // weld+HAZ cap (NOT a unit conversion of HRC, two independent rules).
      reply =
          'NACE MR0175 / ISO 15156: H₂S threshold 0.05 psi (0.3 kPa / 0.0035 bar). Wymóg:\n'
          '• Hardness — CS base metal ≤22 HRC; weld metal + HAZ ≤250 HV10 (osobne limity, nie konwersja)\n'
          '• Ni ≤1% w CS, PWHT mandatory (kontrola twardości po PWHT)\n'
          '• Bolts: B7M/L7M (nigdy B7 lub B16)\n'
          '• HIC-tested plate per TM0284 (płyta ≥ 12.7 mm / 0.5 in)';
      citations = ['Iteration 91 — NACE MR0175 sour service'];
    } else if (lower.contains('torque') || lower.contains('moment')) {
      // P1-37: dual-unit torque (N·m + lbf·ft), dual diameter (mm + in),
      // SMYS preload spelled out in MPa + ksi.
      reply =
          'Moment śrub flange (ASME PCC-1): T = K × F × d  →  T [N·m] = K × F [N] × d [m]  /  T [lbf·ft] = K × F [lbf] × d [in] / 12.\n'
          '• K = 0.20 (sucha), 0.16 (Cu paste), 0.13 (Ni paste)\n'
          '• F = preload 50-75% SMYS (B7 stud SMYS ≈ 105 ksi / 725 MPa → preload target ≈ 52-79 ksi / 360-545 MPa na rdzeniu)\n'
          '• d = nominalna średnica śruby (np. 1 in = 25.4 mm, 1.25 in = 31.75 mm)\n'
          '• Kolejność: 25/50/75/100% w gwiazdę + final circular pass + relaxation po 20min-4h.\n'
          'Konwersja szybka: 1 N·m ≈ 0.738 lbf·ft, 1 lbf·ft ≈ 1.356 N·m.\n'
          'Użyj kalkulatora "Moment śrub" w menu MONTER dla dokładnych wartości.';
      citations = ['Iteration 83 — Hot bolting + ASME PCC-1'];
    } else if (lower.contains('coping') ||
        lower.contains('saddle') ||
        lower.contains('fish')) {
      // P1-37: units gloss — all radii & ODs in mm (in), owijka length dual.
      reply = 'Saddle cut (fish-mouth):\n'
          '• Branch ≤ header OD, kąt 15-90° (standard 90°)\n'
          '• d(φ) [mm | in] = R_h − √(R_h² − R_b²·sin²(φ))   (wszystko w tej samej jednostce — mm lub in)\n'
          '• R_h, R_b = promienie header/branch (np. NPS 4 Sch40: OD 114.3 mm / 4.500 in → R = 57.15 mm / 2.250 in)\n'
          '• Owijka = π × D_branch  (np. D=114.3 mm / 4.500 in → owijka ≈ 359.1 mm / 14.14 in)\n'
          'Otwórz "Szablon siodła do druku" w menu MONTER — wygeneruje PDF 1:1 do druku (skala 1 mm = 1 mm, 1 in = 1 in).';
      citations = ['Narzędzie: Szablon siodła do druku (menu MONTER)'];
    } else if (lower.contains('purge') || lower.contains('argon')) {
      // P1-37: standardise to slpm (bracketed scfh), dual temp on trailing shield.
      reply =
          'Back purge SS: 3-5 wymian objętości rury między dams, target O₂ <0.1% '
          '(<50 ppm dla Ti, <20 ppm dla Zr). Argon 99.995% welding grade, flow 8-15 slpm [≈17-32 scfh].\n'
          'Trailing shield obowiązkowy dla all-position pipe — weld cools >200°C / >390°F przez sekundy po przejściu palnika.\n'
          'Konwersja: 1 slpm ≈ 2.12 scfh; 1 scfh ≈ 0.472 slpm.';
      citations = [
        'Iteration 83 — SS back-purge dams',
        'Iteration 91 — Ti/Zr welding'
      ];
    } else if (lower.contains('hi') ||
        lower.contains('heat input') ||
        lower.contains('kj')) {
      // P1-37: spell out units in the formula + dual P91 ceiling (kJ/mm + kJ/in).
      reply =
          'Heat input: HI [kJ/mm] = (V [V] × I [A] × 60) / (travel [mm/min] × 1000) × η.\n'
          '• Travel in mm/min → HI in kJ/mm. Dla travel w in/min pomnóż najpierw × 25.4 (lub HI [kJ/in] = HI [kJ/mm] × 25.4).\n'
          '• η = 0.80 (SMAW/GMAW/FCAW), 0.60 (GTAW), 0.90 (SAW)\n'
          '• P91 WPS range: 1.0-2.5 kJ/mm (≈ 25-64 kJ/in) — NIE przekraczaj górnej granicy\n'
          'Za wysokie HI = coarse-grain HAZ, niska udarność. Za niskie HI = szybkie chłodzenie, hydrogen cracking.\n'
          'Pełny kalkulator: "Heat input i CE" w menu SPAWACZ.';
      citations = ['Narzędzie: Heat input i CE (menu SPAWACZ)'];
    } else {
      // P1-37: catch-all reply also flags dual units so the welder knows
      // every answer below comes with mm/in + °C/°F + kJ/mm/kJ/in mirrored.
      reply =
          '(Tryb demo — wkrótce podłączamy Claude Haiku 4.5 z RAG ponad bazą wiedzy 270 KB. '
          'Wszystkie odpowiedzi liczbowe podawane są w jednostkach metrycznych ORAZ imperialnych — '
          'mm + in, °C + °F, kJ/mm + kJ/in, N·m + lbf·ft.)\n\n'
          'Spróbuj zapytań typu:\n'
          '• "Jaki preheat dla P91?"  (zwraca °C i °F)\n'
          '• "Co to NACE MR0175?"\n'
          '• "Moment śrub dla flange 4 cale / 4 in class 300"  (zwraca N·m i lbf·ft)\n'
          '• "Jak zrobić saddle cut?"  (wymiary mm i in)\n'
          '• "Czas back purge dla SS DN100 / NPS 4"';
    }

    return ChatMessage(
      role: ChatRole.assistant,
      text: reply,
      citations: citations,
    );
  }
}
