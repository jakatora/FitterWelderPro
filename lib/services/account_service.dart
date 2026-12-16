import '../legal/legal_version.dart';
import 'dart:convert';
import 'trade_fields.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import '../config/backend_config.dart';

/// Railway identity. Passwords are never persisted; session uses OS storage.
class AccountService extends ChangeNotifier {
  AccountService._()
      : _client = http.Client(),
        _storage = const FlutterSecureStorage(),
        _baseUrl = BackendConfig.baseUrl;
  @visibleForTesting
  AccountService.forTesting(this._client,
      {String baseUrl = 'http://localhost',
      FlutterSecureStorage storage = const FlutterSecureStorage()})
      : _baseUrl = baseUrl,
        _storage = storage;
  final http.Client _client;
  final String _baseUrl;
  static AccountService instance = AccountService._();
  final FlutterSecureStorage _storage;
  static const _key = 'railway_account_session_v1';
  static const _ownerKey = 'railway_account_local_owner_v1';
  Map<String, dynamic>? account;
  String? _token;
  String? _localOwnerId;

  /// Previously verified ID bound to this exact OS-stored session token.
  /// For local data partitioning only; never grants server access/admin role.
  String? get localOwnerId => _localOwnerId;

  Future<void> _writeOwnerCache(String? token, String? id) async {
    try {
      if (token == null || id == null) {
        await _storage.delete(key: _ownerKey);
      } else {
        await _storage.write(
            key: _ownerKey, value: jsonEncode({'token': token, 'id': id}));
      }
    } catch (_) {
      // Optional offline cache: failure must not break sign-in. A stale cache
      // cannot match a different token and is ignored during restoration.
    }
  }

  Future<void>? _loading;
  bool _loaded = false;
  int _sessionRevision = 0;
  int _profileRevision = 0;
  int get profileRevision => _profileRevision;
  int _authEpoch = 0;
  final Set<Future<VoidCallback> Function()> _sessionPreparers = {};
  Future<void>? _sessionChangeTail;

  /// Local editors can flush and freeze their old-owner data before an explicit
  /// session replacement. The returned callback unlocks after success/failure.
  void addSessionPreparer(Future<VoidCallback> Function() prepare) =>
      _sessionPreparers.add(prepare);
  void removeSessionPreparer(Future<VoidCallback> Function() prepare) =>
      _sessionPreparers.remove(prepare);

