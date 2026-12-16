part of 'account_service.dart';

/// Stored only after remote confirmation. No bearer token, report identifier,
/// password, file path or submitted text is needed for a local retry.
class _ConfirmedCleanup {
  final String id;
  final String session;
  final String reports;

  _ConfirmedCleanup(this.id, this.session, this.reports);

  static String digest(String? value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  Map<String, String> encode(String origin) => {
        'id': id,
        'session': session,
        'reports': reports,
        'checksum': digest(jsonEncode([origin, id, session, reports])),
      };

  static _ConfirmedCleanup? decode(Object? entry, String origin) {
    if (entry
        case {
          'id': String id,
          'session': String session,
          'reports': String reports,
          'checksum': String checksum
        }) {
      final item = _ConfirmedCleanup(id, session, reports);
      if (id.trim().isNotEmpty && item.encode(origin)['checksum'] == checksum) {
        return item;
      }
    }
    return null;
  }
}

/// Access is serialized with the other secure storage writes. Never hold
/// that lock while waiting for the consent and photo queues to drain.
extension _CleanupJournal on AccountService {
  static const _journalKey = 'railway_confirmed_cleanup_v1';

  Future<List<_ConfirmedCleanup>> _readJournal() async {
    final raw = await _storage.read(key: _journalKey);
    if (raw == null) return [];
    final rows = jsonDecode(raw);
    if (rows is! List) throw const FormatException('Invalid cleanup list');
    return [
      for (final row in rows)
        if (_ConfirmedCleanup.decode(row, _baseUrl) case final entry?) entry
    ];
  }

  Future<void> _record(_ConfirmedCleanup ticket, {required bool done}) =>
      _stored(() async {
        final rows = await _readJournal();
        rows.removeWhere(
            (e) => e.session == ticket.session && e.id == ticket.id);
        if (!done) rows.add(ticket);
        if (rows.isEmpty) {
          await _storage.delete(key: _journalKey);
          if (await _storage.read(key: _journalKey) != null) {
            throw StateError('Local cleanup was not retired');
          }
        } else {
          final value = jsonEncode([for (final e in rows) e.encode(_baseUrl)]);
          await _storage.write(key: _journalKey, value: value);
          if (await _storage.read(key: _journalKey) != value) {
            throw StateError('Local cleanup was not recorded');
          }
        }
      });

  Future<void> _resume(_ConfirmedCleanup ticket) async {
    final owner = LocalRecordOwner.deleted(ticket.id);
    final current =
        await FeedbackConsent.instance.storedInstallId(owner: owner);
    // A previous attempt can already have removed the report ID. Never
    // erase a replacement ID or a newly signed-in account with the same ID.
    if (_localOwnerId == ticket.id ||
        (current != null &&
            _ConfirmedCleanup.digest(current) != ticket.reports)) {
      // A newer scope supersedes this retry permanently, even after logout.
      await _record(ticket, done: true);
      return;
    }
    await resumeAccountCleanup(owner);
    await _record(ticket, done: true);
  }

  void _trackCleanup(Future<void> cleanup) {
    final previous = _recoveredCleanup;
    _recoveredCleanup = Future.wait<void>([
      if (previous != null) previous,
      cleanup.catchError((Object error) {
        debugPrint('Account cleanup: ${error.runtimeType}');
      }),
    ]).then((_) {});
  }

  Future<void> _finishConfirmed(String id, String token, String? feedbackId,
      int revision, Future<void> Function() clear,
      {required bool restoring}) async {
    final ticket = _ConfirmedCleanup(id, _ConfirmedCleanup.digest(token),
        _ConfirmedCleanup.digest(feedbackId));
    var recorded = false;
    try {
      await _record(ticket, done: false);
      recorded = true;
    } catch (error) {
      // The server already deleted this identity. Even on a storage failure,
      // revoke it locally and attempt all cleanup immediately.
      debugPrint('Account cleanup storage: ${error.runtimeType}');
    }
    var revoked = false;
    Future<void> drain() async {
      await clear();
      if (recorded && revoked) await _record(ticket, done: true);
    }

    try {
      if (revision == _sessionRevision) await _eraseSession();
      revoked = true;
    } finally {
      if (restoring) {
        // Queue readers may themselves be waiting on loadIdentity().
        _trackCleanup(drain());
      } else {
        await drain();
      }
    }
  }
}
