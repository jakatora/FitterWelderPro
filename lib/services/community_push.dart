import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../i18n/app_language.dart';
import 'account_service.dart';
import 'api_client.dart';
import 'community_session.dart';
import 'premium_service.dart';

typedef _Session = ({AccountService account, int revision, String? owner});

class CommunityPush extends ChangeNotifier {
  static final instance = CommunityPush._();
  CommunityPush._();
  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  static const _ownerKey = 'community_push_owner_v1';
  final _opened = StreamController<int?>.broadcast();
  final _received = StreamController<int?>.broadcast();
  Stream<int?> get opened => _opened.stream;
  Stream<int?> get received => _received.stream;
  bool _ready = false;
  Future<void>? _tail;

  static const _revokingKey = 'community_push_revoking_v1';
  _Session get _session {
    final account = AccountService.instance;
    return (
      account: account,
      revision: account.sessionRevision,
      owner: account.account?['id'] as String?
    );
  }

  _Session? _active;
  _Session? _stopping;
  _Session? _unconfirmed;
  bool get needsSync => enabled && _unconfirmed == _session;
  bool get enabled => _active != null && _active == _session;
  bool get pendingRemoval => _stopping != null && _stopping == _session;

  void _state(
      {_Session? active, _Session? stopping, bool unconfirmed = false}) {
    final retry = unconfirmed ? active : null;
    if (_active == active && _stopping == stopping && _unconfirmed == retry) {
      return;
    }
    _unconfirmed = retry;
    _active = active;
    _stopping = stopping;
    notifyListeners();
  }

  void _check(_Session session) {
    if (_session != session) throw StateError('Account changed');
  }

  bool _allowed(AuthorizationStatus status) =>
      status == AuthorizationStatus.authorized ||
      status == AuthorizationStatus.provisional;

  Future<T> _serial<T>(Future<T> Function() work) {
    final result = (_tail ?? Future<void>.value()).then((_) => work());
    late final Future<void> done;
    void finish() {
      if (_tail == done) _tail = null;
    }

    done = result.then<void>((_) => finish(), onError: (_, __) => finish());
    _tail = done;
    return result;
  }

  static int? activityId(Map<String, dynamic> data) {
    final id = int.tryParse(data['activity_id']?.toString() ?? '');
    return id != null && id > 0 && id < 9007199254740991 ? id : null;
  }

  Future<void> _initialize() async {
    await Firebase.initializeApp();

    FirebaseMessaging.onMessageOpenedApp.listen((m) {
      if (enabled && m.data['screen'] == 'activity') {
        _opened.add(activityId(m.data));
      }
    });
    FirebaseMessaging.onMessage.listen((m) {
      if (enabled && m.data['screen'] == 'activity') {
        _received.add(activityId(m.data));
      }
    });
    FirebaseMessaging.instance.onTokenRefresh.listen((token) {
      final session = _active;
      if (!enabled || session == null) return;
      unawaited(_serial(() async {
        if (!enabled || session != _active) return;
        final status =
            await FirebaseMessaging.instance.getNotificationSettings();
        _check(session);
        if (!_allowed(status.authorizationStatus)) {
          await _revoke(session, await SharedPreferences.getInstance());
          return;
        }
        await _refreshRegistration(session, token: token);
      }).catchError((_) {}));
    });
  }

  Future<void> _init() async {
    // Called only inside the serialized queue.
    if (_ready) return;
    await _initialize();
    _ready = true;
  }

  Future<void> _device(_Session session, {String? token}) async {
    _check(session);
    final device = await PremiumService.instance.authHeaders();
    _check(session);
    final response = await withCommunitySession((headers) {
      _check(session);
      return ApiClient.instance
          .postJson('/api/fitter/activity/device', headers: {
        ...device,
        ...headers
      }, body: {
        'enabled': token != null,
        if (token != null) ...{
          'token': token,
          'lang': AppLanguageController.current.name,
        }
      });
    });
    _check(session);
    if (response['enabled'] != (token != null)) {
      throw const FormatException('Device status not confirmed');
    }
  }

  Future<void> _register(String token, _Session session) =>
      _device(session, token: token);

  // A stored opt-in is still revocable while the server is unreachable.
  Future<void> _refreshRegistration(_Session session, {String? token}) async {
    try {
      await _register(token ?? await _token(), session);
      _check(session);
      _state(active: session);
    } catch (_) {
      if (_session == session) _state(active: session, unconfirmed: true);
      rethrow;
    }
  }

