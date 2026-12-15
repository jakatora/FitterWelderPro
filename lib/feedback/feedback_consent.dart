// Zgoda „Pomóż ulepszać aplikację” i identyfikator instalacji do feedbacku.
//
// - `feedback_consent_v1`: domyślnie BRAK zgody. Przy zgodzie zapisujemy
//   {"granted":true,"at":<ISO UTC>,"policy":<kLegalUpdated>} — datę polityki,
//   którą użytkownik widział. Każde konto i gość mają osobną zgodę oraz ID.
// - `feedback_install_id`: losowy identyfikator (Random.secure, base64url,
//   32 znaki) wysyłany jako nagłówek `X-Feedback-Id`. To NIE jest `device_id`
//   czatu i nie da się go z nim powiązać; służy tylko limitom serwera
//   i kasowaniu zgłoszeń („Usuń moje dane”).

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';
import '../services/owned_prefs.dart';
import '../legal/legal_texts.dart';
import 'feedback_store.dart';

@immutable
class FeedbackConsentState {
  const FeedbackConsentState({required this.granted, this.at, this.policy});

  static const FeedbackConsentState none = FeedbackConsentState(granted: false);

  final bool granted;

  /// Kiedy udzielono zgody (UTC).
  final DateTime? at;

  /// `kLegalUpdated` z chwili udzielenia zgody.
  final String? policy;
}

class FeedbackConsent {
  FeedbackConsent._();
  static final FeedbackConsent instance = FeedbackConsent._();

  static const String prefsKey = 'feedback_consent_v1';
  static const String installIdKey = 'feedback_install_id';

  /// Format identyfikatora przyjmowany przez backend.
  static final RegExp installIdFormat = RegExp(r'^[A-Za-z0-9_-]{22,64}$');

  // Unscoped legacy keys remain accessible only to the offline guest.
  final _revoked = <String>{};
  Future<void>? _consentWrites;

  Future<T> _serialConsent<T>(Future<T> Function() operation) {
    final previous = _consentWrites;
    final result =
        previous == null ? operation() : previous.then((_) => operation());
    final settled =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _consentWrites = settled;
    unawaited(settled.then((_) {
      if (identical(_consentWrites, settled)) _consentWrites = null;
    }));
    return result;
  }

  Future<FeedbackConsentState> read() {
    final capture = _capture();
    return _serialConsent(() async {
      try {
        final owner = await capture;
        if (owner == null) return FeedbackConsentState.none;
        final prefs = await OwnedPrefs.instance(() async => owner);
        await prefs.reload();
        prefs.owner.requireCurrent();
        if (_revoked.contains(prefs.owner.key)) {
          return FeedbackConsentState.none;
        }
        final raw = prefs.getString(prefsKey);
        if (raw == null || raw.isEmpty) return FeedbackConsentState.none;
        final decoded = jsonDecode(raw);
        if (decoded is! Map || decoded['granted'] != true) {
          return FeedbackConsentState.none;
        }
        final at = decoded['at'];
        final policy = decoded['policy'];
        return FeedbackConsentState(
          granted: true,
          at: at is String ? DateTime.tryParse(at)?.toUtc() : null,
          policy: policy is String ? policy : null,
        );
      } catch (e) {
        // Nieczytelny zapis = brak zgody (bezpieczna strona).
        debugPrint('FeedbackConsent.read: ${e.runtimeType}');
        return FeedbackConsentState.none;
      }
    });
  }

  Future<bool> isGranted() async => (await read()).granted;

  /// Zapisuje zgodę z datą polityki [kLegalUpdated]. false = zapis się nie udał.
  Future<bool> grant({DateTime? now}) {
    final capture = _capture();
    return _serialConsent(() async {
      try {
        final owner = await capture;
        if (owner == null) return false;
        final prefs = await OwnedPrefs.instance(() async => owner);
        final encoded = jsonEncode({
          'granted': true,
          'at': (now ?? DateTime.now()).toUtc().toIso8601String(),
          'policy': kLegalUpdated,
        });
        if (!await prefs.setString(prefsKey, encoded)) return false;
        await prefs.reload();
        final persisted = prefs.getString(prefsKey) == encoded;
        owner.requireCurrent();
        if (persisted) _revoked.remove(owner.key);
        return persisted;
      } catch (e) {
        debugPrint('FeedbackConsent.grant: ${e.runtimeType}');
        return false;
      }
    });
  }

