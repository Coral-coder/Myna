/// The supported mobile trust/data planes.
///
/// A profile is intentionally selected at build time. The default for the
/// `dev` flavor is a local server; production data requires the explicit
/// `mobile_beta` profile.
enum AppEnvironmentProfile {
  localDev(
    name: 'local_dev',
    defaultApiBaseUrl: 'http://127.0.0.1:8000/',
    authCallbackScheme: 'omi-dev',
    allowsProductionData: false,
  ),
  localProd(
    name: 'local_prod',
    defaultApiBaseUrl: 'http://127.0.0.1:8000/',
    authCallbackScheme: 'omi',
    allowsProductionData: true,
  ),
  mobileBeta(
    name: 'mobile_beta',
    defaultApiBaseUrl: 'https://api.omiapi.com/',
    authCallbackScheme: 'omi-beta',
    allowsProductionData: true,
  ),
  // Myna's release profile: your own Myna Server. No server is built in; the
  // address comes from pairing with the Myna Server (or API_BASE_URL /
  // OMI_API_BASE_URL at build time).
  production(
    name: 'production',
    defaultApiBaseUrl: '',
    authCallbackScheme: 'omi',
    allowsProductionData: true,
  );

  const AppEnvironmentProfile({
    required this.name,
    required this.defaultApiBaseUrl,
    required this.authCallbackScheme,
    required this.allowsProductionData,
  });

  final String name;
  final String defaultApiBaseUrl;
  final String authCallbackScheme;
  final bool allowsProductionData;

  static AppEnvironmentProfile forFlavor({required bool productionFlavor}) {
    const requested = String.fromEnvironment('OMI_APP_PROFILE');
    if (requested.isEmpty) {
      return productionFlavor ? AppEnvironmentProfile.production : AppEnvironmentProfile.localDev;
    }

    return AppEnvironmentProfile.values.firstWhere(
      (profile) => profile.name == requested,
      orElse: () => throw StateError(
        'Unknown OMI_APP_PROFILE "$requested". '
        'Use local_dev, mobile_beta, or production.',
      ),
    );
  }
}

/// True only in a build made with `--dart-define=OMI_APP_PROFILE=local_dev`.
///
/// Keyed on the define rather than [AppEnvironmentProfile.forFlavor], which also resolves to local_dev
/// for a dev-flavour build that was given no profile at all. Local-dev-only startup and session
/// recovery behaviour keys on this, so every other build keeps its behaviour exactly.
const bool kLocalDevProfileBuild = String.fromEnvironment('OMI_APP_PROFILE') == 'local_dev';
