import 'dart:async';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/services/auth_service.dart';

/// Who is signed in right now, for code that used to ask Firebase. Signed in
/// means paired with the Myna Server and the session hasn't ended.
abstract final class MynaSession {
  static MynaUser? get currentUser => AuthService.instance.currentUser;

  static String? get currentUid => currentUser?.uid;

  /// Fires when the signed-in user may have changed: a new pairing, signing
  /// out, or the server ending the session.
  static Stream<MynaUser?> userChanges() {
    late final StreamController<MynaUser?> controller;
    StreamSubscription<Object?>? pairing;
    StreamSubscription<Object?>? generation;
    void emit(Object? _) => controller.add(currentUser);
    controller = StreamController<MynaUser?>.broadcast(
      onListen: () {
        pairing = MynaServer.instance.changes.listen(emit);
        generation = AuthService.instance.sessionGenerationEvents.listen(emit);
        scheduleMicrotask(() => emit(null));
      },
      onCancel: () async {
        await pairing?.cancel();
        await generation?.cancel();
      },
    );
    return controller.stream;
  }
}
