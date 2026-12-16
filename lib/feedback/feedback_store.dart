// Lokalna kolejka sygnałów feedbacku (SharedPreferences `feedback_queue_v1`).
//
// Zapis: {"v":1,"items":[<sygnał>...],"blocked":[<id>...],"dropped":n,
//         "rejected":n,"sent":n,"corrupt":bool} — elementy od najstarszego.
//
// Zasady:
//   - limit [FeedbackStore.capacity] = 300; przy przepełnieniu wypada
//     najstarszy sygnał AUTOMATYCZNY (licznik `dropped`), jawne zgłoszenie
//     (`explicit`) nigdy. Gdy cała kolejka to jawne zgłoszenia, nowy sygnał
//     nie wchodzi (`add` → false; automatyczny liczy się do `dropped`);
//   - `add` przyjmuje tylko sygnał zgodny z kontraktem (po ponownym
//     maskowaniu); element zapisany wcześniej, który przestał spełniać reguły
//     serwera, zostaje — uploader odsiewa go przed wysyłką;
//   - jawnego zgłoszenia NIC poza użytkownikiem nie kasuje: zamiast
//     odrzucenia dostaje blokadę (`blocked`) — zostaje na liście „Moje
//     zgłoszenia”, a automatyczna wysyłka go pomija ([takeBatch]);
//   - uszkodzony zapis (zły JSON albo element o złej STRUKTURZE): surowy
//     tekst idzie RAZ pod `feedback_queue_v1_corrupt` (pierwsza kopia nie jest
//     nadpisywana), ocalałe elementy zostają, flaga `corrupt` = true;
//   - wszystkie operacje idą przez jedną kolejkę (bez wyścigów odczyt–zapis);
//   - żadna metoda nie rzuca: feedback nie może wywrócić aplikacji.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';
import '../services/owned_prefs.dart';
import '../services/account_service.dart';
import 'feedback_signal.dart';
import 'report_photo_cache.dart';

/// Liczniki kolejki (do „Moje zgłoszenia” i diagnostyki, nie są wysyłane).
@immutable
class FeedbackQueueStats {
  const FeedbackQueueStats({
    required this.count,
    required this.explicitCount,
    required this.blocked,
    required this.dropped,
    required this.rejected,
    required this.sent,
    required this.corrupt,
  });

  static const FeedbackQueueStats empty = FeedbackQueueStats(
    count: 0,
    explicitCount: 0,
    blocked: 0,
    dropped: 0,
    rejected: 0,
    sent: 0,
    corrupt: false,
  );

  /// Sygnały w kolejce (razem z zablokowanymi).
  final int count;

  /// W tym jawne zgłoszenia.
  final int explicitCount;

  /// Jawne zgłoszenia zablokowane (serwer ich nie przyjmie w tej postaci).
  final int blocked;

  /// Automatyczne sygnały, które wypadły przy przepełnieniu.
  final int dropped;

  /// Automatyczne sygnały odrzucone (niezgodne z kontraktem) i usunięte.
  final int rejected;

  /// Sygnały przyjęte przez serwer (200) i usunięte z kolejki.
  final int sent;

  /// Zapis był kiedyś uszkodzony (kopia pod [FeedbackStore.corruptKey]).
  final bool corrupt;
}

class FeedbackStore {
  FeedbackStore._();
  static final FeedbackStore instance = FeedbackStore._();

  static const String prefsKey = 'feedback_queue_v1';
  static const String corruptKey = 'feedback_queue_v1_corrupt';
  static const _cacheKey = 'feedback_photo_cache_v1';
  static const int capacity = 300;

  Future<void> _tail = Future<void>.value();

