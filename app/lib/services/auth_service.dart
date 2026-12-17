import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:omi/backend/http/api/users.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/flavors.dart';
import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/services/auth/auth_token_result.dart';
import 'package:omi/services/onboarding_sync_runtime.dart';
import 'package:omi/services/pending_work/pending_work_store.dart';
import 'package:omi/services/siri_integration.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/utils/platform/platform_manager.dart';

/// Myna's sign-in is the Myna Server pairing: whoever holds the pairing token
/// is the one account ("myna") on that server. No Firebase, no Google or Apple
/// sign-in. The token is the Bearer on every request to the paired server.
final class MynaPairingTokenGateway implements AuthTokenGateway {
  MynaPairingTokenGateway(this._server) {
    _server.changes.listen((pairing) {
      if (pairing != null) _signedOut = false;
    });
  }

  final MynaServer _server;

  /// Set when the session ends (sign-out or the server refusing the token)
  /// and cleared by pairing again.
  bool _signedOut = false;

  @override
  AuthUserSnapshot? get currentUser {
    if (_signedOut || !_server.isPaired) return null;
    final prefs = SharedPreferencesUtil();
    return AuthUserSnapshot(
      uid: MynaUser.serverUid,
      email: prefs.email.isEmpty ? null : prefs.email,
      displayName: prefs.fullName.trim().isEmpty ? null : prefs.fullName.trim(),
    );
  }

  @override
  Future<RefreshedAuthToken?> forceRefresh() async {
    final token = _server.token;
    if (_signedOut || token == null || token.isEmpty) return null;
    // The pairing token doesn't expire; it changes only when the server is
    // paired again.
    return RefreshedAuthToken(token: token, expirationTime: null);
  }

  @override
  Future<void> signOut() async {
    _signedOut = true;
  }
}

class AuthService {
  static final AuthService _instance = AuthService._internal();
  static AuthService get instance => _instance;

  AuthService._internal()
      : _tokenGateway = MynaPairingTokenGateway(MynaServer.instance),
        _recordTelemetry = _recordProductionTelemetry,
        _telemetryContextProvider = _productionTelemetryContext,
        _prepareSiriSignOut = SiriIntegration.current.prepareForSignOut,
        _siriPreparationTimeout = const Duration(seconds: 2),
        _unpair = MynaServer.instance.unpair;

  @visibleForTesting
  AuthService.forTesting({
    required AuthTokenGateway tokenGateway,
    AuthTelemetryRecorder? recordTelemetry,
    AuthTelemetryContextProvider? telemetryContextProvider,
    Future<void> Function()? prepareSiriSignOut,
    Duration siriPreparationTimeout = const Duration(seconds: 2),
    Future<void> Function()? unpair,
  })  : _tokenGateway = tokenGateway,
        _recordTelemetry = recordTelemetry ?? ((eventName, properties) {}),
        _telemetryContextProvider = telemetryContextProvider ?? (() => const {}),
        _prepareSiriSignOut = prepareSiriSignOut ?? (() async {}),
        _siriPreparationTimeout = siriPreparationTimeout,
        _unpair = unpair ?? (() async {});

  /// Replaces the token gateway on the **singleton** for the local hermetic
  /// journey lane. Debug-only and local_dev-profile-gated.
  static void installLocalHarnessTokenGateway(AuthTokenGateway gateway) {
    assert(kDebugMode, 'local-harness token gateway is a debug-only seam');
    assert(Env.profile == AppEnvironmentProfile.localDev, 'local-harness token gateway requires the local_dev profile');
    _instance._tokenGateway = gateway;
  }

  AuthTokenGateway _tokenGateway;
  final AuthTelemetryRecorder _recordTelemetry;
  final AuthTelemetryContextProvider _telemetryContextProvider;
  final Future<void> Function() _prepareSiriSignOut;
  final Duration _siriPreparationTimeout;
  final Future<void> Function() _unpair;

  Future<void> _prepareSiriBestEffort() async {
    try {
      await _prepareSiriSignOut().timeout(_siriPreparationTimeout);
    } catch (error) {
      Logger.debug('Siri sign-out preparation deferred: ${error.runtimeType}');
    }
  }

  final StreamController<AuthSessionExpiredEvent> _sessionExpiredController =
      StreamController<AuthSessionExpiredEvent>.broadcast(sync: true);
  final StreamController<int> _sessionGenerationController = StreamController<int>.broadcast(sync: true);
  Future<void>? _expireSessionInFlight;
  bool _sessionExpired = false;
  int _sessionGeneration = 0;
  String? _refreshUserUid;