  Future<List<VoidCallback>> _prepareSessionData(void Function() validate) {
    Future<List<VoidCallback>> prepare() async {
      validate();
      final releases = <VoidCallback>[];
      try {
        for (final prepareEditor in List.of(_sessionPreparers)) {
          releases.add(await prepareEditor());
        }
        validate();
        return releases;
      } catch (_) {
        for (final release in releases.reversed) {
          release();
        }
        rethrow;
      }
    }

    final tail = _sessionChangeTail;
    final result = tail == null
        ? Future<List<VoidCallback>>.sync(prepare)
        : tail.then((_) => prepare());
    _sessionChangeTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<T> _withPreparedSession<T>(Future<T> Function() change,
      {required void Function() validate}) async {
    // Serialize local preparation only. A superseding sign-in must not wait
    // for an obsolete logout HTTP response; token writes remain serialized.
    final releases = await _prepareSessionData(validate);
    try {
      validate();
      return await change();
    } finally {
      for (final release in releases.reversed) {
        release();
      }
    }
  }

  void _validateTransition(int epoch, int revision) {
    _requireSession(revision);
    if (epoch != _authEpoch) {
      throw AccountException(
          'Zmiana konta anulowana / Account change cancelled');
    }
  }

  Future<void>? _storageTail;

  Future<T> _stored<T>(Future<T> Function() operation) {
    final tail = _storageTail;
    final next = tail == null
        ? Future<T>.sync(operation)
        : tail.then((_) => operation());
    _storageTail =
        next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  void _requireSession(int revision) {
    if (revision != _sessionRevision) {
      throw AccountException(
          'Sesja zmieniła się. Spróbuj ponownie. / Session changed. Please try again.');
    }
  }

  /// Changes only when the authenticated session changes, never on profile edits.
  int get sessionRevision => _sessionRevision;
  String? get chatDisplayName {
    final name = account?['displayName'];
    return name is String && name.trim().isNotEmpty ? name.trim() : null;
  }

  bool get isAdmin => account?['role'] == 'admin';

  /// A retained token whose identity could not yet be verified, e.g. offline.
  bool get needsIdentityRefresh => _token != null && account == null;

  Future<void> refreshIdentity() async {
    await load();
    if (!needsIdentityRefresh) return;
    final revision = _sessionRevision;
    final response = await request('GET', '/me');
    _requireSession(revision);
    account = _confirmedIdentity(response, expectedOwner: _localOwnerId);
    await _cacheVerifiedOwner(revision);
    notifyListeners();
  }

  Future<void> _cacheVerifiedOwner(int revision) async {
    final id = account?['id'];
    _localOwnerId = id is String && id.isNotEmpty ? id : null;
    await _stored(() async {
      _requireSession(revision);
      await _writeOwnerCache(_token, _localOwnerId);
      if (revision != _sessionRevision) {
        await _writeOwnerCache(_token, _localOwnerId);
      }
    });
    _requireSession(revision);
  }

  Future<void> refreshProfile() async {
    final revision = _sessionRevision, owner = account?['id'];
    if (owner == null) throw AccountException('Zaloguj się / Sign in');
    final response = await request('GET', '/me');
    _requireSession(revision);
    final updated = response['account'];
    if (updated is! Map || updated['id'] != owner) {
      throw AccountException(
          'Nie potwierdzono profilu / Profile was not confirmed');
    }
    account = Map<String, dynamic>.from(updated);
    _profileRevision++;
    notifyListeners();
  }

  Future<void> load() {
    if (_loaded) return Future.value();
    return _loading ??= _restore().then((_) {
      _loaded = true;
    }).whenComplete(() {
      _loading = null;
    });
  }

  Future<void> _restore() async {
    final epoch = _authEpoch, revision = _sessionRevision;
    final stored = await _stored(() => _storage.read(key: _key));
    if (epoch != _authEpoch || revision != _sessionRevision) return;
    _token = stored;
    if (_token == null) return;
    String? cached;
    try {
      cached = await _stored(() => _storage.read(key: _ownerKey));
    } catch (_) {/* optional */}
    if (epoch != _authEpoch || revision != _sessionRevision) return;
    try {
      final owner = jsonDecode(cached ?? '{}');
      final id = owner is Map && owner['token'] == stored ? owner['id'] : null;
      _localOwnerId = id is String && id.isNotEmpty ? id : null;
    } catch (_) {
      _localOwnerId = null;
    }
    _sessionRevision++;
    final restoredRevision = _sessionRevision;
    notifyListeners();
    try {
      final r = await request('GET', '/me');
      _requireSession(restoredRevision);
      account = _confirmedIdentity(r, expectedOwner: _localOwnerId);
      await _cacheVerifiedOwner(restoredRevision);
      notifyListeners();
    } catch (_) {
      // A network failure must not erase a valid session.
    }
  }

  Future<Map<String, String>> headers() async {
    await load();
    return {if (_token != null) 'Authorization': 'Bearer $_token'};
  }

  Future<http.Response> _send(http.Request request) {
    return _client.send(request).then(http.Response.fromStream)
        .timeout(const Duration(seconds: 20));
  }

  static Map<String, dynamic>? _responseObject(http.Response response) {
    try {
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      return data is Map<String, dynamic> ? data : null;
    } on FormatException {
      return null;
    }
  }

  static AccountException _responseError(
      int status, Map<String, dynamic>? data) {
    final error = data?['error'];
    final message = error is Map ? error['message'] : null;
    return AccountException(
      message is String && message.trim().isNotEmpty ? message : switch (status) {
        401 => 'Zaloguj się ponownie. / Sign in again.',
        429 => 'Za dużo prób. Spróbuj ponownie później. / Too many attempts. Try again later.',
        _ => 'Serwer nie zrealizował żądania. Spróbuj ponownie. / The server could not complete the request. Please try again.',
      },
      status: status,
    );
  }

  static Map<String, dynamic> _confirmedIdentity(Map<String, dynamic> data,
      {String? expectedOwner}) {
    final identity = data['account'];
    final id = identity is Map<String, dynamic> ? identity['id'] : null;
    if (identity is! Map<String, dynamic> || id is! String ||
        id.trim().isEmpty || (expectedOwner != null && expectedOwner != id)) {
      throw AccountException(
          'Serwer nie potwierdził tożsamości konta. / The server did not confirm the account identity.');
    }
    return identity;
  }

  Future<Map<String, dynamic>> request(String method, String path,
      [Map<String, dynamic>? body]) async {
    final revision = _sessionRevision;
    final epoch = _authEpoch;
    final credentials = path == '/login' || path == '/register';
    final req =
        http.Request(method, Uri.parse('$_baseUrl/api/fitter/account$path'));
    req.headers.addAll({
      'Content-Type': 'application/json',
      if (_token != null) 'Authorization': 'Bearer $_token'
    });
    if (body != null) req.body = jsonEncode(body);
    final response = await _send(req);
    if (!credentials) _requireSession(revision);
    final data = _responseObject(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (response.statusCode == 401 &&
          !credentials &&
          epoch == _authEpoch &&
          path != '/password' &&
          method != 'DELETE') {
        await _eraseSession();
      }
      throw _responseError(response.statusCode, data);
    }
    if (data == null) {
      throw AccountException(
          'Nie można odczytać odpowiedzi serwera. Spróbuj ponownie. / The server response could not be read. Please try again.');
    }
    return data;
  }

  /// Removes local account data only after the server confirms deletion.
  /// A later login is never invalidated by an older deletion response.
  Future<void> deleteAccount(
    String password, {
    required int expectedRevision,
    String? feedbackId,
    required Future<void> Function() clearDeletedAccountMemory,
  }) async {
    _requireSession(expectedRevision);
    final token = _token;
    if (token == null) throw AccountException('Zaloguj się / Sign in');
    http.Request requestFor(String method, String path) =>
        http.Request(method, Uri.parse('$_baseUrl/api/fitter/account/$path'))
          ..followRedirects = false
          ..headers.addAll({
            'Authorization': 'Bearer $token',
            if (feedbackId != null) 'X-Feedback-Id': feedbackId,
          });
    bool confirmed(http.Response? response) {
      if (response == null || response.statusCode != 200) return false;
      final data = _responseObject(response);
      return data?['ok'] == true &&
          (feedbackId == null || data?['feedbackErased'] == true);
    }

    final req = requestFor('DELETE', 'me')
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'password': password,
        // A server without support rejects this field instead of deleting
        // just the account and leaving the report ID inaccessible.
        if (feedbackId != null) 'eraseFeedback': true,
      });
    http.Response? response;
    try {
      response = await _send(req);
    } on Exception {
      // The server might have committed before the connection dropped.
    }
    if (!confirmed(response)) {
      final status = response?.statusCode;
      http.Response? receipt;
      if (status == null || status == 401 || status >= 500 || status < 300) {
        // Read-only, with the original session. Never replay the password.
        try {
          receipt = await _send(requestFor('GET', 'deletion-receipt'));
        } on Exception {
          // Local data must be retained without a positive acknowledgement.
        }
      }
      if (!confirmed(receipt)) {
        if (response != null && response.statusCode >= 400) {
          throw _responseError(response.statusCode, _responseObject(response));
        }
        throw AccountException(
            'Brak potwierdzenia usunięcia. Zachowano dane lokalne. Sprawdź połączenie i spróbuj ponownie. / Deletion was not confirmed. Local data was kept. Check your connection and try again.');
      }
    }
    Object? cleanupError;
    try {
      await clearDeletedAccountMemory();
    } catch (error) {
      cleanupError = error;
    } finally {
      if (expectedRevision == _sessionRevision) await _eraseSession();
    }
    if (cleanupError != null) {
      throw AccountException(
          'Konto usunięto, ale nie udało się usunąć wszystkich lokalnych danych z urządzenia. / The account was deleted, but some local data could not be removed from this device.');
    }
  }