  /// Wykonuje [op] po zakończeniu wszystkich wcześniejszych operacji.
  Future<T> _serial<T>(Future<T> Function() op) {
    final result = _tail.then((_) => op());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<T> _guarded<T>(String what, T fallback,
      Future<T> Function(OwnedPrefs prefs, _QueueDoc doc) op) {
    // Bind before waiting on earlier reads or writes. A queued retry must
    // never start under the next account, even after A -> B -> A.
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    return _serial(() async {
      try {
        if (!identical(account, AccountService.instance) ||
            revision != account.sessionRevision) {
          return fallback;
        }
        final prefs = await OwnedPrefs.instance();
        final doc = await _load(prefs);
        prefs.owner.requireCurrent();
        final result = await op(prefs, doc);
        prefs.owner.requireCurrent();
        return result;
      } catch (e) {
        debugPrint('FeedbackStore.$what: ${e.runtimeType}');
        return fallback;
      }
    });
  }

  /// Wszystkie sygnały w kolejce (także zablokowane), od najstarszego.
  Future<List<FeedbackSignal>> list() => _guarded('list',
      const <FeedbackSignal>[], (_, doc) async => List.unmodifiable(doc.items));

  /// Identyfikatory zablokowanych jawnych zgłoszeń.
  Future<Set<String>> blockedIds() => _guarded('blockedIds', const <String>{},
      (_, doc) async => Set.unmodifiable(doc.blocked));

  /// Pierwsze [max] NIEZABLOKOWANYCH sygnałów (najstarsze) BEZ usuwania —
  /// usuwa [markSent] albo [markRejected] po odpowiedzi serwera.
  Future<List<FeedbackSignal>> takeBatch([int max = kFeedbackBatchMax]) =>
      _take('takeBatch', max, null);

  /// Jak [takeBatch], ale tylko z jednej puli: jawne ([explicit] = true) albo
  /// automatyczne. Serwer liczy limity obu pul osobno, a partia mieszana
  /// podlega obu — dlatego uploader nie miesza ich w jednym żądaniu.
  Future<List<FeedbackSignal>> takePoolBatch({
    required bool explicit,
    bool diagnosticsOnly = false,
    int max = kFeedbackBatchMax,
  }) =>
      _take('takePoolBatch', max, explicit, diagnosticsOnly: diagnosticsOnly);

  Future<List<FeedbackSignal>> _take(String what, int max, bool? explicit,
          {bool diagnosticsOnly = false}) =>
      _guarded(what, const <FeedbackSignal>[], (_, doc) async {
        if (max <= 0) return const <FeedbackSignal>[];
        return List.unmodifiable(doc.items
            .where((e) => !doc.blocked.contains(e.id))
            .where((e) => explicit == null || e.isExplicit == explicit)
            .where((e) =>
                !diagnosticsOnly ||
                !e.isExplicit ||
                !privateReportTools.contains(e.tool))
            .take(max));
      });

  /// Dodaje sygnał (tekst jeszcze raz maskowany — [FeedbackSignal.sanitized]).
  /// false = nie wszedł (niezgodny z kontraktem albo kolejka pełna jawnych
  /// zgłoszeń). Ponowne dodanie tego samego `id` nic nie zmienia.
  Future<bool> add(FeedbackSignal raw, {Uint8List? approvedPhoto}) =>
      _guarded('add', false, (prefs, doc) async {
        final signal = raw.sanitized();
        if (!signal.isValidForUpload) return false;
        if (doc.items.any((e) => e.id == signal.id)) {
          return approvedPhoto == null && !doc.photos.containsKey(signal.id);
        }

        while (doc.items.length >= capacity) {
          final oldestAuto = doc.items.indexWhere((e) => !e.isExplicit);
          if (oldestAuto < 0) break;
          doc.items.removeAt(oldestAuto);
          doc.dropped++;
        }
        if (doc.items.length >= capacity) {
          // Same jawne zgłoszenia — żadne nie wypada.
          if (signal.isExplicit) return false;
          doc.dropped++;
          await _save(prefs, doc);
          return false;
        }
        doc.items.add(signal);
        if (approvedPhoto == null) {
          await _save(prefs, doc);
        } else {
          try {
            if (!await prefs.setBool(_cacheKey, true)) return false;
            doc.photos[signal.id] =
                await ReportPhotoCache.save(prefs.owner, signal, approvedPhoto);
            prefs.owner.requireCurrent();
            await _save(prefs, doc);
          } catch (_) {
            await ReportPhotoCache.remove(prefs.owner, signal.id);
            rethrow;
          }
        }
        return true;
      });

  Future<Set<String>> photoIds() => _guarded('photoIds', const <String>{},
      (_, doc) async => Set.unmodifiable(doc.photos.keys));

  /// Failure and missing photos must never silently become text-only submissions.
  Future<({bool attached, Uint8List? bytes})?> photoFor(FeedbackSignal item) =>
      _guarded<({bool attached, Uint8List? bytes})?>('photoFor', null,
          (prefs, doc) async {
        if (!doc.items.any(
            (s) => s.id == item.id && mapEquals(s.toJson(), item.toJson()))) {
          return null;
        }
        final digest = doc.photos[item.id];
        if (digest == null) return (attached: false, bytes: null);
        return (
          attached: true,
          bytes: await ReportPhotoCache.read(prefs.owner, item, digest)
        );
      });

  /// Usuwa jeden sygnał — decyzja użytkownika (np. „Moje zgłoszenia”).
  Future<bool> remove(String id) =>
      _guarded('remove', false, (prefs, doc) async {
        final before = doc.items.length;
        doc.items.removeWhere((e) => e.id == id);
        if (doc.items.length == before) return false;
        if (doc.photos.remove(id) != null) {
          await ReportPhotoCache.remove(prefs.owner, id);
        }
        doc.blocked.remove(id);
        await _save(prefs, doc);
        return true;
      });

  /// Usuwa sygnały przyjęte przez serwer. Zwraca liczbę usuniętych.
  Future<int> markSent(Iterable<String> ids) {
    final set = ids.toSet();
    return _guarded('markSent', 0, (prefs, doc) async {
      final before = doc.items.length;
      doc.items.removeWhere((e) => set.contains(e.id));
      final removed = before - doc.items.length;
      if (removed == 0) return 0;
      for (final id in set) {
        if (doc.photos.remove(id) != null) {
          await ReportPhotoCache.remove(prefs.owner, id);
        }
      }
      doc.blocked.removeAll(set);
      doc.sent += removed;
      await _save(prefs, doc);
      return removed;
    });
  }

  /// Odrzucone sygnały: AUTOMATYCZNE są usuwane (licznik `rejected`), jawne
  /// NIGDY — dostają blokadę jak w [markBlocked]. Zwraca liczbę usuniętych.
  Future<int> markRejected(Iterable<String> ids) {
    final set = ids.toSet();
    return _guarded('markRejected', 0, (prefs, doc) async {
      var changed = false;
      for (final e in doc.items) {
        if (e.isExplicit && set.contains(e.id) && doc.blocked.add(e.id)) {
          changed = true;
        }
      }
      final before = doc.items.length;
      doc.items.removeWhere((e) => !e.isExplicit && set.contains(e.id));
      final removed = before - doc.items.length;
      doc.rejected += removed;
      if (removed > 0 || changed) await _save(prefs, doc);
      return removed;
    });
  }

  /// Blokuje jawne zgłoszenia (serwer ich nie przyjmie w tej postaci):
  /// zostają w kolejce, automatyczna wysyłka je pomija. Zwraca liczbę nowo
  /// zablokowanych. Sygnały automatyczne są ignorowane.
  Future<int> markBlocked(Iterable<String> ids) {
    final set = ids.toSet();
    return _guarded('markBlocked', 0, (prefs, doc) async {
      var n = 0;
      for (final e in doc.items) {
        if (e.isExplicit && set.contains(e.id) && doc.blocked.add(e.id)) n++;
      }
      if (n > 0) await _save(prefs, doc);
      return n;
    });
  }

  Future<FeedbackQueueStats> stats() => _guarded(
        'stats',
        FeedbackQueueStats.empty,
        (_, doc) async => FeedbackQueueStats(
          count: doc.items.length,
          explicitCount: doc.items.where((e) => e.isExplicit).length,
          blocked: doc.blocked.length,
          dropped: doc.dropped,
          rejected: doc.rejected,
          sent: doc.sent,
          corrupt: doc.corrupt,
        ),
      );

  /// Usuwa kolejkę, liczniki i kopię uszkodzonego zapisu („Usuń moje dane”).
  Future<bool> clear() async {
    try {
      final owner = await LocalRecordOwner.capture();
      return await clearFor(owner);
    } catch (_) {
      return false;
    }
  }

  /// Account deletion may finish after another user signs in. Only remove
  /// keys that belonged to the owner captured before the server request.
  Future<bool> clearFor(LocalRecordOwner owner) => _serial(() async {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          // A lost cache flag must not discard the only remaining evidence of
          // photos. The queue or its recovery copy may be truncated, so check
          // for the JSON field directly, without restoring a deleted session.
          bool referencesPhotos(String key) {
            final raw = prefs.get(OwnedPrefs.keyFor(key, owner));
            return raw is String && raw.contains(RegExp(r'"photos"\s*:'));
          }

          if (prefs.containsKey(OwnedPrefs.keyFor(_cacheKey, owner)) ||
              referencesPhotos(prefsKey) ||
              referencesPhotos(corruptKey)) {
            await ReportPhotoCache.clear(owner);
          }
          final keys = [
            for (final k in [prefsKey, corruptKey, _cacheKey])
              OwnedPrefs.keyFor(k, owner)
          ];
          var removed = true;
          for (final key in keys) {
            if (!await prefs.remove(key)) removed = false;
          }
          await prefs.reload();
          return removed && !keys.any(prefs.containsKey);
        } catch (e) {
          debugPrint('FeedbackStore.clear: ${e.runtimeType}');
          return false;
        }
      });

