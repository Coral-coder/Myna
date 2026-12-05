// Myna: Omi's Siri and Spotlight integration was built on Firebase Auth
// (it mirrored the Firebase ID token for engine-free Siri reads). Myna has no
// Firebase, so the integration is off; SiriBridge.swift keeps the stub the
// Dart side talks to. Bringing Siri back means rebuilding it on the Myna
// Server pairing token.
import Flutter
import Foundation

/// Keeps the Pigeon channel registered while Siri is off, so the Dart side
/// gets empty answers instead of missing-channel errors.
final class SiriBridge: SiriIndexApi {
    static let shared = SiriBridge()
    func installNativeAuthFence() {}
    func retryPendingWipeOnLaunch() {}
    func attach(messenger: FlutterBinaryMessenger) {
        SiriIndexApiSetup.setUp(binaryMessenger: messenger, api: self)
    }
    func upsertConversations(uid: String, conversations: [SiriConversation], completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func reconcileConversations(uid: String, conversations: [SiriConversation], coveredAfterMs: Int64?, completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func upsertMemories(uid: String, memories: [SiriMemory], completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func reconcileMemories(uid: String, memories: [SiriMemory], completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func upsertTasks(uid: String, tasks: [SiriTask], completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func reconcileTasks(uid: String, tasks: [SiriTask], includeCompleted: Bool, completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func deleteEntities(uid: String, type: String, ids: [String], completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func repairOwnerIndex(uid: String, completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func wipe(completion: @escaping (Result<Int64, Error>) -> Void) { completion(.success(0)) }
    func prepareForSignOut(completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func generationForOwner(uid: String, completion: @escaping (Result<Int64?, Error>) -> Void) { completion(.success(nil)) }
    func setEnabled(enabled: Bool, completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func setCurrentScreen(route: String, entityId: String?) throws {}
    func publishSessionConfig(config: SiriSessionConfig, completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func takePendingRoute() throws -> SiriPendingRoute? { nil }
    func finishPendingRoute(route: String, uid: String, generation: Int64, delivered: Bool) throws {}
    func isEnabled() throws -> Bool { false }
    func takeTelemetry() throws -> [SiriTelemetryRecord] { [] }
    /// Stable-compiler fallback: the Siri toolchain did not compile this build,
    /// so omi/shortcuts_button is unregistered and Dart must not request it.
    func appShortcutsAvailable() throws -> Bool { false }
    func donateAction(uid: String, type: String, id: String, completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
}