  Future<void> signIn(String email, String password) =>
      _authenticate('/login', {'email': email.trim(), 'password': password});

  static String _newNickname() {
    final suffix = const Uuid().v4().replaceAll('-', '').substring(0, 12);
    return 'FWP-$suffix';
  }

  Future<void> register(String email, String password, {String? displayName}) {
    final label = displayName?.trim().replaceAll(RegExp(r'\s+'), ' ') ?? '';
    // The existing API stores a public label, independently of the email.
    return _authenticate('/register', {
      'email': email.trim(),
      'password': password,
      'displayName': label.isEmpty ? _newNickname() : label,
      'legalVersion': kLegalVersion,
    });
  }

  Future<void> _authenticate(String route, Map<String, dynamic> body) async {
    final epoch = ++_authEpoch, revision = _sessionRevision;
    final r = await request('POST', route, body);
    final token = r['token'];
    if (token is! String || token.trim().isEmpty) {
      throw AccountException(
          'Serwer nie potwierdził sesji. Spróbuj ponownie. / The server did not confirm the session. Please try again.');
    }
    final identity = _confirmedIdentity(r);
    await _withPreparedSession(
        () => _stored(() async {
              _requireSession(revision);
              if (epoch != _authEpoch) {
                throw AccountException(
                    'Logowanie anulowane / Sign-in cancelled');
              }
              await _storage.write(key: _key, value: token);
              final id = identity['id'] as String;
              await _writeOwnerCache(token, id);
              if (epoch != _authEpoch || revision != _sessionRevision) {
                // This write cannot race another queued write. Restore the active
                // session if logout/a newer sign-in superseded it while storage waited.
                await _storage.write(key: _key, value: _token);
                await _writeOwnerCache(_token, _localOwnerId);
                throw AccountException(
                    'Logowanie anulowane / Sign-in cancelled');
              }
              _token = token;
              _localOwnerId = id;
              _loaded = true;
              account = identity;
              _sessionRevision++;
              notifyListeners();
            }),
        validate: () => _validateTransition(epoch, revision));
  }

