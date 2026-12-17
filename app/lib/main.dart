// App bootstrap: main() wraps runApp in a staged _start() that falls back to
// BootRecoveryApp / StartupFailureApp instead of leaving a black screen.
//
// Launch must never wedge on the native storyboard -- a failed init step
// renders a retry surface rather than exiting -- and background entry points
// (on-device overflow) initialize only their own slice of
// the app instead of the full UI tree.
import 'package:omi/myna/myna_first_launch.dart';
import 'package:omi/myna/myna_startup_watchdog.dart';
import 'package:omi/myna/myna_server_link.dart';
import 'package:omi/myna/myna_session.dart';
import 'package:omi/myna/server_setup.dart';
import 'package:omi/services/live_preview/live_preview_setup.dart';
import 'package:omi/services/app_update/patch_updates.dart';
import 'package:omi/services/on_device/on_device_background.dart';
import 'package:omi/services/onboarding_sync_runtime.dart';
import 'package:omi/env/physical_qualification.dart';
import 'dart:async';
import 'package:omi/services/telemetry/client_telemetry.dart';
import 'package:omi/services/telemetry/client_telemetry_flags.dart';
import 'package:omi/services/telemetry/client_telemetry_transport.dart';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:omi/services/dev_controls/semantic_controls.dart';
import 'package:marionette_flutter/marionette_flutter.dart';

import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/services/sync_health_watchdog.dart';
import 'package:omi/utils/first_run_launch.dart';
import 'package:omi/utils/reliability_experiments.dart';
import 'package:omi/services/app_review_service.dart';
import 'package:omi/services/account_cutover/account_cutover_runtime.dart';
import 'package:omi/widgets/bluetooth_guidance_listener.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:opus_flutter/opus_flutter.dart' as opus_flutter;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'package:omi/app_globals.dart';
import 'package:omi/backend/http/conversation_api_contract.dart';
import 'package:omi/backend/http/shared.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/coordinators/provider_capture_external_actions.dart';
import 'package:omi/core/app_shell.dart';
import 'package:omi/core/primary_language_sync.dart';
import 'package:omi/env/backend_url_override.dart';
import 'package:omi/env/dev_env.dart';
import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/env/prod_env.dart';
import 'package:omi/flavors.dart';
import 'package:omi/startup_auth.dart';
import 'package:omi/startup_failure_app.dart';
import 'package:omi/startup_routing.dart';
import 'package:omi/startup/boot_crash_handlers.dart';
import 'package:omi/startup/boot_journal.dart';
import 'package:omi/startup/boot_recovery.dart';
import 'package:omi/startup/boot_recovery_app.dart';
import 'package:omi/startup/local_dev_reachability.dart';
import 'package:omi/startup/startup_error_router.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/apps/providers/add_app_provider.dart';
import 'package:omi/pages/conversation_detail/conversation_detail_provider.dart';
import 'package:omi/pages/payments/payment_method_provider.dart';
import 'package:omi/backend/http/action_items_api_contract.dart';
import 'package:omi/providers/action_items_provider.dart';
import 'package:omi/providers/announcement_provider.dart';
import 'package:omi/providers/appearance_provider.dart';
import 'package:omi/providers/app_provider.dart';
import 'package:omi/providers/auth_provider.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/services/capture/capture_composition.dart';
import 'package:omi/services/siri_integration.dart';
import 'package:omi/services/capture/local_segment_store.dart';
import 'package:omi/providers/connectivity_provider.dart';
import 'package:omi/providers/conversation_provider.dart';
import 'package:omi/providers/conversation_task_presence_provider.dart';
import 'package:omi/providers/conversations_v3_provider.dart';
import 'package:omi/providers/episode_provider.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/providers/folder_provider.dart';
import 'package:omi/providers/goals_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/integration_provider.dart';
import 'package:omi/providers/messaging_channels_provider.dart';
import 'package:omi/providers/local_recordings_provider.dart';
import 'package:omi/providers/locale_provider.dart';
import 'package:omi/providers/mcp_provider.dart';
import 'package:omi/providers/memories_provider.dart';
import 'package:omi/providers/message_provider.dart';
import 'package:omi/providers/onboarding_provider.dart';
import 'package:omi/providers/people_provider.dart';
import 'package:omi/providers/speaker_tag_prompts_provider.dart';
import 'package:omi/providers/review_provider.dart';
import 'package:omi/providers/sync_provider.dart';
import 'package:omi/providers/task_integration_provider.dart';
import 'package:omi/providers/usage_provider.dart';
import 'package:omi/providers/user_provider.dart';
import 'package:omi/providers/voice_recorder_provider.dart';
import 'package:omi/providers/phone_call_provider.dart';
import 'package:omi/services/auth_service.dart';
import 'package:omi/ui/omi_theme.dart';
import 'package:omi/ui/omi_tokens.dart';
import 'package:omi/services/notifications.dart';
import 'package:omi/services/devices/connectors/limitless_connection.dart';
import 'package:omi/services/services.dart';
import 'package:omi/services/wals.dart';
import 'package:omi/utils/analytics/app_session_telemetry.dart';
import 'package:omi/utils/analytics/phone_battery_sample_telemetry.dart';
import 'package:omi/utils/analytics/mobile_performance_telemetry.dart';
import 'package:omi/utils/analytics/analytics_manager.dart';
import 'package:omi/utils/debug_log_manager.dart';
import 'package:omi/utils/debugging/crash_reporter.dart';
import 'package:omi/utils/environment_detector.dart';
import 'package:omi/utils/analytics/rage_click_context_tracker.dart';
import 'package:omi/utils/analytics/session_replay.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/utils/platform/platform_service.dart';
import 'package:omi/utils/platform/platform_manager.dart';
import 'package:omi/utils/notification_channel_strings.dart';
import 'package:omi/services/billing/superwall_session.dart';
import 'package:omi/services/experiments/experimental_design.dart';

