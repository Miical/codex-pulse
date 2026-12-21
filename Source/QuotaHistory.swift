import Foundation

struct WeeklyQuotaSample {
    let account: String
    let time: Date
    let reset: Int
    let used: Double
}

struct DailyQuota: Identifiable {
    let id: Date
    let increase: Double?
    let note: String
}

struct LocalHistorySnapshot {
    let samples: [WeeklyQuotaSample]
    let latestQuota: WeeklyQuotaSample?
    let models: [ModelPerformance]
}

// All mutable file state is accessed under scanLock.
final class QuotaHistory: @unchecked Sendable {
    static let dayCount = 14
    private struct FileSamples {
        var size: UInt64 = 0
        var modified = Date.distantPast
        var offset: UInt64 = 0
        var account: String?
        var samples: [WeeklyQuotaSample] = []
        let speedLog = Log(collectPerformance: true)
    }

    private let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    static let modeDatabase = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/logs_2.sqlite")
    private let fractional = ISO8601DateFormatter()
    private let plain = ISO8601DateFormatter()
    private let scanLock = NSLock()
    private var cache: [URL: FileSamples] = [:]
    private let markers = ["session_meta", "token_count"].map { Data($0.utf8) }

    private let speedMarkers = ["turn_context", "token_usage_record", "task_started", "task_complete",
                                "turn_aborted", "call_output"].map { Data($0.utf8) }