  Stream<AuthSessionExpiredEvent> get sessionExpiredEvents => _sessionExpiredController.stream;

  Stream<int> get sessionGenerationEvents => _sessionGenerationController.stream;

  /// The signed-in Myna user, or null before pairing or after the session ended.
  MynaUser? get currentUser {
    final user = _tokenGateway.currentUser;
    if (_sessionExpired || user == null || user.isAnonymous) return null;
    return MynaUser(uid: user.uid, email: user.email, displayName: user.displayName);
  }

  AuthSessionSnapshot? captureSessionSnapshot({String? expectedUid}) {
    handleAuthUserChanged(_tokenGateway.currentUser?.uid);
    final user = _tokenGateway.currentUser;
    if (_sessionExpired || user == null || user.isAnonymous) return null;
    if (expectedUid != null && user.uid != expectedUid) return null;
    return AuthSessionSnapshot(ownerUid: user.uid, generation: _sessionGeneration);
  }

  /// The signed-in user for [snapshot], or null once that session has moved on.
  AuthUserSnapshot? userForSession(AuthSessionSnapshot snapshot) {
    return isSessionSnapshotCurrent(snapshot) ? _tokenGateway.currentUser : null;
  }

  bool isSessionSnapshotCurrent(AuthSessionSnapshot snapshot) {
    final user = _tokenGateway.currentUser;
    return !_sessionExpired &&
        user != null &&
        !user.isAnonymous &&
        user.uid == snapshot.ownerUid &&
        _sessionGeneration == snapshot.generation;
  }

  static void _recordProductionTelemetry(String eventName, Map<String, dynamic> properties) {
    PlatformManager.instance.analytics.track(eventName, properties: properties);
  }

  static Map<String, dynamic> _productionTelemetryContext() => {
        'platform': PlatformManager.instance.platform,
        'app_version': PlatformManager.instance.appVersion,
        'release_channel': Env.isTestFlight ? 'testflight' : (F.env == Environment.prod ? 'app_store' : 'dev'),
      };

  bool isSignedIn() {
    final user = _tokenGateway.currentUser;
    return !_sessionExpired && user != null && !user.isAnonymous;
  }

  Future<void> _accountMutationTail = Future<void>.value();

  /// Sign-in and sign-out run one at a time.
  Future<T> runAccountMutation<T>(Future<T> Function() mutation) {
    final pending = _accountMutationTail.then((_) => mutation());
    _accountMutationTail = pending.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return pending;
  }

  /// Signing out of Myna forgets the server pairing; pairing again signs in.
  Future<void> signOut() => runAccountMutation(() async {
        await _prepareSiriBestEffort();
        _invalidateRefreshes();
        _clearCachedIdentityAndAuth();
        await _tokenGateway.signOut();
        await _unpair();
      });

  Future<void> signOutForAccountSwitch() => runAccountMutation(() async {
        await _prepareSiriBestEffort();
        handleAuthUserChanged(null);
        await _tokenGateway.signOut();
      });

  /// Saves a new pairing and makes it the session in use.
  Future<void> signInWithPairing(MynaPairing pairing, {required Future<void> Function(MynaPairing) save}) =>
      runAccountMutation(() async {
        await save(pairing);
        _sessionExpired = false;
        markAuthenticatedUser(MynaUser.serverUid);
        SharedPreferencesUtil().uid = MynaUser.serverUid;
        SharedPreferencesUtil().authToken = pairing.token;
        SharedPreferencesUtil().tokenExpirationTime = 0;
      });

  void _invalidateRefreshes() {
    PendingWorkStore.instance.reset();
    _sessionGeneration++;
    _sessionGenerationController.add(_sessionGeneration);
  }

  void handleAuthUserChanged(String? uid) {
    if (_refreshUserUid == uid) return;
    _refreshUserUid = uid;
    _invalidateRefreshes();
  }

  void markAuthenticatedUser(String uid) {
    _refreshUserUid = uid;
    _sessionExpired = false;
    _invalidateRefreshes();
  }

  void _clearCachedAuth() {
    SharedPreferencesUtil().authToken = '';
    SharedPreferencesUtil().tokenExpirationTime = 0;
  }

  void _clearCachedIdentityAndAuth() {
    SharedPreferencesUtil().clearUserDisplayCache();
  }

  /// The pairing token, or null when not paired.
  Future<String?> getIdToken() async {
    final result = await refreshIdToken();
    return result.tokenOrNull;
  }