/// WorkManager's retained entry point: reads the Myna Server pairing so its
/// uploads reach the same server as the app.
@pragma('vm:entry-point')
Future<void> onDeviceOverflowBackground() => runOnDeviceBackground(initialize: () async {
      F.configureForStartup();
      await restoreMynaServer(wait: const Duration(seconds: 3));
      initOpus(await opus_flutter.load());
    });

/// Set once [ServiceManager.init] has run: it refuses a second call, and Try Again on the startup
/// failure screen re-runs [_init].
bool _serviceManagerInitialized = false;

final StartupErrorRouter _startupErrorRouter = StartupErrorRouter(
  report: (error, stack, {required fatal, required origin}) {
    unawaited(_reportBootCrash('platform_error', error, stack, fatal: fatal, errorOrigin: origin));
  },
);

Future<void> _reportBootCrash(
  String kind,
  Object error,
  StackTrace? stack, {
  FlutterErrorDetails? details,
  bool fatal = true,
  String errorOrigin = 'boot',
}) async {
  if (PhysicalQualification.enabled) return;
  unawaited(AppReviewService().recordBadExperience(AppReviewBadExperience.fatalError));
  try {
    await BootJournal.instance.record(kind, 'observed', error: error);
    final breadcrumbs = await BootJournal.instance.breadcrumbs();
    // Myna sends no crash reports anywhere: they stay in the on-phone debug log.
    debugPrint('Boot diagnostics ($errorOrigin): $breadcrumbs');
    if (details != null) {
      await CrashReporter.instance.reportCrash(details.exception, details.stack ?? StackTrace.current);
    } else {
      final trace = stack ?? StackTrace.current;
      fatal ? await CrashReporter.instance.reportCrash(error, trace) : await CrashReporter.instance.reportNonFatal(error, trace);
    }
  } catch (_) {
    // Reporting must not recursively fail startup or the global error handler.
  }
}