  /// Cofnięcie zgody: od teraz nic nie jest wysyłane. Kolejka i identyfikator
  /// zostają (identyfikator jest potrzebny do skasowania danych na serwerze).
  Future<bool> revoke({LocalRecordOwner? owner}) {
    final capture = _capture(owner);
    return _serialConsent(() async {
      try {
        final target = await capture;
        if (target == null) return false;
        _revoked.add(target.key);
        final prefs = await SharedPreferences.getInstance();
        final key = OwnedPrefs.keyFor(prefsKey, target);
        final removed = await prefs.remove(key);
        await prefs.reload();
        return removed && !prefs.containsKey(key);
      } catch (e) {
        debugPrint('FeedbackConsent.revoke: ${e.runtimeType}');
        return false;
      }
    });
  }

  // Capture before entering the write queue. A session transition while
  // waiting may abort an operation but can never retarget it.
  Future<LocalRecordOwner?> _capture([LocalRecordOwner? bound]) async {
    try {
      return bound ?? await LocalRecordOwner.capture();
    } catch (_) {
      return null;
    }
  }

  Future<String> installId() {
    final capture = _capture();
    return _serialConsent(() async {
      final owner = await capture;
      if (owner == null) throw StateError('Unknown feedback owner');
      final prefs = await OwnedPrefs.instance(() async => owner);
      final result = await _loadOrCreateId(prefs);
      owner.requireCurrent();
      return result;
    });
  }

  Future<String> _loadOrCreateId(OwnedPrefs prefs) async {
    await prefs.reload();
    final stored = prefs.getString(installIdKey);
    if (stored != null && installIdFormat.hasMatch(stored)) return stored;
    final id = generateInstallId();
    if (!await prefs.setString(installIdKey, id)) {
      throw StateError('Could not save feedback installation ID');
    }
    await prefs.reload();
    if (prefs.getString(installIdKey) != id) {
      throw StateError('Feedback installation ID was not persisted');
    }
    return id;
  }

  /// Zapisany identyfikator BEZ tworzenia nowego (np. do kasowania na
  /// serwerze: null = ta instalacja nic nie wysłała pod identyfikatorem).
  Future<String?> storedInstallId({LocalRecordOwner? owner}) async {
    final target = owner ?? await LocalRecordOwner.capture();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (owner == null) target.requireCurrent();
    final stored = prefs.get(OwnedPrefs.keyFor(installIdKey, target));
    if (stored == null) return null;
    if (stored is! String || !installIdFormat.hasMatch(stored)) {
      throw const FormatException('Invalid stored feedback installation ID');
    }
    return stored;
  }

  /// Lokalne skasowanie wszystkiego: zgoda, identyfikator i cała kolejka (z
  /// kopią uszkodzonego zapisu). NIE wołaj tego wprost z „Usuń moje dane” —
  /// użyj `eraseAllFeedback` (feedback_uploader.dart), które najpierw czeka na
  /// wysyłkę w toku i kasuje dane na serwerze, a identyfikator usuwa dopiero
  /// po sukcesie.
  Future<bool> clearAll({LocalRecordOwner? owner}) {
    final capture = _capture(owner);
    return _serialConsent(() async {
      try {
        final target = await capture;
        if (target == null) return false;
        _revoked.add(target.key);
        if (!await FeedbackStore.instance.clearFor(target)) return false;
        final prefs = await SharedPreferences.getInstance();
        for (final key in [prefsKey, installIdKey]) {
          final scoped = OwnedPrefs.keyFor(key, target);
          if (!await prefs.remove(scoped)) return false;
          await prefs.reload();
          if (prefs.containsKey(scoped)) return false;
        }
        return true;
      } catch (e) {
        debugPrint('FeedbackConsent.clearAll: ${e.runtimeType}');
        return false;
      }
    });
  }

  /// 24 bajty z `Random.secure()` w base64url bez dopełnienia = 32 znaki.
  @visibleForTesting
  static String generateInstallId([math.Random? random]) {
    final r = random ?? math.Random.secure();
    final bytes = List<int>.generate(24, (_) => r.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  @visibleForTesting
  void resetForTest() {
    _revoked.clear();
    _consentWrites = null;
  }
}

/// Skrót: identyfikator instalacji do feedbacku (lazy, losowy).
Future<String> feedbackInstallId() => FeedbackConsent.instance.installId();
