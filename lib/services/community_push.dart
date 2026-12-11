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

class CommunityPush {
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
  Future<void>? _ready;
  Future<void> _tail = Future.value();
  String? get _owner => AccountService.instance.account?['id'] as String?;
  bool _enabled = false;
  bool get enabled => _enabled;
  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _tail.then((_) => work());
    _tail = result.then<void>((_) {}, onError: (_, __) {});
    return result;
  }

  static int? activityId(Map<String, dynamic> data) {
    final id = int.tryParse(data['activity_id']?.toString() ?? '');
    return id != null && id > 0 && id < 9007199254740991 ? id : null;
  }

  Future<void> _initialize() async {
    await Firebase.initializeApp();
    FirebaseMessaging.onMessageOpenedApp.listen((m) {
      if (_enabled && m.data['screen'] == 'activity')
        _opened.add(activityId(m.data));
    });
    FirebaseMessaging.onMessage.listen((m) {
      if (_enabled && m.data['screen'] == 'activity')
        _received.add(activityId(m.data));
    });
    FirebaseMessaging.instance.onTokenRefresh.listen((token) {
      final owner = _owner;
      if (_enabled && owner != null)
        unawaited(_serial(() async {
          if (_enabled && owner == _owner) await _register(token, owner);
        }).catchError((_) {}));
    });
  }

  Future<void> _init() async {
    try {
      await (_ready ??= _initialize());
    } catch (_) {
      _ready = null;
      rethrow;
    }
  }

  void _requireOwner(String owner) {
    if (_owner != owner) throw StateError('Account changed');
  }

  Future<void> _register(String token, String owner) async {
    final device = await PremiumService.instance.authHeaders();
    _requireOwner(owner);
    await withCommunitySession((headers) => ApiClient.instance
            .postJson('/api/fitter/activity/device', headers: {
          ...device,
          ...headers
        }, body: {
          'enabled': true,
          'token': token,
          'lang': AppLanguageController.current.name
        }));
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

  Future<void> restore() => _serial(() async {
        if (!supported) return;
        final owner = _owner, prefs = await SharedPreferences.getInstance();
        _enabled = owner != null && prefs.getString(_ownerKey) == owner;
        if (!_enabled || owner == null) {
          if (prefs.containsKey(_ownerKey)) {
            await _init();
            await FirebaseMessaging.instance.setAutoInitEnabled(false);
            await FirebaseMessaging.instance.deleteToken();
            await prefs.remove(_ownerKey);
          }
          return;
        }
        await _init();
        final status =
            (await FirebaseMessaging.instance.getNotificationSettings())
                .authorizationStatus;
        if (status == AuthorizationStatus.denied) {
          await _disable(owner, prefs);
          return;
        }
        final first = await FirebaseMessaging.instance.getInitialMessage();
        if (_owner == owner && first?.data['screen'] == 'activity')
          _opened.add(activityId(first!.data));
        _requireOwner(owner);
        await _register(await _token(), owner);
      });

  /// Returns false only when the system has declined notification permission.
  Future<bool> enable() => _serial(() async {
        final owner = _owner;
        if (!supported || owner == null) throw StateError('Sign in first');
        await _init();
        final fcm = FirebaseMessaging.instance;
        final status = await fcm.requestPermission();
        if (status.authorizationStatus != AuthorizationStatus.authorized &&
            status.authorizationStatus != AuthorizationStatus.provisional)
          return false;
        _requireOwner(owner);
        await fcm.setAutoInitEnabled(true);
        await _register(await _token(), owner);
        _requireOwner(owner);
        await (await SharedPreferences.getInstance())
            .setString(_ownerKey, owner);
        _enabled = true;
        return true;
      });
  Future<void> _disable(String owner, SharedPreferences prefs) async {
    final device = await PremiumService.instance.authHeaders();
    _requireOwner(owner);
    await withCommunitySession((h) => ApiClient.instance.postJson(
        '/api/fitter/activity/device',
        headers: {...device, ...h},
        body: {'enabled': false}));
    _enabled = false;
    await prefs.remove(_ownerKey);
    await FirebaseMessaging.instance.setAutoInitEnabled(false);
    await FirebaseMessaging.instance.deleteToken();
  }

  Future<void> disable() => _serial(() async {
        final owner = _owner;
        if (owner == null) return;
        await _init();
        await _disable(owner, await SharedPreferences.getInstance());
      });
}
