import Foundation

struct ResetForecast: Decodable {
    struct Window: Decodable {
        let active: Bool
        let kind: String?
        let expectedAt: Date?
        let expectedEndAt: Date?
        let expectedPrecision: String?
        let isOverduePending: Bool?
    }

    struct RegularReset: Decodable {
        let expectedAt: Date?
    }

    struct Forecast: Decodable {
        let probability24h: Double?
        let probability48h: Double?
        let activeWindow: Window?
        let regularResetForecast: RegularReset?
    }

    struct Health: Decodable {
        let stale: Bool
    }

    let schemaVersion: String
    let checkedAt: Date
    let dataHealth: Health
    let viewModel: Forecast

    static let source = URL(string: "https://codex.gussuriworks.com/zh")!
    private static let endpoint = URL(string: "https://codex.gussuriworks.com/api/current?locale=zh")!

    static func fetch() async throws -> ResetForecast {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(from: endpoint)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            let plain = Date.ISO8601FormatStyle()
            let value = try decoder.singleValueContainer()
            let string = try value.decode(String.self)
            guard let date = (try? fractional.parse(string)) ?? (try? plain.parse(string)) else {
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Expected ISO 8601 date")
            }
            return date
        }
        let report = try decoder.decode(Self.self, from: data)
        guard report.schemaVersion == "public-v1" else {
            throw URLError(.cannotParseResponse)
        }
        return report
    }

    func upcomingReset(now: Date) -> (date: Date, label: String)? {
        if let window = viewModel.activeWindow, window.active, window.isOverduePending != true,
           let start = window.expectedAt {
            if let end = window.expectedEndAt, end > start, end > now {
                return start > now ? (start, "预测窗口起点") : (end, "预测窗口截止")
            }
            if window.expectedPrecision != "range", start > now {
                return (start, "预测重置")
            }
        }
        if let regular = viewModel.regularResetForecast?.expectedAt, regular > now {
            return (regular, "观测站常规预测")
        }
        return nil
    }

    func isDelayed(now: Date) -> Bool {
        dataHealth.stale || now.timeIntervalSince(checkedAt) >= 30 * 60
    }

    func compactOdds(now: Date) -> String? {
        let probabilities = [(24, viewModel.probability24h), (48, viewModel.probability48h)]
        let labels = probabilities.compactMap { hours, value -> String? in
            guard let value, (0...1).contains(value) else { return nil }
            return "\(hours)h " + value.formatted(.percent.precision(.fractionLength(0)))
        }
        guard !labels.isEmpty else { return nil }
        return (isDelayed(now: now) ? "上次 · " : "") + labels.joined(separator: "  /  ")
    }

    func lines(now: Date = Date(), includeOdds: Bool = true) -> [String] {
        let window = viewModel.activeWindow
        var lines: [String] = []
        if let window, window.active, window.isOverduePending == true {
            lines.append("预告已过期 · 等待确认")
        } else if let window, window.active, let start = window.expectedAt {
            let label = window.kind == "official" ? "预告窗口" : "预计窗口"
            if let end = window.expectedEndAt, end > start, end > now {
                lines.append("\(label) · \(format(start)) 至 \(format(end))")
            } else if window.expectedPrecision != "range", start > now {
                lines.append("\(label) · \(format(start))")
            } else if (window.expectedEndAt ?? start) <= now {
                lines.append("预计窗口已过 · 等待确认")
            }
        }
        if lines.isEmpty, let date = viewModel.regularResetForecast?.expectedAt, date > now {
            lines.append("常规重置预测 · \(format(date))")
        }
        let delayed = isDelayed(now: now)
        if includeOdds {
            let probabilities = [(24, viewModel.probability24h), (48, viewModel.probability48h)]
            for (hours, value) in probabilities {
                guard let value, (0...1).contains(value) else { continue }
                let prefix = delayed ? "上次预测的" : "未来"
                lines.append("\(prefix) \(hours) 小时概率 \(value.formatted(.percent.precision(.fractionLength(0))))")
            }
        }
        if lines.isEmpty { lines.append(compactOdds(now: now) == nil ? "暂无预测" : "暂无具体时间") }
        return lines
    }

    private func format(_ date: Date) -> String {
        date.formatted(.dateTime.month(.twoDigits).day().hour().minute())
    }
}