  Future<String> _token() async {
    final fcm = FirebaseMessaging.instance;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      for (var i = 0; i < 8 && await fcm.getAPNSToken() == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
    final token = await fcm.getToken();
    if (token == null || token.isEmpty) throw StateError('No push token');
    return token;
  }

  Future<void> restore() {
    final session = _session;
    return _serial(() async {
      if (!supported || session != _session) return;
      // An offline identity lookup is not a logout.
      if (session.account.needsIdentityRefresh) return;
      final prefs = await SharedPreferences.getInstance();
      _check(session);
      final previous =
          prefs.getString(_revokingKey) ?? prefs.getString(_ownerKey);
      if (previous == null) {
        _state();
        return;
      }
      if (previous != session.owner || prefs.containsKey(_revokingKey)) {
        await _revoke(session, prefs, owner: previous);
        return;
      }
      await _init();
      _check(session);
      final fcm = FirebaseMessaging.instance;
      final settings = await fcm.getNotificationSettings();
      _check(session);
      if (!_allowed(settings.authorizationStatus)) {
        await _revoke(session, prefs);
        return;
      }
      _state(active: session, unconfirmed: needsSync);
      final first = await fcm.getInitialMessage();
      _check(session);
      if (first?.data['screen'] == 'activity') {
        _opened.add(activityId(first!.data));
      }
      await _refreshRegistration(session);
    });
  }

  // Capture identity before joining the queue. A permission dialog can
  // outlive the account, even if the same person signs back in.
  Future<bool> enable() {
    final session = _session;
    return _serial(() async {
      _check(session);
      final owner = session.owner;
      if (!supported || owner == null) throw StateError('Sign in first');
      final prefs = await SharedPreferences.getInstance();
      _check(session);
      final previous =
          prefs.getString(_revokingKey) ?? prefs.getString(_ownerKey);
      if (previous != null &&
          (previous != owner || prefs.containsKey(_revokingKey))) {
        await _revoke(session, prefs, owner: previous);
      }
      await _init();
      _check(session);
      final fcm = FirebaseMessaging.instance;
      final status = await fcm.requestPermission();
      _check(session);
      if (!_allowed(status.authorizationStatus)) {
        if (previous == owner) await _revoke(session, prefs);
        return false;
      }
      // An interrupted registration must default to off on the next launch.
      if (!await prefs.setString(_revokingKey, owner)) {
        throw StateError('Could not store registration state');
      }
      try {
        _check(session);
        await fcm.setAutoInitEnabled(true);
        _check(session);
        await _register(await _token(), session);
        _check(session);
        if (!await prefs.setString(_ownerKey, owner) ||
            !await prefs.remove(_revokingKey)) {
          throw StateError('Could not save notification preference');
        }
        _check(session);
        _state(active: session);
        return true;
      } catch (_) {
        // No other push operation can run until this one has cleaned up.
        // Never send the old session's withdrawal under a new account.
        try {
          await _revoke(session, prefs);
        } catch (_) {
          // The durable marker makes recovery retryable.
        }
        rethrow;
      }
    });
  }

  Future<void> _revoke(_Session session, SharedPreferences prefs,
      {String? owner}) async {
    final previous = owner ?? session.owner!;
    final same = previous == session.owner && session == _session;
    _state(stopping: same ? session : null);
    // Keep retrying both endpoints if either fails. On a shared device a
    // different login can erase the old local token, never its account data.
    Object? failure;
    Future<void> attempt(Future<void> Function() work) async {
      try {
        await work();
      } catch (error) {
        failure ??= error;
      }
    }

    await attempt(() async {
      if (!await prefs.setString(_revokingKey, previous)) {
        throw StateError('Cannot persist withdrawal');
      }
    });
    await attempt(() async {
      if (!await prefs.remove(_ownerKey)) {
        throw StateError('Cannot clear opt-in');
      }
    });
    await attempt(() async {
      await _init();
      await FirebaseMessaging.instance.setAutoInitEnabled(false);
    });
    // Do not wait for connectivity before attempting local token deletion.
    await Future.wait([
      attempt(() async {
        await _init();
        await FirebaseMessaging.instance.deleteToken();
      }),
      if (same) attempt(() => _device(session)),
    ]);
    if (failure != null) throw failure!;
    if (!await prefs.remove(_revokingKey)) {
      throw StateError('Cannot finish withdrawal');
    }
    _state();
  }

  Future<void> disable() {
    final session = _session;
    return _serial(() async {
      if (session.owner == null || !supported) return;
      final prefs = await SharedPreferences.getInstance();
      _check(session);
      await _revoke(session, prefs);
    });
  }
}
