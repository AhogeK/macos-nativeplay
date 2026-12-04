import Foundation

/// Bounded scratch artifacts. Diagnostics are useful, but an unattended stream must not turn
/// `/tmp` into an append-only dump: every directory/log is pruned by age and by count.
enum TempArtifacts {
    private static let fm = FileManager.default
    private static let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
    private static let maxAge: TimeInterval = 24 * 60 * 60
    private static let maxDumps = 4
    private static let maxStallLogs = 8

    static func cleanup() {
        prune(prefix: "ps5stream-dump-", keep: maxDumps)
        prune(prefix: "ps5stream-stall-", keep: maxStallLogs)
        prune(prefix: "ps5stream.heartbeat", keep: 1)
    }

    static func newDumpDirectory() -> URL {
        prune(prefix: "ps5stream-dump-", keep: maxDumps - 1)
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let dir = root.appendingPathComponent("ps5stream-dump-\(stamp)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func stallLogURL() -> URL {
        prune(prefix: "ps5stream-stall-", keep: maxStallLogs - 1)
        return root.appendingPathComponent("ps5stream-stall-\(Int(Date().timeIntervalSince1970)).log")
    }

    static func phase0TraceURL() -> URL {
        prune(prefix: "ps5stream-phase0-", keep: 3)
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        return root.appendingPathComponent("ps5stream-phase0-\(stamp)-\(ProcessInfo.processInfo.processIdentifier).jsonl")
    }

    static func prunePhase0Traces() {
        prune(prefix: "ps5stream-phase0-", keep: 3)
    }

    static func pruneStallLogs() {
        prune(prefix: "ps5stream-stall-", keep: maxStallLogs)
    }

    static var heartbeatURL: URL {
        root.appendingPathComponent("ps5stream.heartbeat")
    }

    private static func prune(prefix: String, keep: Int) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return }
        let matches = urls
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { lhs, rhs in
                let left = (try? lhs.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                let right = (try? rhs.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                return left > right
            }
        var kept = 0
        for url in matches {
            let date = (try? url.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            let stale = Date().timeIntervalSince(date) > maxAge
            if stale || kept >= max(0, keep) {
                try? fm.removeItem(at: url)
            } else {
                kept += 1
            }
        }
    }
}