Future _init() async {
  // Env. A rejected configuration cannot be fixed by retrying; the failure screen says so.
  try {
    if (F.env == Environment.prod) {
      Env.init(ProdEnv());
    } else {
      Env.init(DevEnv());
    }
    Env.validateProfilePairing();
    validateApplicationStartupRouting();
  } catch (error) {
    throw StartupConfigurationError(error);
  }
  // Myna signs in by pairing with your Myna Server. Read the pairing (the old
  // Myna app's, on an iPhone that had it) and find the address that answers
  // before anything talks to the server.
  // Bounded: Tailscale and the address check carry on in the background, and
  // nothing here may keep Myna on its launch screen.
  final paired = await PhysicalQualification.startupStage(
    'myna_server',
    () => restoreMynaServer(wait: const Duration(seconds: 2)).timeout(const Duration(seconds: 8)),
  );
  if (!paired) throw const MynaServerPairingRequired();
  await PhysicalQualification.startupStage('isolation', PhysicalQualification.install);

  FlutterForegroundTask.initCommunicationPort();

  LimitlessDeviceConnection.realtimeSuppressionPolicy = () => SharedPreferencesUtil().batchModeEnabled;

  if (!PhysicalQualification.enabled) {
    await BootCrashHandlers.install(
      initialize: CrashReporter.init,
      flutterError: (details) {
        if (PhysicalQualification.enabled) {
          unawaited(
            PhysicalQualification.runtimeEvent('flutter_error', error: details.exception, stack: details.stack),
          );
          return;
        }
        unawaited(_reportBootCrash('flutter_error', details.exception, details.stack, details: details));
        try {
          AnalyticsManager().recordProductError(ProductErrorKind.flutterFramework);
          Logger.instance.talker.handle(details.exception, details.stack);
          DebugLogManager.logError(details.exception, details.stack, 'FlutterError');
        } catch (_) {}
      },
      platformError: (error, stack) {
        if (PhysicalQualification.enabled) {
          unawaited(PhysicalQualification.runtimeEvent('platform_error', error: error, stack: stack));
        } else {
          _startupErrorRouter.handlePlatformError(error, stack);
          try {
            AnalyticsManager().recordProductError(ProductErrorKind.uncaughtDart);
          } catch (_) {}
        }
        return true;
      },
    );
  }

  await PhysicalQualification.startupStage('platform_services', PlatformManager.initializeServices);
  // Let the patch number reach the first session event without delaying startup.
  if (_patchesEnabled) unawaited(_preparedUpdates);
  await PhysicalQualification.startupStage('notification_locale', NotificationChannelStrings.loadAppLocale);
  // Notifications aren't needed to open the app: don't let a slow answer hold launch.
  await PhysicalQualification.startupStage(
    'notification_service',
    () => NotificationService.instance.initialize().timeout(const Duration(seconds: 5), onTimeout: () {}),
  );

  await PhysicalQualification.startupStage('shared_preferences', SharedPreferencesUtil.init);
  // Before any capture reads it: the retired Transcribe Later opt-in is off from now on.
  SharedPreferencesUtil().retireTranscribeLater();
  // The saved Developer Settings choice now; the account's flag once analytics knows who this is.
  ExperimentalDesign.start();
  FirstRunLaunch.captureAtLaunch(onboardingCompleted: SharedPreferencesUtil().onboardingCompleted);
  // local_dev only, and only for a stack on another machine: wait for it before the first backend or
  // Auth-emulator request. On a fresh iPhone install iOS blocks those connections until Local Network
  // access is allowed, and a failed first account check or token refresh used to leave the app on an
  // error. Loopback (simulator, emulator, CI's acceptance APK) and every other build skip this.
  final localDevStack = localDevEndpointsToAwait(
    localDevBuild: kLocalDevProfileBuild,
    physicalQualification: PhysicalQualification.enabled,
    apiBaseUrl: Env.apiBaseUrl,
  );
  if (localDevStack.isNotEmpty) {
    await PhysicalQualification.startupStage(
      'local_dev_reachability',
      () => waitForLocalDevStack(endpoints: localDevStack, show: runApp),
    );
  }
  // ConnectivityService snapshots its health-check URLs when ServiceManager
  // initializes, so initialize it only after restoring (or clearing) the
  // persisted override. This also makes release builds pin their flavor URL
  // before the first connectivity probe.
  if (!_serviceManagerInitialized) {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await const MethodChannel('com.omi/on_device').invokeMethod<void>('awaitBackgroundIdle');
    }
    await PhysicalQualification.startupStage('service_manager_init', () => ServiceManager.init());
    _serviceManagerInitialized = true;
  }
  await PhysicalQualification.startupStage(
    'autoremove_default',
    () async {
      await SharedPreferencesUtil().migrateAutoRemoveSyncedCopiesDefault();
      await SharedPreferencesUtil().migrateLocalAudioRetentionDefault();
    },
  );
  OnboardingSyncRuntime.initialize();
  SiriIntegration.instance.installEvents();
  // The sync health watchdog's periodic loop: app bootstrap owns the timer
  // (DeviceProvider only wires its evaluation callback, so tests that
  // construct the provider directly never see a pending timer).
  SyncHealthWatchdog.instance.startWatchdog();

  // TestFlight remains a distribution/telemetry signal; production-family
  // builds always use the established production backend.
  if (F.env == Environment.prod) {
    Env.isTestFlight = await EnvironmentDetector.isTestFlight();
  }

  if (PhysicalQualification.enabled) {
    SharedPreferencesUtil().onboardingCompleted = true;
  }

  bool isAuth = await PhysicalQualification.startupStage(
    'resolve_auth',
    () => resolveStartupAuth(() => AuthService.instance.getIdToken()),
  );
  if (isAuth) {
    // Paired with your Myna Server: skip Omi's first-run steps and open Home.
    presetMynaFirstLaunch();
    OnboardingSyncRuntime.wake();
    PlatformManager.instance.analytics.identify(authMethod: 'myna_server', userCreatedAt: null);
    // Restore onboarding state from server if not already set locally
    // This handles the case where cached credentials are used on startup
    if (!SharedPreferencesUtil().onboardingCompleted) {
      await PhysicalQualification.startupStage('restore_onboarding', AuthService.instance.restoreOnboardingState);
    }
    // Fail-closed cutover gate before product traffic / offline uploads.
    final bootstrapUser = MynaSession.currentUser;
    if (bootstrapUser != null) {
      await PhysicalQualification.startupStage(
        'bind_owner',
        () => AccountCutoverRuntime.instance.bindAuthenticatedOwner(bootstrapUser.uid),
      );
    }
  }
  initOpus(await PhysicalQualification.startupStage<dynamic>('opus_load', opus_flutter.load));

  // Register native BLE bridge
  if (PhysicalQualification.enabled) {
    BleFlutterApi.setUp(BleBridge.instance);
    BleBridge.instance.stateRestoredCallback = (List<String> peripheralUuids) {
      Logger.debug('main: restored ${peripheralUuids.length} BLE peripherals');
    };
  } else {
    await PhysicalQualification.startupStage('ble_setup', () async {
      BleFlutterApi.setUp(BleBridge.instance);
      BleBridge.instance.stateRestoredCallback = (List<String> peripheralUuids) {
        Logger.debug('main: restored ${peripheralUuids.length} BLE peripherals');
      };
    });
  }
  if (PhysicalQualification.enabled) {
    await PhysicalQualification.startupStage('crash_reporter', CrashReporter.init);
  }
  if (isAuth) {
    PlatformManager.instance.crashReporter.identifyUser(
      MynaSession.currentUser?.email ?? '',
      SharedPreferencesUtil().fullName,
      SharedPreferencesUtil().uid,
    );
  }
  if (!PhysicalQualification.enabled) {
    AnalyticsManager().bindIdentity(MynaSession.currentUid);
  } else {
    FlutterError.onError = (details) {
      unawaited(PhysicalQualification.runtimeEvent('flutter_error', error: details.exception, stack: details.stack));
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(PhysicalQualification.runtimeEvent('platform_error', error: error, stack: stack));
      return true;
    };
  }
  await PhysicalQualification.startupStage('service_manager_start', ServiceManager.instance().start);
  return;
}