  /// Reads the pairing token. There is nothing to refresh: the token is valid
  /// until the server is paired again, and a 401 from the server ends the
  /// session (see [expireSession]).
  Future<AuthTokenResult> refreshIdToken() async {
    if (_sessionExpired) return const AuthTokenMissingUser();
    final user = _tokenGateway.currentUser;
    if (_refreshUserUid != user?.uid) {
      _refreshUserUid = user?.uid;
      _invalidateRefreshes();
    }
    if (user == null) {
      _clearCachedAuth();
      return const AuthTokenMissingUser();
    }
    final RefreshedAuthToken? refreshed;
    try {
      refreshed = await _tokenGateway.forceRefresh();
    } catch (e) {
      Logger.debug('refreshIdToken: reading the pairing failed: ${e.runtimeType}');
      return const AuthTokenTransientFailure(failureClass: 'transient');
    }
    final token = refreshed?.token;
    if (token == null || token.isEmpty) {
      _recordRefreshFailure(failureClass: 'missing_token');
      return const AuthTokenMissingToken();
    }
    SharedPreferencesUtil().uid = user.uid;
    SharedPreferencesUtil().authToken = token;
    SharedPreferencesUtil().tokenExpirationTime = refreshed?.expirationTime?.millisecondsSinceEpoch ?? 0;
    return AuthTokenSuccess(token: token, expirationTime: refreshed?.expirationTime);
  }

  void _recordRefreshFailure({required String failureClass, String? code}) {
    _recordTelemetry('auth_token_refresh_failed', {
      'failure_class': failureClass,
      'code': code ?? failureClass,
      ..._telemetryContextProvider(),
    });
  }

  void recordAuthenticatedRequest401({required bool recovered, required String outcome}) {
    _recordTelemetry('authenticated_request_401', {
      'recovered': recovered,
      'outcome': outcome,
      ..._telemetryContextProvider(),
    });
  }

  /// The server refused the token (or it's gone): end the session so the app
  /// asks for the pairing link again. The saved pairing stays until a new one
  /// replaces it, so a server that briefly misbehaves doesn't unpair you.
  Future<void> expireSession(AuthSessionExpiredEvent event) {
    final inFlight = _expireSessionInFlight;
    if (_sessionExpired) return inFlight ?? Future<void>.value();
    _sessionExpired = true;
    _invalidateRefreshes();
    _clearCachedIdentityAndAuth();
    _sessionExpiredController.add(event);
    final expiration = () async {
      await _prepareSiriBestEffort();
      try {
        await runAccountMutation(_tokenGateway.signOut);
      } catch (e) {
        Logger.debug('expireSession: sign-out failed: ${e.runtimeType}');
      } finally {
        _expireSessionInFlight = null;
      }
    }();
    _expireSessionInFlight = expiration;
    return expiration;
  }

  /// Restore onboarding state from the server. Call on start-up when already paired.
  Future<void> restoreOnboardingState() async {
    try {
      OnboardingSyncRuntime.wake();
      final session = captureSessionSnapshot();
      if (session == null) return;
      final pendingSourceAtStart = OnboardingSyncRuntime.hasPendingAcquisitionSource;
      final localSourceAtStart = SharedPreferencesUtil().foundOmiSource;
      final state = await getUserOnboardingState();
      if (state != null && isSessionSnapshotCurrent(session)) {
        if (state['completed'] == true) {
          SharedPreferencesUtil().onboardingCompleted = true;
        }
        final acquisitionSource = state['acquisition_source'] as String? ?? '';
        if (acquisitionSource.isNotEmpty &&
            !pendingSourceAtStart &&
            !OnboardingSyncRuntime.hasPendingAcquisitionSource &&
            SharedPreferencesUtil().foundOmiSource == localSourceAtStart) {
          SharedPreferencesUtil().foundOmiSource = acquisitionSource;
        }
        final serverLanguage = await getUserPrimaryLanguage();
        if (serverLanguage != null && serverLanguage.isNotEmpty && isSessionSnapshotCurrent(session)) {
          SharedPreferencesUtil().userPrimaryLanguage = serverLanguage;
          SharedPreferencesUtil().hasSetPrimaryLanguage = true;
        }
      }
    } catch (e) {
      Logger.debug('restoreOnboardingState failed: $e');
    }
  }

  /// Your name lives on the phone; the Myna Server has a single account.
  Future<void> updateGivenName(String fullName) async {
    final parts = fullName.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    SharedPreferencesUtil().givenName = parts.isEmpty ? '' : parts.first;
    SharedPreferencesUtil().familyName = parts.length > 1 ? parts.sublist(1).join(' ') : '';
  }
}