  /// Tylko do testów: nowa kolejka operacji (stan jest w SharedPreferences).
  @visibleForTesting
  void resetForTest() {
    _tail = Future<void>.value();
  }

  // ── zapis / odczyt ──────────────────────────────────────────────────────

  Future<_QueueDoc> _load(SharedPreferences prefs) async {
    await prefs.reload();
    final doc = _QueueDoc();
    var damaged = false;
    String? raw;
    try {
      raw = prefs.getString(prefsKey);
    } catch (_) {
      // Pod kluczem leży wartość innego typu niż tekst.
      raw = '${prefs.get(prefsKey)}';
      damaged = true;
    }
    if (raw == null || raw.isEmpty) return doc;
    if (!damaged) damaged = !_parseInto(raw, doc);

    if (damaged) {
      final existing = prefs.get(corruptKey);
      if (existing != null && existing != raw) {
        throw StateError('Different feedback queue is already backed up');
      }
      if (existing == null && !await prefs.setString(corruptKey, raw)) {
        throw StateError('Could not back up feedback queue');
      }
      await prefs.reload();
      if (prefs.get(corruptKey) != raw) {
        throw StateError('Feedback queue backup was not persisted');
      }
      doc.corrupt = true;
      await _save(prefs, doc);
    }
    return doc;
  }