/// Runs start-up and shows the app, or the failure screen (whose Try Again calls this again).
Future<void> _start({bool forceFull = false}) async {
  BootRecovery? recovery;
  MynaStartupWatchdog.arm(stage: () => BootJournal.instance.currentStage);
  try {
    if (!PhysicalQualification.enabled) _startupErrorRouter.beginStartup();
    try {
      F.configureForStartup();
    } on StateError catch (error) {
      throw StartupConfigurationError(error);
    }
    // The seeded journey VM service extensions are only installed for eligible
    // local-dev builds, after the build flavor has been validated.
    if (kDebugMode) SemanticControls.instance.installIfEligible();
    if (!PhysicalQualification.enabled) {
      recovery = BootRecovery(await SharedPreferences.getInstance());
      await recovery.countInterruptedBoot(BootJournal.instance);
      await BootJournal.instance.record('boot', 'begin');
      await recovery.recordSchemaUpgradeIfNeeded(BootJournal.instance);
      BootRecovery.safeModeActive = !forceFull && recovery.shouldRecover;
      if (BootRecovery.safeModeActive) {
        await BootJournal.instance.record('safe_boot', 'begin');
        await BootJournal.instance.record('full_startup', 'paused');
        try {
          AnalyticsManager().track('Mobile Recovery Mode Entered', properties: {'stage': recovery.failingStage});
        } catch (_) {}
        await BootJournal.instance.record('safe_boot', 'completed');
        await BootJournal.instance.record('boot', 'completed');
        MynaStartupWatchdog.disarm();
        runApp(BootRecoveryApp(onRetry: () => _start(forceFull: true)));
        return;
      }
    }
    await _init();
    if (!PhysicalQualification.enabled) {
      await recovery!.fullBootSucceeded();
      await BootJournal.instance.record('boot', 'completed');
    }
  } catch (error, stack) {
    if (error is MynaServerPairingRequired) {
      // Not a failure: the first launch pairs with your Myna Server, then starts again.
      if (!PhysicalQualification.enabled) await BootJournal.instance.record('boot', 'completed');
      MynaStartupWatchdog.disarm();
      runApp(MynaPairingApp(onPaired: () => _start(forceFull: true)));
      return;
    }
    if (!PhysicalQualification.enabled) await BootJournal.instance.record('boot', 'interrupted');
    if (PhysicalQualification.enabled) {
      unawaited(PhysicalQualification.runtimeEvent('startup_error', error: error, stack: stack));
    }
    // Startup failed before the first frame. Without this the launch
    // storyboard stays on screen forever: runApp() is never reached, and the
    // zone handler below only calls debugPrint, which goes nowhere in
    // profile/release builds. A misconfigured OMI_API_BASE_URL cost about a
    // day of investigation for exactly this reason — the app looked hung
    // when it had in fact thrown a precise, actionable StateError.
    if (!PhysicalQualification.enabled) unawaited(_reportBootCrash('startup_error', error, stack));
    if (!PhysicalQualification.enabled) {
      try {
        AnalyticsManager().recordProductError(ProductErrorKind.startup);
      } catch (_) {}
    }
    if (!PhysicalQualification.enabled && BootRecovery.countsFailure(error)) {
      try {
        recovery ??= BootRecovery(await SharedPreferences.getInstance());
        final stage = BootJournal.instance.failureStage;
        final failures = await recovery.failed(stage);
        if (failures >= 3 && !BootRecovery.safeModeActive) {
          BootRecovery.safeModeActive = true;
          await BootJournal.instance.record('safe_boot', 'begin');
          await BootJournal.instance.record('full_startup', 'paused');
          try {
            AnalyticsManager().track('Mobile Recovery Mode Entered', properties: {'stage': stage});
          } catch (_) {}
          await BootJournal.instance.record('safe_boot', 'completed');
          await BootJournal.instance.record('boot', 'completed');
          MynaStartupWatchdog.disarm();
          runApp(BootRecoveryApp(onRetry: () => _start(forceFull: true)));
          return;
        }
        if (BootRecovery.safeModeActive) {
          await BootJournal.instance.record('safe_boot', 'failed', error: error);
          MynaStartupWatchdog.disarm();
          runApp(BootRecoveryApp(onRetry: () => _start(forceFull: true)));
          return;
        }
      } catch (recoveryError) {
        await BootJournal.instance.record('safe_boot', 'failed', error: recoveryError);
      }
    }
    MynaStartupWatchdog.disarm();
    runApp(StartupFailureApp(error: error, stack: stack, onRetry: () => _start(forceFull: true)));
    return;
  }
  if (PhysicalQualification.enabled) {
    unawaited(PhysicalQualification.runtimeEvent('run_app_scheduled'));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(PhysicalQualification.runtimeEvent('first_frame_callback'));
    });
  }
  if (!PhysicalQualification.enabled) _startupErrorRouter.completeStartup();
  MynaStartupWatchdog.disarm();
  runApp(const MyApp());
  unawaited(SiriIntegration.instance.deliverPendingRoute());
  if (PhysicalQualification.enabled) unawaited(PhysicalQualification.runtimeEvent('run_app_returned'));
}

