import 'package:flutter/material.dart';

import 'package:omi/app_globals.dart';
import 'package:omi/pages/settings/device/bee_audio_key_page.dart';
import 'package:omi/services/devices/connectors/bee_connection.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Myna: when a Bee bracelet connects but its audio can't be read (no key, a
/// key for another bracelet, a refused key and so on), say so right away and
/// offer the key page. The connection itself still shows as connected, and with
/// no key no audio is subscribed, so without this nothing tells you why there's
/// no transcript.
class BeeKeyPrompt {
  BeeKeyPrompt._();

  /// Statuses where the bracelet's audio is not reaching the app.
  static const Set<BeeEncryptionStatus> blocking = {
    BeeEncryptionStatus.noSecureIds,
    BeeEncryptionStatus.sealedNoKey,
    BeeEncryptionStatus.needsFullToken,
    BeeEncryptionStatus.wrongDevice,
    BeeEncryptionStatus.installNoReply,
    BeeEncryptionStatus.installRejected,
    BeeEncryptionStatus.noSessionNonce,
    BeeEncryptionStatus.keyDoesNotDecrypt,
    BeeEncryptionStatus.setupFailed,
    BeeEncryptionStatus.opusNotSupported,
  };

  /// Statuses where the phone has no key that works for this bracelet. These
  /// get the "key missing" title and the how-to.
  static const Set<BeeEncryptionStatus> keyMissing = {
    BeeEncryptionStatus.sealedNoKey,
    BeeEncryptionStatus.needsFullToken,
    BeeEncryptionStatus.wrongDevice,
    BeeEncryptionStatus.keyDoesNotDecrypt,
  };

  static bool _started = false;
  static Map<String, BeeEncryptionStatus> _last = const {};
  static bool _showing = false;

  static void start() {
    if (_started) return;
    _started = true;
    BeeDeviceConnection.encryptionStatus.addListener(_onChange);
  }

  /// Device ids whose status just became a blocking one. Pure, for tests.
  static List<MapEntry<String, BeeEncryptionStatus>> newlyBlocked(
    Map<String, BeeEncryptionStatus> before,
    Map<String, BeeEncryptionStatus> after,
  ) =>
      [
        for (final e in after.entries)
          if (blocking.contains(e.value) && before[e.key] != e.value) e,
      ];

  static void _onChange() {
    final now = BeeDeviceConnection.encryptionStatus.value;
    final hits = newlyBlocked(_last, now);
    _last = Map.of(now);
    if (hits.isEmpty || _showing) return;
    final hit = hits.first;
    WidgetsBinding.instance.addPostFrameCallback((_) => _show(hit.key, hit.value));
  }

  static Future<void> _show(String deviceId, BeeEncryptionStatus status) async {
    final context = globalNavigatorKey.currentContext;
    if (context == null || _showing) return;
    // Still blocked? The status may have moved on while the frame was pending.
    if (BeeDeviceConnection.encryptionStatus.value[deviceId] != status) return;
    _showing = true;
    try {
      final open = await showDialog<bool>(
        context: context,
        // Never close on its own: a tap outside or the scrim must not dismiss it.
        // The only way out without a key is its own "Not now" button.
        barrierDismissible: false,
        builder: (dialogContext) {
          final l10n = dialogContext.l10n;
          final missing = keyMissing.contains(status);
          final reason = beeEncryptionStatusText(l10n, status);
          return AlertDialog(
            title: Text(missing ? l10n.beeKeyMissingTitle : l10n.beeAudioKeyTitle),
            content: SingleChildScrollView(
              child: Text(missing ? '$reason\n\n${l10n.beeKeyMissingHowTo}' : reason),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(l10n.notNow)),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(missing ? l10n.beeKeyMissingGetKey : l10n.open),
              ),
            ],
          );
        },
      );
      if (open == true) {
        await globalNavigatorKey.currentState?.push(
          MaterialPageRoute<void>(builder: (_) => BeeAudioKeyPage(deviceId: deviceId)),
        );
      }
    } finally {
      _showing = false;
    }
  }
}