  Future<void> _save(SharedPreferences prefs, _QueueDoc doc) async {
    final encoded = jsonEncode(doc.toJson());
    final ok = await prefs.setString(prefsKey, encoded);
    if (!ok) throw StateError('prefs write failed');
    await prefs.reload();
    if (prefs.getString(prefsKey) != encoded) {
      throw StateError('feedback queue was not persisted');
    }
  }

  /// Wypełnia [doc] z zapisu. false = coś było uszkodzone (ocalałe elementy
  /// i liczniki zostają w [doc]).
  static bool _parseInto(String raw, _QueueDoc doc) {
    var intact = true;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return false;
      doc.dropped = _count(decoded['dropped']);
      doc.rejected = _count(decoded['rejected']);
      doc.sent = _count(decoded['sent']);
      doc.corrupt = decoded['corrupt'] == true;
      final items = decoded['items'];
      if (items is! List) return false;
      final seen = <String>{};
      for (final e in items) {
        try {
          if (e is! Map) throw const FormatException('item');
          final s = FeedbackSignal.fromJson(Map<String, Object?>.from(e));
          if (seen.add(s.id)) doc.items.add(s);
        } on FormatException {
          intact = false;
        } on TypeError {
          intact = false;
        }
      }
      final photos = decoded['photos'];
      if (photos is Map) {
        for (final signal in doc.items) {
          if (signal.isExplicit && photos.containsKey(signal.id)) {
            doc.photos[signal.id] =
                photos[signal.id] is String ? photos[signal.id] as String : '';
          }
        }
      }
      final blocked = decoded['blocked'];
      if (blocked is List) {
        final explicitIds = {
          for (final s in doc.items)
            if (s.isExplicit) s.id,
        };
        doc.blocked
            .addAll(blocked.whereType<String>().where(explicitIds.contains));
      }
    } on FormatException {
      return false;
    }
    return intact;
  }

  static int _count(Object? v) => v is int && v >= 0 ? v : 0;
}

class _QueueDoc {
  final List<FeedbackSignal> items = [];
  final Set<String> blocked = {};
  final Map<String, String> photos = {};
  int dropped = 0;
  int rejected = 0;
  int sent = 0;
  bool corrupt = false;

  Map<String, Object?> toJson() => {
        'v': 1,
        'items': [for (final s in items) s.toJson()],
        if (photos.isNotEmpty) 'photos': photos,
        'blocked': [
          for (final s in items)
            if (blocked.contains(s.id)) s.id,
        ],
        'dropped': dropped,
        'rejected': rejected,
        'sent': sent,
        'corrupt': corrupt,
      };
}
