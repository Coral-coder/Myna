import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/devices/connectors/bee_connection.dart';

// Capture-surface state for a Bee bracelet: it reads as listening only once the
// key is in and audio is decoding, and it asks the user for the key page when
// it is stuck on a missing or wrong key. These drive pendantCaptureVerified and
// pendantCaptureActionRequired in the capture controller.
void main() {
  group('beeCaptureVerified', () {
    test('ready is the only decoding status, so only it is verified', () {
      expect(BeeDeviceConnection.beeCaptureVerified(BeeEncryptionStatus.ready), isTrue);
      for (final s in BeeEncryptionStatus.values.where((s) => s != BeeEncryptionStatus.ready)) {
        expect(BeeDeviceConnection.beeCaptureVerified(s), isFalse, reason: '$s should not read as verified');
      }
    });

    test('null (firmware with no encryption, plain AAC) reads as verified', () {
      expect(BeeDeviceConnection.beeCaptureVerified(null), isTrue);
    });
  });

  group('beeCaptureActionRequired', () {
    test('a wrong or unusable key needs the user (reviewer item 1)', () {
      for (final s in [
        BeeEncryptionStatus.keyDoesNotDecrypt,
        BeeEncryptionStatus.wrongDevice,
        BeeEncryptionStatus.sealedNoKey,
        BeeEncryptionStatus.needsFullToken,
        BeeEncryptionStatus.installNoReply,
        BeeEncryptionStatus.installRejected,
        BeeEncryptionStatus.noSecureIds,
        BeeEncryptionStatus.noSessionNonce,
        BeeEncryptionStatus.setupFailed,
        BeeEncryptionStatus.opusNotSupported,
      ]) {
        expect(BeeDeviceConnection.beeCaptureActionRequired(s), isTrue, reason: '$s should ask the user for the key page');
      }
    });

    test('ready and the short waits for first audio need no user action', () {
      for (final s in [
        BeeEncryptionStatus.ready,
        BeeEncryptionStatus.awaitingAudio,
        BeeEncryptionStatus.keySaved,
      ]) {
        expect(BeeDeviceConnection.beeCaptureActionRequired(s), isFalse, reason: '$s should not ask the user');
      }
      expect(BeeDeviceConnection.beeCaptureActionRequired(null), isFalse);
    });
  });

  test('recovery: a wrong key shows no-audio + action, then clears once the right key decodes', () {
    // Wrong key: not verified, user action needed.
    expect(BeeDeviceConnection.beeCaptureVerified(BeeEncryptionStatus.keyDoesNotDecrypt), isFalse);
    expect(BeeDeviceConnection.beeCaptureActionRequired(BeeEncryptionStatus.keyDoesNotDecrypt), isTrue);
    // The right key is fetched and installed: the handshake moves to awaiting
    // the first decrypted audio (a wait, not an action), then to ready (live).
    expect(BeeDeviceConnection.beeCaptureActionRequired(BeeEncryptionStatus.awaitingAudio), isFalse);
    expect(BeeDeviceConnection.beeCaptureVerified(BeeEncryptionStatus.awaitingAudio), isFalse);
    expect(BeeDeviceConnection.beeCaptureVerified(BeeEncryptionStatus.ready), isTrue);
    expect(BeeDeviceConnection.beeCaptureActionRequired(BeeEncryptionStatus.ready), isFalse);
  });
}