  Future<void> saveProfile(Map<String, dynamic> profile) async {
    final revision = _sessionRevision;
    final r = await request('PUT', '/profile', {
      ...profile,
      if (profile.containsKey('trade')) 'profileTag':account?['profileTag'],
      if (profile['displayName'] is String &&
          (profile['displayName'] as String).trim().isEmpty)
        'displayName': _newNickname(),
    });
    _requireSession(revision);
    final confirmed = _confirmedIdentity(r, expectedOwner: _localOwnerId);
    if (profile.containsKey('trade') &&
        (!supportsTrade(confirmed) ||
            confirmed['publicProfile'] != profile['publicProfile'] ||
            jsonEncode(tradeValues(confirmed)) != jsonEncode(profile['trade']))) {
      throw AccountException('Nie potwierdzono ustawień profilu. / Profile settings were not confirmed.');
    }
    account = confirmed;
    _profileRevision++;
    notifyListeners();
  }

  Future<void> changePassword({
    required String current,
    required String replacement,
    required int expectedRevision,
  }) async {
    _requireSession(expectedRevision);
    final epoch = ++_authEpoch;
    await _withPreparedSession(() async {
      final result = await request('POST', '/password', {
        'currentPassword': current,
        'password': replacement,
      });
      _requireSession(expectedRevision);
      if (result['ok'] != true) {
        throw AccountException(
          'Serwer nie potwierdził zmiany hasła. / The server did not confirm the password change.');
      }
      await _eraseSession();
    }, validate: () => _validateTransition(epoch, expectedRevision));
  }

  Future<void> signOut() async {
    final epoch = ++_authEpoch, revision = _sessionRevision;
    await _withPreparedSession(() async {
      // Flush succeeds before revoking the only server credential we hold.
      try {
        await request('POST', '/logout');
      } on AccountException catch (error) {
        // A rejected credential is already signed out by request(). An
        // ordinary logout should finish cleanly in the resulting guest state.
        if (error.status == 401 && _token == null && account == null) return;
        rethrow;
      }
      _validateTransition(epoch, revision);
      await _eraseSession();
    }, validate: () => _validateTransition(epoch, revision));
  }

  Future<void> forgetSession() async {
    final epoch = ++_authEpoch, revision = _sessionRevision;
    await _withPreparedSession(_eraseSession,
        validate: () => _validateTransition(epoch, revision));
  }

  /// The server has already revoked/deleted this identity. Local write errors
  /// must not keep a revoked identity active or block credential erasure.
  Future<void> invalidateSession() => _eraseSession();

  Future<void> _eraseSession() async {
    _authEpoch++;
    _loaded = true;
    _token = null;
    _localOwnerId = null;
    account = null;
    _sessionRevision++;
    final erased = _stored(() async {
      await _storage.delete(key: _key);
      await _writeOwnerCache(null, null);
    });
    notifyListeners();
    await erased;
  }
}

class AccountException implements Exception {
  final String message;
  final int? status;
  AccountException(this.message, {this.status});

  String forLanguage({required bool english}) {
    final separator = message.indexOf(' / ');
    if (separator >= 0) {
      return english ? message.substring(separator + 3) : message.substring(0, separator);
    }
    if (!english) return message;
    return switch (message) {
      'Nieprawidłowy e-mail lub hasło.' => 'The email address or password is incorrect.',
      'Nieprawidłowe hasło.' => 'Incorrect password.',
      'Nie można utworzyć konta dla tych danych.' => 'An account could not be created with these details.',
      'Sprawdź dane formularza. Hasło musi mieć 12–128 znaków.' => 'Check the form. The password must be 12–128 characters long.',
      'Sprawdź dane zawodowe profilu i dopuszczalne wartości.' => 'Check the values in your professional profile.',
      'Profil zmienił się. Wczytaj go ponownie przed zmianą.' => 'Your profile changed. Reload it before editing.',
      'Za dużo prób. Spróbuj za 15 minut.' => 'Too many attempts. Try again in 15 minutes.',
      'Zaloguj się ponownie.' => 'Sign in again.',
      _ => message,
    };
  }

  @override
  String toString() => message;
}