    init() {
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func scan() -> LocalHistorySnapshot {
        scanLock.lock()
        defer { scanLock.unlock() }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let calendar = Calendar.current
        let now = Date()
        let oldest = calendar.date(byAdding: .day, value: -Self.dayCount,
                                   to: calendar.startOfDay(for: now)) ?? .distantPast
        var present = Set<URL>()
        for folder in ["sessions", "archived_sessions"] {
            let directory = base.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                                             options: .skipsHiddenFiles) else { continue }
            for case let url as URL in files where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, let modified = values.contentModificationDate, modified >= oldest else { continue }
                present.insert(url)
                var file = cache[url] ?? FileSamples()
                if file.size == size, file.modified == modified { continue }
                if file.size >= size || modified < file.modified { file = FileSamples() }
                do {
                    try read(url, through: UInt64(size), into: &file)
                    file.size = UInt64(size)
                    file.modified = modified
                    cache[url] = file
                } catch {
                    cache.removeValue(forKey: url)
                }
            }
        }
        cache = cache.filter { present.contains($0.key) }
        let samples = cache.values.flatMap(\.samples).filter { $0.time >= oldest && $0.time <= now }
        return LocalHistorySnapshot(samples: samples,
            latestQuota: samples.max { $0.time < $1.time },
            models: ModelPerformance.summarize(cache.values.flatMap { $0.speedLog.reading.samples },
                                               modes: TurnSpeedModes.read(from: Self.modeDatabase)))
    }

    private func read(_ url: URL, through size: UInt64, into result: inout FileSamples) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: result.offset)
        var remaining = size - result.offset
        var pending = Data()
        while remaining > 0, let chunk = try file.read(upToCount: Int(min(remaining, 262144))), !chunk.isEmpty {
            remaining -= UInt64(chunk.count)
            pending.append(chunk)
            var start = pending.startIndex
            while let end = pending[start...].firstIndex(of: 10) {
                consume(pending[start..<end], into: &result)
                start = end + 1
            }
            result.offset += UInt64(start - pending.startIndex)
            pending = pending[start...]
        }
        if remaining > 0 { throw CocoaError(.fileReadUnknown) }
    }

    private func consume(_ line: Data, into result: inout FileSamples) {
        let prefix = line.prefix(256)
        if speedMarkers.contains(where: { prefix.range(of: $0) != nil }) {
            result.speedLog.consume(line, midnight: .infinity)
        }
        guard markers.contains(where: { prefix.range(of: $0) != nil }),
              let row = try? JSONSerialization.jsonObject(with: line) as? Obj,
              let payload = row["payload"] as? Obj else { return }

        if row["type"] as? String == "session_meta" {
            if let account = payload["creator_account_id"] as? String, !account.isEmpty {
                let user = payload["creator_user_id"] as? String ?? ""
                result.account = "\(account)|\(user)"
            } else {
                result.account = nil
            }
            return
        }

        guard row["type"] as? String == "event_msg", payload["type"] as? String == "token_count",
              let account = result.account, let timestamp = row["timestamp"] as? String,
              let time = fractional.date(from: timestamp) ?? plain.date(from: timestamp),
              let limits = payload["rate_limits"] as? Obj, (limits["limit_id"] as? String ?? "codex") == "codex" else { return }

        for name in ["primary", "secondary"] {
            guard let window = limits[name] as? Obj, int(window, "window_minutes") == 10080,
                  let used = window["used_percent"] as? Double, (0...100).contains(used),
                  let reset = window["resets_at"] as? Int, Double(reset) > time.timeIntervalSince1970 else { continue }
            result.samples.append(WeeklyQuotaSample(account: account, time: time, reset: reset, used: used))
            break
        }
    }

    // Live replies have no account identifier. Only extend a matching observed window.
    static func liveSample(_ live: WeeklyAllowance, matching latest: WeeklyQuotaSample) -> WeeklyQuotaSample? {
        guard live.observedAt > latest.time, abs(live.resetsAt.timeIntervalSince1970 - Double(latest.reset)) <= 60 else { return nil }
        return WeeklyQuotaSample(account: latest.account, time: live.observedAt,
                                 reset: Int(live.resetsAt.timeIntervalSince1970), used: 100 - live.remaining)
    }

    static func days(_ input: [WeeklyQuotaSample], now: Date = Date(), calendar: Calendar = .current) -> [DailyQuota] {
        let samples = input.filter { $0.time <= now }.sorted { $0.time < $1.time }
        guard let latest = samples.last else { return [] }

        let grouped = Dictionary(grouping: samples.filter { $0.account == latest.account }) {
            calendar.startOfDay(for: $0.time)
        }
        guard let earliest = grouped.keys.min() else { return [] }
        var date = calendar.startOfDay(for: now)
        var days: [DailyQuota] = []

        while date >= earliest && days.count < dayCount {
            let values = grouped[date] ?? []
            if let first = values.first, let last = values.last {
                let yesterday = calendar.date(byAdding: .day, value: -1, to: date)
                let prior = yesterday.flatMap { grouped[$0]?.last }
                let start = Date(timeIntervalSince1970: Double(last.reset) - 7 * 86400)
                let sameWindow = values.allSatisfy { abs($0.reset - last.reset) <= 60 }
                let time = last.time.formatted(date: .omitted, time: .shortened)
                let increase: Double?
                let note: String
                if start >= date && start <= last.time && (sameWindow || first.time < start) {
                    increase = last.used
                    note = "本周期开始至 \(time)，仅计重置后用量"
                } else if !sameWindow {
                    increase = nil
                    note = "额度窗口变化，无法确定起点"
                } else if let prior, abs(prior.reset - last.reset) <= 60 {
                    increase = last.used - prior.used
                    note = "昨日 \(prior.time.formatted(date: .omitted, time: .shortened)) 至今日 \(time)，跨夜变化计入今日（估算）"
                } else if first.time < last.time {
                    increase = last.used - first.used
                    note = "\(first.time.formatted(date: .omitted, time: .shortened))–\(time)，仅计日内观测"
                } else {
                    increase = nil
                    note = "缺少可比较的额度记录"
                }
                let rollback = zip(values, values.dropFirst()).contains { $0.used > $1.used && abs($0.reset - $1.reset) <= 60 }
                days.append(DailyQuota(id: date, increase: increase,
                    note: note + (rollback || (increase ?? 0) < 0 ? "，期间有回落" : "")))
            } else {
                days.append(DailyQuota(id: date, increase: nil, note: "当天无额度记录"))
            }
            guard let previousDay = calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previousDay
        }
        return days
    }
}
