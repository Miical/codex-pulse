import SwiftUI
import AppKit

struct Panel: View {
    @ObservedObject var state: State

    private let inset: CGFloat = 12
    private let cardWidth: CGFloat = 135
    private let columnGap: CGFloat = 7
    private var ink: Color { Color.primary.opacity(0.72) }
    private var hairline: Color { Color.primary.opacity(0.075) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            overview(state.snapshot)
            quota
            rule
            conversations(state.snapshot.conversations)
            rule
            modelPerformance
            footer(errors: state.snapshot.errors)
        }
        .padding(inset)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 7) {
            Text("Codex Pulse")
                .font(.system(size: 13, weight: .semibold))
            Circle()
                .fill(Color.secondary.opacity(0.55))
                .frame(width: 5, height: 5)
            Text(state.snapshot.active.isEmpty ? "空闲" : "运行中 \(state.snapshot.active.count)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private func overview(_ snapshot: PulseSnapshot) -> some View {
        let status = state.statusRate

        return HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(status.number)
                    .font(.system(size: 29, weight: .medium))
                    .monospacedDigit()
                    .modifier(ActiveReadoutShimmer(active: status.waiting))
                    .help("当前有读数的运行中对话 \(status.rateCount)/\(snapshot.active.count)")
                Text("token/s")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 2)

            VStack(alignment: .trailing, spacing: 2) {
                Text(compactTokens(snapshot.daily))
                    .font(.system(size: 14, weight: .medium))
                    .monospacedDigit()
                Text("今日 · \(snapshot.count.formatted()) 次请求")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            .help("\(snapshot.daily.formatted()) tokens · \(snapshot.count.formatted()) 次请求")
        }
        .accessibilityElement(children: .contain)
    }

    private var quota: some View {
        let now = Date()
        let allowance = state.currentWeeklyAllowance
        let estimate = allowance?.dailyEstimate(forecast: state.forecast, now: now)
        let window = forecastWindowText(state.forecast, now: now)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("周额度")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let allowance {
                    Text((allowance.remaining / 100).formatted(.percent.precision(.fractionLength(0))) + " 剩余")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ink)
                }
            }

            if let allowance {
                ProgressView(value: allowance.remaining, total: 100)
                    .controlSize(.small)
                    .tint(.secondary)
                    .accessibilityLabel("周额度剩余")
            }

            quotaHistory

            Text("额度预测")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("预计日均可用")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let estimate {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            let percent = estimate.percent
                            Text(percent > 0 && percent < 0.1
                                 ? "<0.1%"
                                 : (percent / 100).formatted(.percent.precision(.fractionLength(0...1))))
                                .font(.system(size: 20, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("/ 天")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Text("可用至  " + shortTime(estimate.deadline))
                            .font(.system(size: 9, weight: .regular))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("—").font(.system(size: 17, weight: .medium))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("剩余周额度除以距较早重置时间的天数，不足 24 小时按一天算。")

                Rectangle()
                    .fill(hairline)
                    .frame(width: 1)
                    .frame(height: 42)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    if let allowance {
                        HStack(spacing: 6) {
                            Text("正常重置")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(shortTime(allowance.resetsAt))
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                        }
                    }
                    if let window {
                        HStack(spacing: 6) {
                            Link("预测窗口", destination: ResetForecast.source)
                                .foregroundStyle(.secondary)
                                .help("打开 Codex 重置预测")
                            Spacer(minLength: 2)
                            Text(window)
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                    }
                    if let odds = forecastOddsText(state.forecast) {
                        HStack(spacing: 6) {
                            Text("重置概率")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(odds)
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .lineLimit(1)
                    }
                }
                .font(.system(size: 9))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private func forecastOddsText(_ forecast: ResetForecast?) -> String? {
        guard let forecast else { return nil }
        let values = [(24, forecast.viewModel.probability24h), (48, forecast.viewModel.probability48h)]
            .compactMap { hours, value -> String? in
                guard let value, (0...1).contains(value) else { return nil }
                return "\(hours)h " + value.formatted(.percent.precision(.fractionLength(0)))
            }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    private func forecastWindowText(_ forecast: ResetForecast?, now: Date) -> String? {
        guard let window = forecast?.viewModel.activeWindow, window.active else { return nil }
        if window.isOverduePending == true { return "待确认" }
        guard let start = window.expectedAt else { return nil }

        if let end = window.expectedEndAt, end > start, end > now {
            return shortTime(start) + "–" + shortTime(end)
        }
        if window.expectedPrecision != "range", start > now {
            return shortTime(start)
        }
        if (window.expectedEndAt ?? start) <= now {
            return "等待确认"
        }
        return nil
    }

    private var quotaHistory: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("每日消耗")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)

            if let history = state.localHistory?.quotaDays {
                let calendar = Calendar.current
                let today = calendar.startOfDay(for: Date())
                let byDate = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
                let days = (0..<QuotaHistory.dayCount).reversed().compactMap { offset in
                    calendar.date(byAdding: .day, value: -offset, to: today).map { date in
                        byDate[date] ?? DailyQuota(id: date, increase: nil, note: "当天无额度记录")
                    }
                }
                let peak = max(1, days.compactMap(\.increase).max() ?? 0)

                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(days) { day in
                        VStack(spacing: 2) {
                            Text(day.increase.map {
                                $0.formatted(.number.precision(.fractionLength(0...1)))
                            } ?? "—")
                                .font(.system(size: 9))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .foregroundStyle(day.increase == nil ? Color.secondary : .primary)

                            ZStack(alignment: .bottom) {
                                Capsule()
                                    .fill(hairline)
                                    .frame(width: 10)
                                if let increase = day.increase {
                                    Capsule()
                                        .fill(ink.opacity(day.id == today ? 0.92 : 0.45))
                                        .frame(width: 10, height: increase > 0 ? max(3, 25 * increase / peak) : 0)
                                }
                            }
                            .frame(height: 25)

                            Text(day.id == today ? "今" : day.id.formatted(.dateTime.day()))
                                .font(.system(size: 9, weight: day.id == today ? .semibold : .regular))
                                .foregroundStyle(day.id == today ? ink : Color.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .help(day.id.formatted(date: .abbreviated, time: .omitted) + " · " + day.note)
                    }
                }
                .frame(height: 45)
            } else {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array([8.0, 13, 10, 17, 11, 15, 9, 10, 14, 8, 12, 16, 9, 11].enumerated()), id: \.offset) { _, height in
                        Capsule()
                            .fill(Color.secondary.opacity(0.24))
                            .frame(width: 10, height: height)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: 43, alignment: .bottom)
                    }
                }
                .frame(height: 45)
                .panelShimmer()
                .accessibilityLabel("正在读取近十四天额度")
            }
        }
    }

    private var rule: some View {
        Rectangle()
            .fill(hairline)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func sectionTitle(_ title: String, note: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 4)
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func conversations(_ readings: [Reading]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("最近活跃对话")

            if readings.isEmpty {
                Text("暂无会话记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(readings.enumerated()), id: \.element.thread) { index, reading in
                            ConversationCard(reading: reading, ink: ink)
                                .frame(width: cardWidth)
                                .padding(.trailing, index == readings.count - 1 ? 0 : columnGap)

                            if index < readings.count - 1 {
                                Rectangle()
                                    .fill(hairline)
                                    .frame(width: 1, height: 64)
                                    .padding(.trailing, columnGap)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var modelPerformance: some View {
        let models = state.localHistory?.models ?? []
        return VStack(alignment: .leading, spacing: 5) {
            sectionTitle("近 7 天模型")

            if models.isEmpty {
                if state.localHistory == nil {
                    VStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { _ in
                            HStack {
                                Capsule().frame(width: 93, height: 5)
                                Spacer()
                                Capsule().frame(width: 38, height: 5)
                            }
                        }
                    }
                    .foregroundStyle(Color.secondary.opacity(0.26))
                    .panelShimmer()
                    .accessibilityLabel("正在读取近七天模型统计")
                } else {
                    Text("暂无测速记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                            ModelPerformanceRow(model: model, ink: ink)
                            if index < models.count - 1 { rule }
                        }
                    }
                }
                .frame(height: min(CGFloat(models.count) * 27, 81))
                .scrollIndicators(.hidden)
            }
        }
    }

    private func footer(errors: Int) -> some View {
        HStack(spacing: 8) {
            if errors > 0 {
                Text("部分日志无法读取")
                    .foregroundStyle(.orange)
            }
            Spacer()
            Button("退出") { NSApp.terminate(nil) }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
    }

    private func compactTokens(_ count: Int) -> String {
        if count < 1_000 { return count.formatted() }
        let units: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        let (scale, suffix) = units.first { Double(count) >= $0.0 * 0.999995 } ?? (1e3, "K")
        return (Double(count) / scale).formatted(.number.precision(.fractionLength(0...2))) + suffix
    }

    private func shortTime(_ date: Date) -> String {
        date.formatted(.dateTime.month(.twoDigits).day().hour().minute())
    }
}

private struct ModelPerformanceRow: View {
    let model: ModelPerformance
    let ink: Color

    var body: some View {
        let effort = model.id.effort.isEmpty ? "档位未知" : model.id.effort.capitalized
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(model.id.model)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.primary)
                Text(model.id.mode.rawValue + " · " + effort)
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)

            Spacer(minLength: 3)

            Text(model.usageShare.formatted(.percent.precision(.fractionLength(0))))
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .fixedSize()
            Text(model.rate + " token/s")
                .font(.system(size: 8))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(height: 26)
        .help("\(model.count.formatted()) 次请求 · 输出 Token 占比 \(model.usageShare.formatted(.percent.precision(.fractionLength(1)))) · 总输出 Token 除以累计请求时长")
    }
}

private struct ConversationCard: View {
    let reading: Reading
    let ink: Color

    var body: some View {
        let speed = activeRate(reading)
        let title = reading.title.isEmpty ? (reading.folder.isEmpty ? "未命名对话" : reading.folder) : reading.title
        let model = [reading.model, reading.effort].filter { !$0.isEmpty }.joined(separator: " · ")
        let context = reading.limit > 0 ? Double(reading.context) / Double(reading.limit) : nil

        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(model.isEmpty ? "Codex" : model)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(speed.map { String(format: "%.1f", $0) } ?? rate(reading))
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .modifier(ActiveReadoutShimmer(active: reading.active && speed == nil))
                Text("token/s")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(reading.active ? "运行中" : age(reading.stamp))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.caption2)
        .help(details(context: context))
    }

    private func details(context: Double?) -> String {
        let firstToken = reading.ttft.map { String(format: "%.2f 秒", Double($0) / 1000) } ?? "—"
        let cache = reading.input > 0
            ? (Double(reading.cached) / Double(reading.input)).formatted(.percent.precision(.fractionLength(1)))
            : "—"
        let wait = reading.firstVisible.map { String(format: "%.2f 秒", Double($0) / 1000) } ?? "—"
        return [
            "首 Token " + firstToken + " · 正文起始 " + wait,
            "上下文 " + (context?.formatted(.percent.precision(.fractionLength(0...1))) ?? "—"),
            "正文均速 " + average(reading.body5),
            "15 分钟均速 " + average(reading.recent(15)),
            "30 分钟均速 " + average(reading.recent(30)),
            "本轮输出 " + reading.turnOutput.formatted() + " tokens",
            "缓存命中率 " + cache
        ].joined(separator: "\n")
    }
}
