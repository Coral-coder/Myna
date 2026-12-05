import Foundation
import CoreSpotlight
import CryptoKit

/// The two Runner flavors share an App Group, so every persisted Siri value
/// needs a bundle-specific name even when its account uid is the same.
struct SiriStorageNamespace {
    static let current = SiriStorageNamespace(bundleID: Bundle.main.bundleIdentifier ?? "com.omi.unknown")
    let bundleID: String
    var snapshotFileName: String { "siri-index-snapshot-\(bundleID).json" }
    var ownerKey: String { "\(bundleID).siri.snapshot.owner" }
    var pendingWipeOwnersKey: String { "\(bundleID).siri.pending.wipe.owners" }
    var pendingLateRepairOwnersKey: String { "\(bundleID).siri.pending.late.repair.owners" }
    var generationKey: String { "\(bundleID).siri.session.generation" }
    var enabledKey: String { "\(bundleID).siri.index.enabled" }
    var pendingRouteKey: String { "\(bundleID).siri.pending.route" }
    var sessionConfigKey: String { "\(bundleID).siri.session.config" }
    var telemetryKey: String { "\(bundleID).siri.telemetry.pending" }
    var keychainService: String { "com.omi.siri.session.\(bundleID)" }
    var keychainAccount: String { "siri-session-token.\(bundleID)" }
    func indexName(for uid: String) -> String {
        let digest = SHA256.hash(data: Data(uid.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        return "omi.siri.\(bundleID).\(digest)"
    }
}

enum SiriStorageLocation {
    static func container(groupURL: URL?, appSupportURL: URL) -> URL {
        groupURL ?? appSupportURL.appendingPathComponent("SiriIndex", isDirectory: true)
    }
}

/// IDs whose persisted projection changed or disappeared. A complete server
/// traversal updates only these Spotlight entries; unchanged entries stay put.
enum SiriSnapshotDelta {
    static func changedIDs<Value: Equatable>(from before: [String: Value], to after: [String: Value]) -> [String] {
        Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
    }
}
