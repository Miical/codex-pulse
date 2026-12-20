import Foundation
import SQLite3

enum SpeedMode: String, Codable {
    case fast = "Fast"
    case standard = "标准"
    case unknown = "未记录"

    init(tier: String?) {
        switch tier?.lowercased() {
        case "priority", "fast": self = .fast
        case "default", "standard", "normal": self = .standard
        default: self = .unknown
        }
    }
}

struct ModelConfiguration: Hashable {
    let model: String
    let effort: String
    let mode: SpeedMode
}

struct RequestIdentity {
    let response: String
    let thread: String
    let turn: String
    let rootTurn: String?
    let model: String
    let effort: String
    let mode: SpeedMode
}

struct ModelPerformance: Identifiable {
    let id: ModelConfiguration
    var tokens = 0
    var seconds = 0.0
    var count = 0
    var usageShare = 0.0

    var rate: String { String(format: "%.1f", Double(tokens) / seconds) }

    struct TurnKey: Hashable, Codable {
        let thread: String
        let turn: String
    }

    static func summarize(_ samples: [Sample], modes: [TurnKey: SpeedMode],
                          now: Date = Date(), window: TimeInterval = 7 * 86400) -> [Self] {
        let cutoff = now.timeIntervalSince1970 - window
        var requests: [String: (Sample, ModelConfiguration)] = [:]
        for sample in samples {
            guard sample.time >= cutoff, sample.time <= now.timeIntervalSince1970,
                  sample.tokens > 0, sample.seconds > 0, let request = sample.request else { continue }
            let turnMode = modes[TurnKey(thread: request.thread, turn: request.turn)]
            let rootMode = request.rootTurn.flatMap { modes[TurnKey(thread: request.thread, turn: $0)] }
            let mode = request.mode == .unknown ? (turnMode ?? rootMode ?? .unknown) : request.mode
            // Missing tier metadata must not be counted as standard usage.
            let config = ModelConfiguration(model: request.model, effort: request.effort, mode: mode)
            let id = request.response.isEmpty ? "\(request.thread)|\(sample.time)|\(sample.tokens)" : request.response
            if let (previous, previousConfig) = requests[id] {
                let oldQuality = (previousConfig.mode == .unknown ? 0 : 2) + (previousConfig.effort.isEmpty ? 0 : 1)
                let newQuality = (mode == .unknown ? 0 : 2) + (config.effort.isEmpty ? 0 : 1)
                if oldQuality > newQuality || (oldQuality == newQuality && previous.seconds <= sample.seconds) { continue }
            }
            requests[id] = (sample, config)
        }

        var totals: [ModelConfiguration: Self] = [:]
        for (sample, config) in requests.values {
            var total = totals[config] ?? Self(id: config)
            total.tokens += sample.tokens
            total.seconds += sample.seconds
            total.count += 1
            totals[config] = total
        }
        let allTokens = totals.values.reduce(0) { $0 + $1.tokens }
        guard allTokens > 0 else { return [] }
        for configuration in Array(totals.keys) {
            guard var total = totals[configuration] else { continue }
            total.usageShare = Double(total.tokens) / Double(allTokens)
            totals[configuration] = total
        }
        return totals.values.sorted {
            if $0.usageShare != $1.usageShare { return $0.usageShare > $1.usageShare }
            if ($0.id.mode == .unknown) != ($1.id.mode == .unknown) { return $0.id.mode != .unknown }
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.id.model != $1.id.model { return $0.id.model < $1.id.model }
            if $0.id.effort != $1.id.effort { return $0.id.effort < $1.id.effort }
            return $0.id.mode.rawValue < $1.id.mode.rawValue
        }
    }
}

// Codex's local feedback tags record the requested service tier and the corresponding turn ID.
enum TurnSpeedModes {
    typealias Key = ModelPerformance.TurnKey
    struct Entry: Codable, Equatable {
        let mode: SpeedMode
        let timestamp: Int64
    }

    static func merged(_ saved: [Key: Entry], _ current: [Key: Entry], now: Int64) -> [Key: Entry] {
        let cutoff = now - 7 * 86400
        return saved.filter { $0.value.timestamp >= cutoff }.merging(
            current.filter { $0.value.timestamp >= cutoff }) { old, new in
            Entry(mode: old.mode == new.mode ? old.mode : .unknown, timestamp: max(old.timestamp, new.timestamp))
        }
    }

    static func read(from url: URL) -> [Key: SpeedMode] {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.github.Miical.codex-pulse", isDirectory: true)
        let file = folder.appendingPathComponent("turn-modes-v1.json")
        let saved = (try? JSONDecoder().decode([Key: Entry].self, from: Data(contentsOf: file))) ?? [:]
        let entries = merged(saved, readLogs(url), now: Int64(Date().timeIntervalSince1970))
        if entries != saved {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
        }
        return entries.mapValues(\.mode)
    }

    private static func readLogs(_ url: URL) -> [Key: Entry] {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }

        let sql = """
        SELECT thread_id, substr(feedback_log_body, instr(feedback_log_body, 'turn_id=') + 8, 36),
               CASE
                 WHEN instr(feedback_log_body, '"service_tier":"priority"') > 0 THEN 'priority'
                 WHEN instr(feedback_log_body, '"service_tier":"default"') > 0 THEN 'default'
               END, ts
        FROM logs
        WHERE target = 'feedback_tags' AND thread_id IS NOT NULL
          AND instr(feedback_log_body, 'turn_id=') > 0
          AND (instr(feedback_log_body, '"service_tier":"priority"') > 0
               OR instr(feedback_log_body, '"service_tier":"default"') > 0)
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }

        var modes: [Key: Entry] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let thread = sqlite3_column_text(statement, 0),
                  let turn = sqlite3_column_text(statement, 1),
                  let tier = sqlite3_column_text(statement, 2) else { continue }
            let turnID = String(cString: turn).lowercased()
            guard UUID(uuidString: turnID) != nil else { continue }
            let key = ModelPerformance.TurnKey(thread: String(cString: thread).lowercased(), turn: turnID)
            let mode = SpeedMode(tier: String(cString: tier))
            let existing = modes[key]
            let conflict = existing.map { $0.mode != mode } ?? false
            modes[key] = Entry(mode: conflict ? .unknown : mode,
                               timestamp: max(existing?.timestamp ?? 0, sqlite3_column_int64(statement, 3)))
        }
        return modes
    }
}
