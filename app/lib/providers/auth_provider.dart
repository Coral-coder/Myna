import 'dart:async';

import 'package:url_launcher/url_launcher.dart';

import 'package:omi/app_globals.dart';
import 'package:omi/backend/http/api/account_deletion.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_server_link.dart';
import 'package:omi/providers/base_provider.dart';
import 'package:omi/services/account_cutover/account_cutover_runtime.dart';
import 'package:omi/services/auth/auth_token_result.dart';
import 'package:omi/services/auth_service.dart';
import 'package:omi/services/siri_integration.dart';
import 'package:omi/utils/auth/clear_user_state.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/utils/platform/platform_manager.dart';

/// Sign-in state for the app. Myna signs in by pairing with your Myna Server
/// (the link its window shows); there is no Firebase and no Google or Apple
/// account.
class AuthenticationProvider extends BaseProvider {
  MynaUser? user;
  String? authToken;
  bool _loading = false;
  bool _requiresReauthentication = false;
  AuthSessionExpirationReason? _sessionExpirationReason;
  int _sessionExpirationGeneration = 0;
  StreamSubscription<MynaPairing?>? _pairingSubscription;
  StreamSubscription<AuthSessionExpiredEvent>? _sessionExpiredSubscription;

  @override
  bool get loading => _loading;
  bool get requiresReauthentication => _requiresReauthentication;

  /// Why the current session expired, while [requiresReauthentication] is true.
  AuthSessionExpirationReason? get sessionExpirationReason => _sessionExpirationReason;
  int get sessionExpirationGeneration => _sessionExpirationGeneration;

  /// The last pairing problem, in words, for the pairing screen.
  String? pairingError;

  AuthenticationProvider({bool initializeListeners = true}) {
    if (initializeListeners) _initializeAuthListeners();
  }

  /// The Myna Server keeps one account and has no account deletion, so there
  /// is never a pending deletion to wait for.
  Future<ApiResult<AccountDeletionStatus>> checkAccountDeletion({bool refresh = false}) async {
    if (AuthService.instance.currentUser == null) return const ApiFailure(ApiProblem(ApiProblemKind.authTerminal));
    return const ApiSuccess(AccountDeletionStatus());
  }

  void _initializeAuthListeners() {
    user = AuthService.instance.currentUser;
    Future.microtask(() {
      _bindUser(AuthService.instance.currentUser);
      _pairingSubscription = MynaServer.instance.changes.listen((_) => _bindUser(AuthService.instance.currentUser));
      _sessionExpiredSubscription = AuthService.instance.sessionExpiredEvents.listen((event) async {
        _requiresReauthentication = true;
        _sessionExpirationReason = event.reason;
        _sessionExpirationGeneration++;
        user = null;
        authToken = null;
        final rootContext = globalNavigatorKey.currentContext;
        if (rootContext != null && rootContext.mounted) {
          await clearAllUserState(rootContext);
        }
        notifyListeners();
        await SiriIntegration.instance.accountChanged(null);
      });
    });
  }

  void _bindUser(MynaUser? current) {
    PlatformManager.instance.analytics.bindIdentity(current?.uid);
    AuthService.instance.handleAuthUserChanged(current?.uid);
    user = current;
    authToken = current == null ? null : MynaServer.instance.token;
    if (current != null) {
      SharedPreferencesUtil().uid = current.uid;
      _requiresReauthentication = false;
    }
    unawaited(AccountCutoverRuntime.instance.bindAuthenticatedOwner(current?.uid));
    notifyListeners();
    unawaited(SiriIntegration.instance.accountChanged(current));
  }

  bool isSignedIn() => !_requiresReauthentication && AuthService.instance.isSignedIn();

  @override
  void dispose() {
    _pairingSubscription?.cancel();
    _sessionExpiredSubscription?.cancel();
    super.dispose();
  }

  void setLoading(bool value) {
    _loading = value;
    notifyListeners();
  }

  /// True only for a local_dev build.
  bool get isLocalDevProfile => Env.profile == AppEnvironmentProfile.localDev;

  /// Pairs with the Myna Server from the link its window shows, checks that
  /// the server answers, and signs in. Returns false (with [pairingError] set)
  /// when the link isn't a pairing link or no address answered.
  Future<bool> pairWithLink(String link, void Function() onSignIn) async {
    final pairing = MynaPairing.parseLink(link);
    if (pairing == null) {
      pairingError = "That isn't a Myna pairing link.";
      notifyListeners();
      return false;
    }
    return pair(pairing, onSignIn);
  }

  /// Signs in again with the pairing already saved on this phone, after the
  /// server turned the session away.
  Future<bool> reconnect(void Function() onSignIn) async {
    final saved = MynaServer.instance.pairing ?? await MynaServer.instance.load();
    if (saved == null) {
      pairingError = 'This phone has no saved pairing. Pair again with the link from Myna Server.';
      notifyListeners();
      return false;
    }
    return pair(saved, onSignIn);
  }

  Future<bool> pair(MynaPairing pairing, void Function() onSignIn) async {
    if (loading) return false;
    setLoading(true);
    try {
      final answering = await findAnsweringAddress(pairing.addresses, token: pairing.token, probe: MynaServer.instance.probe);
      if (answering == null) {
        pairingError = "Your Myna Server didn't answer. Check that it's on, and that this phone can reach it.";
        return false;
      }
      await AuthService.instance.signInWithPairing(pairing, save: MynaServer.instance.pair);
      useMynaServerAddress(answering);
      pairingError = null;
      _requiresReauthentication = false;
      _sessionExpirationReason = null;
      _bindUser(AuthService.instance.currentUser);
      PlatformManager.instance.analytics.identify(authMethod: 'myna_server', userCreatedAt: null);
      await AuthService.instance.restoreOnboardingState();
      onSignIn();
      return true;
    } catch (e) {
      Logger.debug('Myna Server pairing failed: ${e.runtimeType}');
      pairingError = "Myna couldn't save the pairing. Try again.";
      return false;
    } finally {
      setLoading(false);
    }
  }

  static const termsOfServiceUrl = 'https://www.omi.me/pages/terms-of-service';
  static const privacyPolicyUrl = 'https://www.omi.me/pages/privacy';

  void openTermsOfService() => _launchUrl(termsOfServiceUrl);

  void openPrivacyPolicy() => _launchUrl(privacyPolicyUrl);

  void _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      Logger.debug('Invalid URL');
      return;
    }
    await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
  }
}