void main() {
  runZonedGuarded(
    () async {
      // Ensure
      if (kDebugMode) {
        MarionetteBinding.ensureInitialized();
      } else {
        WidgetsFlutterBinding.ensureInitialized();
      }
      // Before any capture/WAL service exists. Never throws; with no selection
      // file and no build-time selection every experiment is off.
      await ReliabilityExperiments.load();
      await _start();
    },
    (error, stack) {
      if (PhysicalQualification.enabled) {
        unawaited(PhysicalQualification.runtimeEvent('zone_error', error: error, stack: stack));
      } else {
        _startupErrorRouter.handleZoneError(error, stack);
        try {
          debugPrint('Uncaught error: $error\n$stack');
          AnalyticsManager().recordProductError(ProductErrorKind.uncaughtDart);
        } catch (_) {}
      }
    },
  );
}

const _patchesEnabled = kReleaseMode && bool.fromEnvironment('OMI_SHOREBIRD') && !PhysicalQualification.enabled;

final _preparedUpdates = PatchUpdates.prepare(
  onRunningPatch: (number) {
    AnalyticsManager().setRunningPatch(number);
    CrashReporter.instance.setUserAttribute('shorebird_patch', '$number');
    Logger.debug('Running Shorebird patch $number');
  },
  onError: (error) => Logger.warning('Patch check failed: ${error.runtimeType}'),
);

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();

  static _MyAppState of(BuildContext context) => context.findAncestorStateOfType<_MyAppState>()!;

  // The navigator key is necessary to navigate using static methods
  // Delegates to the extracted globalNavigatorKey so files don't need to import main.dart
  static GlobalKey<NavigatorState> get navigatorKey => globalNavigatorKey;
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  Timer? _deviceSignalHeartbeat;
  PatchUpdates? _patchUpdates;
  final AppSessionTelemetry _appSessionTelemetry = AppSessionTelemetry();
  late final PhoneBatterySampleTelemetry _phoneBatteryTelemetry = PhoneBatterySampleTelemetry(
    captureContext: () {
      final context = globalNavigatorKey.currentContext;
      if (context == null) return (source: 'unknown', mode: 'unknown');
      final capture = context.read<CaptureProvider>();
      if (capture.isPendantBatchRecording) return (source: 'pendant', mode: 'batch');
      final source = capture.liveCaptureSource;
      if (source == null) return (source: 'none', mode: 'none');
      if (source == 'apple_watch') return (source: 'watch', mode: 'live');
      if (source == 'omi' || source == 'friend') return (source: 'pendant', mode: 'live');
      return (source: 'other', mode: 'live');
    },
  );
  late final MobilePerformanceTelemetry _performanceTelemetry = MobilePerformanceTelemetry(
    emit: (name, properties) {
      DebugLogManager.logEvent('mobile_render_diagnostic', {
        for (final entry in properties.entries) entry.key: entry.value,
      });
    },
    identityEpoch: () => AnalyticsManager.identityEpoch,
    diagnosticsEnabled: () => SharedPreferencesUtil().devLogsToFileEnabled,
  );
  final ScreenContextObserver _screenContext = ScreenContextObserver();

  @override
  void initState() {
    unawaited(LivePreviewSetup.instance.resumePendingAsset());
    NotificationUtil.initializeNotificationsEventListeners();
    NotificationUtil.initializeIsolateReceivePort();
    WidgetsBinding.instance.addObserver(this);
    if (!PhysicalQualification.enabled) {
      _appSessionTelemetry.recordColdStart();
      if (_patchesEnabled) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final updates = await _preparedUpdates;
          if (!mounted) return;
          _patchUpdates = updates;
          if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) updates?.resume();
        });
      }
      _performanceTelemetry.attach();
      unawaited(_phoneBatteryTelemetry.start());
      PlatformManager.instance.analytics.recordTelemetryHealth();
      if (ClientTelemetryFlags.migrationEnabled) {
        installClientTelemetryTransport();
        _startDeviceSignalHeartbeat();
      }
    }
    if (SharedPreferencesUtil().devLogsToFileEnabled) {
      DebugLogManager.setEnabled(true);
    }

    super.initState();
  }

  @override
  void dispose() {
    _patchUpdates?.pause();
    _stopDeviceSignalHeartbeat();
    WidgetsBinding.instance.removeObserver(this);
    if (!PhysicalQualification.enabled) _performanceTelemetry.dispose();
    _phoneBatteryTelemetry.dispose();
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    setState(() {});
  }

  void _deinit() {
    unawaited(OnboardingSyncRuntime.dispose());
    Logger.debug("App > _deinit");
    unawaited(ServiceManager.instance().deinit().catchError((Object error) {
      Logger.error('App service shutdown failed: ${error.runtimeType}');
    }));
    ApiClient.dispose();
  }

  Future<void> _refreshAccountCutoverThenWakeUploads() async {
    if (!AuthService.instance.isSignedIn()) {
      await AccountCutoverRuntime.instance.bindAuthenticatedOwner(null);
      return;
    }
    // Home and away use different addresses: ask them again on every return.
    await refreshMynaServerAddress();
    // Apply fresh cutover control before waking WAL recovery so a stale
    // legacy/allow projection cannot admit one offline upload.
    await AccountCutoverRuntime.instance.bindAuthenticatedOwner(MynaSession.currentUid);
    SyncReconciler.instance.onForeground();
    unawaited(SyncUploadGate.instance.reconcileFairUseStatus());
  }

  void _startDeviceSignalHeartbeat() {
    if (!ClientTelemetryFlags.migrationEnabled) return;
    void report() {
      if (AnalyticsManager.deviceSignalTrackingEnabled) ClientTelemetry.instance.observeDeviceHeartbeat();
    }

    report();
    _deviceSignalHeartbeat ??= Timer.periodic(const Duration(minutes: 5), (_) => report());
  }

  void _stopDeviceSignalHeartbeat() {
    _deviceSignalHeartbeat?.cancel();
    _deviceSignalHeartbeat = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    if (state == AppLifecycleState.resumed) {
      _patchUpdates?.resume();
      if (!PhysicalQualification.enabled) _startDeviceSignalHeartbeat();
      OnboardingSyncRuntime.setActive(true);
      unawaited(LivePreviewSetup.instance.resumePendingAsset());
      if (!PhysicalQualification.enabled) {
        _appSessionTelemetry.recordResumed();
        _performanceTelemetry.onLifecycleState(state);
        PlatformManager.instance.analytics.recordTelemetryHealth();
      }
      unawaited(_refreshAccountCutoverThenWakeUploads());
    } else if (state == AppLifecycleState.inactive || state == AppLifecycleState.hidden) {
      _patchUpdates?.pause();
      // Dart timers are throttled before `paused` arrives, so the lag
      // watchdog must already be stopped here or the background gap reads as
      // UI stalls on the last visible surface.
      if (!PhysicalQualification.enabled) {
        _performanceTelemetry.onLifecycleState(state);
      }
    } else if (state == AppLifecycleState.paused) {
      _patchUpdates?.pause();
      _stopDeviceSignalHeartbeat();
      OnboardingSyncRuntime.setActive(false);
      ClientTelemetry.instance.onBackground();
      if (!PhysicalQualification.enabled) {
        _appSessionTelemetry.recordBackgrounded();
        _performanceTelemetry.onLifecycleState(state);
      }
      SyncReconciler.instance.onBackground();
      _onAppPaused();
    } else if (state == AppLifecycleState.detached) {
      _patchUpdates?.pause();
      _stopDeviceSignalHeartbeat();
      ClientTelemetry.instance.onBackground();
      _deinit();
    }
  }

  void _onAppPaused() {
    imageCache.clear();
    imageCache.clearLiveImages();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ListenableProvider(create: (context) => ConnectivityProvider()),
        ChangeNotifierProvider(create: (context) => AuthenticationProvider()),
        ChangeNotifierProvider(create: (context) => createProductionConversationProvider()),
        // Recordings and conversations (v3): the conversation in progress and the finish row.
        ChangeNotifierProvider(create: (context) => ConversationsV3Provider()),
        ListenableProvider(create: (context) => AppProvider()),
        ChangeNotifierProvider(create: (context) => PeopleProvider()),
        ChangeNotifierProvider(create: (context) => SpeakerTagPromptsProvider()),
        ChangeNotifierProvider(create: (context) => ReviewProvider()),
        // Live episodes overlay; reads the server capability on first use (Home's live row). Silent
        // for a v3 account, which has no episodes.
        ChangeNotifierProvider(
          create: (context) {
            final v3 = context.read<ConversationsV3Provider>();
            return EpisodeProvider()..suppressed = (() => v3.suppressesLegacy);
          },
        ),
        ChangeNotifierProvider(
          create: (context) {
            final usage = UsageProvider();
            // Superwall follows the account and its plan; only for accounts its flag enrolls.
            SuperwallSession.start(usage);
            return usage;
          },
        ),
        ChangeNotifierProxyProvider<AppProvider, MessageProvider>(
          create: (context) => MessageProvider(),
          update: (BuildContext context, value, MessageProvider? previous) =>
              (previous?..updateAppProvider(value)) ?? MessageProvider(),
        ),
        ChangeNotifierProxyProvider5<ConversationProvider, MessageProvider, PeopleProvider, UsageProvider,
            EpisodeProvider, CaptureProvider>(
          create: (context) => composeProductionCaptureProvider(localSegmentStore: LocalSegmentStore.appSupport()),
          update: (BuildContext context, conversation, message, people, usage, episodes, CaptureProvider? previous) {
            final externalActions = ProviderCaptureExternalActions(
              conversationProvider: conversation,
              messageProvider: message,
              peopleProvider: people,
              usageProvider: usage,
              episodeProvider: episodes,
              conversationsV3: context.read<ConversationsV3Provider>(),
            );
            return (previous?..updateExternalActions(externalActions)) ??
                composeProductionCaptureProvider(
                  externalActions: externalActions,
                  localSegmentStore: LocalSegmentStore.appSupport(),
                );
          },
        ),
        ChangeNotifierProxyProvider<ConversationProvider, LocalRecordingsProvider>(
          create: (context) => LocalRecordingsProvider(),
          update: (BuildContext context, conversation, LocalRecordingsProvider? previous) =>
              (previous?..setConversationProvider(conversation)) ?? LocalRecordingsProvider(),
        ),
        ChangeNotifierProxyProvider2<CaptureProvider, LocalRecordingsProvider, DeviceProvider>(
          create: (context) => DeviceProvider()..nativeLink.bindAppLifecycle(),
          update: (BuildContext context, captureProvider, localRecordings, DeviceProvider? previous) =>
              (previous?..setProviders(captureProvider, localRecordings)) ??
              (DeviceProvider()..nativeLink.bindAppLifecycle()),
        ),
        ChangeNotifierProxyProvider<DeviceProvider, OnboardingProvider>(
          create: (context) => OnboardingProvider(),
          update: (BuildContext context, value, OnboardingProvider? previous) =>
              (previous?..setDeviceProvider(value)) ?? OnboardingProvider(),
        ),
        ListenableProvider(create: (context) => HomeProvider()),
        ChangeNotifierProxyProvider2<AppProvider, ConversationProvider, ConversationDetailProvider>(
          create: (context) => ConversationDetailProvider(),
          update: (BuildContext context, app, conversation, ConversationDetailProvider? previous) =>
              (previous?..setProviders(app, conversation)) ?? ConversationDetailProvider(),
        ),
        ChangeNotifierProxyProvider<AppProvider, AddAppProvider>(
          create: (context) => AddAppProvider(),
          update: (BuildContext context, value, AddAppProvider? previous) =>
              (previous?..setAppProvider(value)) ?? AddAppProvider(),
        ),
        ChangeNotifierProxyProvider<ConnectivityProvider, MemoriesProvider>(
          create: (context) => MemoriesProvider(),
          update: (context, connectivity, previous) =>
              (previous?..setConnectivityProvider(connectivity)) ?? MemoriesProvider(),
        ),
        ChangeNotifierProvider(create: (context) => UserProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => createProductionActionItemsProvider()),
        ChangeNotifierProxyProvider2<ConversationProvider, ActionItemsProvider, ConversationTaskPresenceProvider>(
          create: (_) => ConversationTaskPresenceProvider(),
          update: (_, conversations, tasks, previous) => previous!..bind(conversations, tasks),
        ),
        ChangeNotifierProvider(lazy: true, create: (context) => GoalsProvider()..init()),
        ChangeNotifierProvider(create: (context) => SyncProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => TaskIntegrationProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => IntegrationProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => MessagingChannelsProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => FolderProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => McpProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => PaymentMethodProvider()),
        ChangeNotifierProvider(create: (context) => VoiceRecorderProvider()..checkPendingRecording()),
        ChangeNotifierProvider(create: (context) => LocaleProvider()),
        ChangeNotifierProvider(create: (context) => AppearanceProvider()),
        ChangeNotifierProvider(create: (context) => AnnouncementProvider()),
        ChangeNotifierProvider(lazy: true, create: (context) => PhoneCallProvider()),
      ],
      builder: (context, child) {
        final mode = context.watch<AppearanceProvider>().mode;
        final platformBrightness = WidgetsBinding.instance.platformDispatcher.platformBrightness;
        final brightness = resolveAppearanceBrightness(mode, platformBrightness);
        OmiColors.active = OmiColors.forBrightness(brightness);
        return WithForegroundTask(
          child: MaterialApp(
            debugShowCheckedModeBanner: F.env == Environment.dev,
            title: F.title,
            navigatorKey: MyApp.navigatorKey,
            navigatorObservers: [if (!PhysicalQualification.enabled) _performanceTelemetry, _screenContext],
            locale: context.watch<LocaleProvider>().locale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildOmiTheme(brightness: Brightness.light),
            darkTheme: buildOmiTheme(brightness: Brightness.dark),
            themeMode: mode,
            builder: (context, child) {
              syncIntlDefaultLocale(Localizations.localeOf(context));
              ErrorWidget.builder = (errorDetails) {
                return CustomErrorWidget(errorMessage: errorDetails.exceptionAsString());
              };
              final content = AnnotatedRegion<SystemUiOverlayStyle>(
                value: brightness == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
                child: KeyedSubtree(key: ValueKey(brightness), child: child!),
              );
              final guidedContent = BluetoothGuidanceListener(child: content);
              return PrimaryLanguageSync(
                child: ExperimentalDesignScope(
                  child: SessionReplayScope(
                    child: PlatformService.isIOS && Env.posthogApiKey != null
                        ? RageClickContextTracker(child: guidedContent)
                        : guidedContent,
                  ),
                ),
              );
            },
            home: TalkerWrapper(
              talker: Logger.instance.talker,
              options: const TalkerWrapperOptions(enableErrorAlerts: false, enableExceptionAlerts: false),
              child: const AppShell(),
            ),
          ),
        );
      },
    );
  }
}

class CustomErrorWidget extends StatelessWidget {
  final String errorMessage;

  const CustomErrorWidget({super.key, required this.errorMessage});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, color: Colors.red, size: 50.0),
            const SizedBox(height: 10.0),
            Text(
              context.l10n.somethingWentWrong,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18.0, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10.0),
            Container(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.all(16),
              height: 200,
              decoration: BoxDecoration(
                color: const Color.fromARGB(255, 63, 63, 63),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(errorMessage, textAlign: TextAlign.start, style: const TextStyle(fontSize: 16.0)),
            ),
            const SizedBox(height: 10.0),
            SizedBox(
              width: 210,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: errorMessage));
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.errorCopied)));
                },
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(context.l10n.copyErrorMessage),
                    const SizedBox(width: 10),
                    const Icon(Icons.copy_rounded),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
