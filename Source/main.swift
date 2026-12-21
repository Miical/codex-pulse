import SwiftUI
import AppKit
import Darwin

typealias Obj = [String:Any]
func int(_ obj:Obj,_ key:String)->Int { obj[key] as? Int ?? 0 }
struct Sample {
    var time:Double, tokens:Int, seconds:Double, model:String
    var request: RequestIdentity? = nil
}
func average(_ samples:[Sample])->String {
    let seconds = samples.reduce(0){$0+$1.seconds}
    return seconds>0 ? String(format:"%.1f token/s",Double(samples.reduce(0){$0+$1.tokens})/seconds):"—"
}
struct Reading {
    var title = "", folder = ""
    var thread = "", effort = "", limits:[String] = [], samples:[Sample] = [], body:[Sample] = []
    var live:Double?, connected = false, firstVisible:Int?, desktop = false
    var group:String { model+"|"+effort }
    var body5:[Sample] {Array(body.filter{$0.model==group}.suffix(5))}
    func recent(_ minutes:Int)->[Sample] {
        let since = Date().timeIntervalSince1970-Double(minutes*60)
        return samples.filter{$0.time>=since && $0.model==group}
    }
    var model = "Codex", stamp = 0.0, active = false, ttft:Int?
    var input = 0, output = 0, cached = 0, context = 0, limit = 0
    var speeds:[Double] = [], measured = 0.0, turnStart = 0.0
    var turnOutput = 0
}
final class Log {
    var intervals:[(Int,Int)] = [], tool = false, invalid = false
    var quotaStamp = 0.0, quota:[(Int,Double,Int)] = []
    func clearRequest(){intervals.removeAll();tool = false;invalid = false}
    func textSeconds()->Double {
        var end = 0, duration = 0
        for (a,b) in intervals.sorted(by:{$0.0<$1.0}) {
            duration += max(0,b-max(a,end));end = max(end,b)
        }
        return Double(duration)/1000
    }
    var offset:UInt64 = 0, start = 0.0, reading = Reading()
    var records:[String:Int] = [:]
    let iso = ISO8601DateFormatter()
    private let collectPerformance: Bool
    private var turnConfigurations: [String: (effort: String, mode: SpeedMode)] = [:]

    init(collectPerformance: Bool = false) {
        self.collectPerformance = collectPerformance
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }
    func consume(_ line:Data, midnight:Double) {
        guard let row = try? JSONSerialization.jsonObject(with:line) as? Obj,
              let p = row["payload"] as? Obj,let t = row["timestamp"] as? String,
              let ts = iso.date(from:t)?.timeIntervalSince1970 else {return}
        let kind = row["type"] as? String ?? "", event = p["type"] as? String ?? ""
        if kind=="session_meta" {
            if let id = p["id"] as? String, UUID(uuidString: id) != nil {
                reading.thread = id.lowercased()
            }
            reading.folder = ((p["cwd"] as? String ?? "") as NSString).lastPathComponent
            reading.desktop = p["originator"] as? String == "Codex Desktop" && p["source"] is String
        }
        if kind=="turn_context" {
            reading.effort = p["effort"] as? String ?? ""
            if let m = p["model"] as? String {reading.model = m}
            if collectPerformance, let turn = p["turn_id"] as? String {
                let mode = SpeedMode(tier: (p["service_tier"] ?? p["serviceTier"]) as? String)
                turnConfigurations[turn.lowercased()] = (reading.effort, mode)
            }
        }
        if kind=="response_item" {
            if event.hasSuffix("call_output") {start = ts;clearRequest()}
            else if event.hasSuffix("_call") {tool = true}
            return
        }
        if kind == "event_msg" {
            switch event {
            case "item_completed":
                if let item = p["item"] as? Obj, item["type"] as? String == "AgentMessage" {
                    let a = int(p,"started_at_ms"), b = int(p,"completed_at_ms")
                    if a>0 && b>a && Double(a)/1000 >= start-0.05 {
                        intervals.append((a,b))
                    } else {invalid = true}
                }
            case "task_started":
                clearRequest()
                start = ts; reading.active = true; reading.stamp = ts; reading.turnStart = ts; reading.turnOutput = 0
                if int(p,"model_context_window")>0 {reading.limit = int(p,"model_context_window")}
            case "turn_aborted","task_complete":
                reading.active = false; reading.stamp = ts; start = 0
                if event == "task_complete" {reading.ttft = p["time_to_first_token_ms"] as? Int}
            case "token_count":
                if let limits = p["rate_limits"] as? Obj, (limits["limit_id"] as? String ?? "codex")=="codex" {
                    let values:[(Int,Double,Int)] = ["primary","secondary"].compactMap{key in
                        guard let w = limits[key] as? Obj,let used = w["used_percent"] as? Double else{return nil}
                        return (int(w,"window_minutes"),used,int(w,"resets_at"))
                    }
                    if !values.isEmpty {quota = values;quotaStamp = ts}
                }
                if let info = p["info"] as? Obj {
                    if int(info,"model_context_window")>0 {reading.limit = int(info,"model_context_window")}
                    if let u = info["last_token_usage"] as? Obj {reading.context = int(u,"total_tokens")}
                }
            default:break
            }
        }
        guard kind == "token_usage_record",let u = p["usage"] as? Obj else {return}
        if let turn = p["turn_token_usage"] as? Obj {
            reading.turnOutput = int(turn,"output_tokens")
        } else {reading.turnOutput += int(u,"output_tokens")}
        let total = p["thread_token_usage"] as? Obj ?? u
        reading.input = int(total,"input_tokens");reading.output = int(total,"output_tokens")
        reading.cached = int(total,"cached_input_tokens");reading.context = int(u,"total_tokens")
        reading.model = p["model"] as? String ?? "Codex"
        reading.stamp = ts
        defer {clearRequest()}
        let elapsed = ts-start
        if start>0 && elapsed>0.05 && int(u,"output_tokens")>0 {
            let output = int(u,"output_tokens"), text = output-int(u,"reasoning_output_tokens")
            let duration = textSeconds()
            var sample = Sample(time: ts, tokens: output, seconds: elapsed, model: reading.group)
            if collectPerformance, let model = p["model"] as? String, !model.isEmpty,
               let thread = p["thread_id"] as? String, let turn = (p["turn_id"] as? String)?.lowercased() {
                let config = turnConfigurations[turn]
                let requestMode = SpeedMode(tier: (p["service_tier"] ?? p["serviceTier"]) as? String)
                sample.request = RequestIdentity(response: p["response_id"] as? String ?? "",
                    thread: thread.lowercased(), turn: turn, rootTurn: (p["root_turn_id"] as? String)?.lowercased(),
                    model: model, effort: config?.effort ?? "", mode: requestMode == .unknown ? (config?.mode ?? .unknown) : requestMode)
            }
            reading.samples.append(sample)
            if !invalid && !tool && text>0 && duration>=0.5 && duration<=elapsed+0.1 && Double(text)/duration<500 {
                reading.body.append(Sample(time:ts,tokens:text,seconds:duration,model:reading.group))
                if let a = intervals.first?.0 {reading.firstVisible = max(0,a-Int(start*1000))}
            }
            reading.speeds.append(Double(int(u,"output_tokens"))/elapsed)
            reading.speeds = Array(reading.speeds.suffix(24));reading.measured = ts
        }
        start = ts
        if ts >= midnight {
            let id = p["response_id"] as? String ?? t+String(reading.input)
            records[id] = int(u,"total_tokens")
        }
    }
    func read(_ url:URL,midnight:Double) throws {
        let file = try FileHandle(forReadingFrom:url);defer{try? file.close()}
        try file.seek(toOffset:offset)
        var tail = Data()
        var searched = 0
        while let bytes = try file.read(upToCount:262144),!bytes.isEmpty {
            tail.append(bytes)
            while let end = tail.dropFirst(searched).firstIndex(of:10) {
                searched = 0
                consume(tail[..<end],midnight:midnight)
                offset += UInt64(end-tail.startIndex+1)
                tail = tail[(end+1)...]
            }
            searched = tail.count
        }
    }
}
struct WeeklyAllowance {
    let remaining: Double
    let resetsAt: Date
    let observedAt: Date
    let isLive: Bool

    init(remaining: Double, resetsAt: Date, observedAt: Date, isLive: Bool = false) {
        self.remaining = remaining
        self.resetsAt = resetsAt
        self.observedAt = observedAt
        self.isLive = isLive
    }

    func isStale(now: Date) -> Bool {
        now.timeIntervalSince(observedAt) > (isLive ? 90 : 30 * 60)
    }

    func dailyEstimate(forecast: ResetForecast?, now: Date) -> (percent: Double, deadline: Date, label: String, delayed: Bool)? {
        guard resetsAt > now else { return nil }
        let reset: (date: Date, label: String, delayed: Bool)
        if let forecast, !forecast.isDelayed(now: now), let predicted = forecast.upcomingReset(now: now), predicted.date < resetsAt {
            reset = (predicted.date, predicted.label, false)
        } else {
            reset = (resetsAt, "账号正常重置", false)
        }

        let days = reset.date.timeIntervalSince(now) / 86400
        return (remaining / max(1, days), reset.date, reset.label, reset.delayed)
    }
}

struct PulseSnapshot {
    static let cardLimit = 6

    var conversations: [Reading] = []
    var active: [Reading] = []
    var limits: [String] = []
    var weeklyAllowance: WeeklyAllowance?
    var daily = 0, count = 0, errors = 0

    func rates(now: Double = Date().timeIntervalSince1970) -> [Double] {
        active.compactMap { activeRate($0, now: now) }
    }

    func menuTitle(now: Double = Date().timeIntervalSince1970) -> String {
        if active.isEmpty { return "0 token/s" }
        let samples = rates(now: now)
        return samples.isEmpty ? "" : String(format: "%.1f token/s", samples.reduce(0, +))
    }
}

struct ThreadTitleIndex {
    private struct Entry: Decodable {
        let id: String
        let thread_name: String
        let updated_at: String
    }

    private var modified: Date?
    private var size: Int?
    private var titles: [String: Entry] = [:]

    mutating func refresh(from url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let observedDate = values.contentModificationDate,
              let observedSize = values.fileSize,
              observedDate != modified || observedSize != size,
              let data = try? Data(contentsOf: url) else { return }

        let decoder = JSONDecoder()
        var newest: [String: Entry] = [:]
        for line in data.split(separator: 10) {
            guard let entry = try? decoder.decode(Entry.self, from: line) else { continue }
            let id = entry.id.lowercased()
            if let previous = newest[id], previous.updated_at > entry.updated_at { continue }
            newest[id] = entry
        }
        titles = newest
        modified = observedDate
        size = observedSize
    }

    subscript(id: String) -> String {
        titles[id.lowercased()]?.thread_name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

final class Scanner {
    private struct Candidate {
        let url: URL
        let modified: Double
        let size: UInt64
        let archived: Bool
    }

    private var streams: [String: DesktopStream] = [:]
    private lazy var vocabulary = Vocabulary()
    private var logs: [URL: Log] = [:]
    private var titles = ThreadTitleIndex()
    private var day = 0.0
    private let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")

    func scan(listen: Bool = false) -> PulseSnapshot {
        let now = Date()
        let midnight = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        if day != midnight { logs.removeAll(); day = midnight }

        titles.refresh(from: base.appendingPathComponent("session_index.jsonl"))
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        var candidates: [Candidate] = []
        var result = PulseSnapshot()
        for dir in ["sessions", "archived_sessions"] {
            let root = base.appendingPathComponent(dir)
            guard fm.fileExists(atPath: root.path),
                  let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                            options: [.skipsHiddenFiles], errorHandler: { _, _ in
                      result.errors += 1
                      return true
                  }) else { continue }
            for case let url as URL in files where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                candidates.append(Candidate(url: url, modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                            size: UInt64(values.fileSize ?? 0), archived: dir == "archived_sessions"))
            }
        }

        var used = Set<URL>()
        var daily: [String: Int] = [:]
        var sessions: [String: Reading] = [:]
        var desktopCount = 0
        let activeSince = now.timeIntervalSince1970 - 30 * 60
        for candidate in candidates.sorted(by: { $0.modified > $1.modified }) {
            if candidate.modified < min(day, activeSince), desktopCount >= PulseSnapshot.cardLimit { break }
            let url = candidate.url
            used.insert(url)
            let oldLog = logs[url]
            let log = oldLog.flatMap { $0.offset <= candidate.size ? $0 : nil } ?? Log()
            if log.reading.thread.isEmpty {
                log.reading.thread = String(url.deletingPathExtension().lastPathComponent.suffix(36))
            }
            logs[url] = log
            if log.offset < candidate.size {
                do { try log.read(url, midnight: day) }
                catch { result.errors += 1 }
            }
            daily.merge(log.records) { first, _ in first }
            var reading = log.reading
            guard reading.stamp > 0, sessions[reading.thread] == nil else { continue }
            reading.title = titles[reading.thread]
            reading.active = reading.active && !candidate.archived && candidate.modified >= activeSince
            sessions[reading.thread] = reading
            if reading.desktop { desktopCount += 1 }
        }
        logs = logs.filter { used.contains($0.key) }

        if let latest = logs.values.filter({ !$0.quota.isEmpty }).max(by: { $0.quotaStamp < $1.quotaStamp }) {
            if let (_, used, reset) = latest.quota.first(where: { $0.0 == 10080 && (0...100).contains($0.1) }),
               Double(reset) > latest.quotaStamp {
                result.weeklyAllowance = WeeklyAllowance(remaining: 100 - used, resetsAt: Date(timeIntervalSince1970: Double(reset)), observedAt: Date(timeIntervalSince1970: latest.quotaStamp))
            }
            result.limits = latest.quota.compactMap { minutes, percent, reset in
                let date = Date(timeIntervalSince1970: Double(reset))
                guard date > now, minutes > 0 else { return nil }
                let span = minutes % 1440 == 0 ? "\(minutes / 1440) 天" : "\(minutes / 60) 小时"
                let remaining = String(format: "%.0f%%", max(0, 100 - percent))
                return "\(span)剩余 \(remaining) · \(date.formatted(.dateTime.month(.twoDigits).day().hour().minute())) 重置"
            }
        }

        if listen {
            let activeDesktop = Set(sessions.values.filter { $0.active && $0.desktop }.map(\.thread))
            for id in Array(streams.keys) where !activeDesktop.contains(id) {
                streams.removeValue(forKey: id)?.watch("")
            }
            for id in activeDesktop {
                let stream = streams[id] ?? DesktopStream(vocabulary: vocabulary)
                streams[id] = stream
                stream.watch(id)
                let (connected, live) = stream.value(id)
                sessions[id]?.connected = connected
                sessions[id]?.live = live
            }
        }
        let sorted = sessions.values.sorted {
            if $0.stamp == $1.stamp { return $0.thread < $1.thread }
            return $0.stamp > $1.stamp
        }
        result.active = sorted.filter(\.active)
        let desktop = sorted.filter(\.desktop)
        result.conversations = Array((desktop.isEmpty ? sorted : desktop).prefix(PulseSnapshot.cardLimit))
        result.daily = daily.values.reduce(0, +)
        result.count = daily.count
        return result
    }
}

func activeRate(_ r: Reading, now: Double = Date().timeIntervalSince1970) -> Double? {
    guard r.active else { return nil }
    if let live = r.live { return live }
    guard r.measured > r.turnStart, now - r.measured < 6 else { return nil }
    return r.speeds.last
}

func rate(_ r: Reading) -> String {
    (r.live ?? r.speeds.last).map { String(format: "%.1f", $0) } ?? "—"
}

func age(_ stamp:Double)->String {
    if stamp == 0 {return "暂无记录"}
    let n = max(0,Int(Date().timeIntervalSince1970-stamp))
    return n<5 ? "刚刚" : n<60 ? "\(n) 秒前" : n<3600 ? "\(n/60) 分钟前" : "\(n/3600) 小时前"
}
final class State: ObservableObject {
    private(set) var statusRate = StatusRate()
    @Published private(set) var snapshot = PulseSnapshot()

    func update(_ next: PulseSnapshot, now: Double = Date().timeIntervalSince1970) {
        statusRate.update(next, now: now)
        snapshot = next
    }
    @Published var forecast: ResetForecast?
    @Published var forecastUnavailable = false
    @Published var localHistory: LocalHistorySnapshot? { didSet { updateQuotaDays() } }
    @Published private(set) var quotaDays: [DailyQuota]?
    private var liveEnds: [Date: WeeklyQuotaSample] = [:]

    private func updateQuotaDays() {
        guard let history = localHistory, let latest = history.latestQuota else {
            quotaDays = localHistory == nil ? nil : []
            return
        }
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -QuotaHistory.dayCount, to: calendar.startOfDay(for: Date()))!
        liveEnds = liveEnds.filter { $0.key >= cutoff && $0.value.account == latest.account }
        if let liveWeeklyAllowance, let point = QuotaHistory.liveSample(liveWeeklyAllowance, matching: latest) {
            liveEnds[calendar.startOfDay(for: point.time)] = point
        }
        quotaDays = QuotaHistory.days(history.samples + liveEnds.values)
    }
    @Published private var liveWeeklyAllowance: WeeklyAllowance?

    private var readingLiveQuota = false
    private var nextLiveQuotaRead = Date.distantPast
    private let liveQuotaQueue = DispatchQueue(label: "pulse.live-quota", qos: .utility)

    var currentWeeklyAllowance: WeeklyAllowance? {
        let now = Date()
        if let liveWeeklyAllowance, liveWeeklyAllowance.resetsAt > now, !liveWeeklyAllowance.isStale(now: now) {
            return liveWeeklyAllowance
        }
        let historyAllowance = localHistory?.latestQuota.map { sample in
            WeeklyAllowance(remaining: 100 - sample.used,
                            resetsAt: Date(timeIntervalSince1970: Double(sample.reset)),
                            observedAt: sample.time)
        }
        let candidates = [liveWeeklyAllowance, snapshot.weeklyAllowance, historyAllowance].compactMap { $0 }
        // Select the newest observation before checking its reset date to avoid reviving an older cycle.
        guard let latest = candidates.max(by: { $0.observedAt < $1.observedAt }), latest.resetsAt > now else { return nil }
        return latest
    }

    @MainActor func refreshLiveQuota() {
        guard !readingLiveQuota, Date() >= nextLiveQuotaRead else { return }
        readingLiveQuota = true
        let executables = LiveQuota.installedExecutables()
        let receive: @MainActor @Sendable (WeeklyAllowance?) -> Void = { [weak self] allowance in
            guard let self else { return }
            if let allowance { self.liveWeeklyAllowance = allowance; self.updateQuotaDays() }
            self.nextLiveQuotaRead = Date().addingTimeInterval(30)
            self.readingLiveQuota = false
        }
        liveQuotaQueue.async {
            let allowance = LiveQuota.read(executables: executables)
            DispatchQueue.main.async { receive(allowance) }
        }
    }

    var forecastLines: [String] {
        guard let forecast else { return [forecastUnavailable ? "暂时无法获取预测" : "正在获取预测…"] }
        var lines = forecast.lines(includeOdds: false)
        if forecastUnavailable { lines.append("刷新失败 · 显示上次获取的预测") }
        return lines
    }

    private var forecastTask: Task<Void, Never>?
    private var nextForecastCheck = Date.distantPast

    @MainActor func refreshForecast() {
        guard forecastTask == nil, Date() >= nextForecastCheck else { return }
        forecastTask = Task {
            defer { forecastTask = nil }
            do {
                forecast = try await ResetForecast.fetch()
                forecastUnavailable = false
                nextForecastCheck = Date().addingTimeInterval(300)
            } catch {
                forecastUnavailable = true
                nextForecastCheck = Date().addingTimeInterval(60)
            }
        }
    }
}
final class Delegate:NSObject,NSApplicationDelegate {
    let scanner = Scanner(), state = State(), pop = NSPopover()
    let queue = DispatchQueue(label:"pulse.scan",qos:.utility)
    private var readout: StatusReadout?
    private let history = QuotaHistory()
    private var nextModeRead = Date.distantPast
    private let historyQueue = DispatchQueue(label: "pulse.quota-history", qos: .utility)
    private var nextHistoryRead = Date.distantPast
    private var readingHistory = false
    var status:NSStatusItem!, busy = false
    func applicationDidFinishLaunching(_ notification:Notification){
        status = NSStatusBar.system.statusItem(withLength: StatusReadout.width)
        if let b = status.button {
            b.target = self
            b.action = #selector(toggle)
            let display = StatusReadout(button: b)
            display.show(state.statusRate)
            readout = display
        }
        pop.behavior = .transient
        let controller = NSHostingController(rootView:Panel(state:state))
        controller.sizingOptions = [.preferredContentSize]
        pop.contentViewController = controller
        refresh()
        let timer = Timer(timeInterval:1,repeats:true){[weak self] _ in self?.refresh()}
        timer.tolerance = 0.1; RunLoop.main.add(timer,forMode:.common)
    }
    @objc func toggle(){
        if pop.isShown {pop.performClose(nil)}
        else if let b = status.button {refresh();pop.show(relativeTo:b.bounds,of:b,preferredEdge:.minY)}
    }
    func refresh(){
        guard !busy else{return}
        busy = true
        queue.async {
            let snapshot = self.scanner.scan(listen: true)
            DispatchQueue.main.async {
                self.busy = false; self.state.update(snapshot)
                if self.pop.isShown {
                    self.state.refreshForecast()
                    self.state.refreshLiveQuota()
                    self.refreshQuotaHistory()
                } else if Date() >= self.nextModeRead && !self.readingHistory {
                    self.nextModeRead = Date().addingTimeInterval(900)
                    self.historyQueue.async { _ = TurnSpeedModes.read(from: QuotaHistory.modeDatabase) }
                }
                self.readout?.show(self.state.statusRate)
            }
        }
    }
    @MainActor private func refreshQuotaHistory() {
        guard !readingHistory, Date() >= nextHistoryRead else { return }
        readingHistory = true
        let receive: @MainActor @Sendable (LocalHistorySnapshot) -> Void = { [weak self] snapshot in
            guard let self else { return }
            self.state.localHistory = snapshot
            self.readingHistory = false
            self.nextHistoryRead = Date().addingTimeInterval(60)
        }
        historyQueue.async { [history] in
            let snapshot = history.scan()
            DispatchQueue.main.async { receive(snapshot) }
        }
    }

}
@inline(never)
private func checkWaitingRate() {
    var first = Reading()
    first.active = true
    first.thread = "one"
    first.measured = 10
    first.speeds = [20]
    var second = Reading()
    second.active = true
    second.thread = "two"
    second.measured = 14
    second.speeds = [25]
    var changed = PulseSnapshot(active: [first])
    let displayState = State()
    displayState.update(changed, now: first.measured)
    changed.active.append(second)
    displayState.update(changed, now: second.measured + 7)
    precondition(displayState.statusRate.number == "20.0" && displayState.statusRate.waiting)
    displayState.update(PulseSnapshot(active: [second]), now: second.measured + 8)
    precondition(displayState.statusRate.number == "0" && displayState.statusRate.waiting)
    displayState.update(PulseSnapshot())
    precondition(displayState.statusRate.number == "0")
}

func checkQuotaBoundaries() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    let reset = 7 * 86400 + 3600
    func point(_ time: Int, _ used: Double, _ account: String = "a") -> WeeklyQuotaSample {
        WeeklyQuotaSample(account: account, time: Date(timeIntervalSince1970: Double(time)), reset: reset, used: used)
    }
    let samples = [point(4000, 4), point(60000, 10), point(65000, 80, "b"), point(120000, 36)]
    let now = Date(timeIntervalSince1970: 130000)
    precondition(QuotaHistory.days(samples, now: now, calendar: cal).map(\.increase) == [26, 10])
    let live = WeeklyAllowance(remaining: 62, resetsAt: Date(timeIntervalSince1970: Double(reset)), observedAt: now, isLive: true)
    let end = QuotaHistory.liveSample(live, matching: samples.last!)!
    precondition(QuotaHistory.days(samples + [end], now: now, calendar: cal).first?.increase == 28)
    precondition(QuotaHistory.liveSample(live, matching: end) == nil)
    let old = WeeklyQuotaSample(account: "a", time: Date(timeIntervalSince1970: 2000), reset: 3600, used: 90)
    precondition(QuotaHistory.liveSample(live, matching: old) == nil)
    precondition(QuotaHistory.days([old] + samples, now: now, calendar: cal).last?.increase == 10)
}

@inline(never)
func runChecks() {
    checkQuotaBoundaries()
    let test = Log()
    func feed(_ kind:String,_ second:Int) {
        let row:Obj = ["timestamp":String(format:"2026-12-17T01:49:%02d.000Z",second),
                       "type":kind=="usage" ? "token_usage_record":"event_msg",
                       "payload":["type":kind,"usage":["output_tokens":100]] as Obj]
        test.consume(try! JSONSerialization.data(withJSONObject:row),midnight:0)
    }
    feed("task_started",10);feed("usage",15)
    let first = test.reading
    precondition(PulseSnapshot(active: [first]).menuTitle(now: first.measured) == "20.0 token/s")
    feed("usage",19)
    let second = test.reading
    var both = PulseSnapshot(active: [first, second])
    precondition(both.menuTitle(now: second.measured) == "45.0 token/s")
    precondition(both.menuTitle(now: second.measured + 3) == "25.0 token/s")
    precondition(both.menuTitle(now: second.measured + 6) == "")
    var statusReading = StatusRate()
    statusReading.update(both, now: second.measured)
    precondition(statusReading.number == "45.0" && statusReading.updating && !statusReading.waiting)
    statusReading.update(both, now: second.measured + 6)
    precondition(statusReading.number == "45.0" && statusReading.updating && statusReading.waiting)
    statusReading.update(PulseSnapshot())
    precondition(statusReading.number == "0" && !statusReading.updating)
    checkWaitingRate()
    feed("task_complete",20)
    precondition(activeRate(test.reading) == nil)
    both.active.removeAll()
    precondition(both.menuTitle() == "0 token/s")
    feed("task_started",21)
    precondition(PulseSnapshot(active: [test.reading]).menuTitle() == "")
    feed("turn_aborted",22)
    precondition(activeRate(test.reading) == nil)
    let table = Vocabulary()
    precondition(table.rank.count==199998 && table.count("hello world")==2)
    var window = TextWindow()
    _ = window.observe("a","Hello",1,table)
    _ = window.observe("a","Hello there",1.5,table)
    let v = window.observe("a","Hello there world",2,table)
    precondition(v==2)
    test.intervals = [(1000,2000),(1500,3300),(4600,4800)]
    precondition(test.textSeconds()==2.5)
    precondition(average([Sample(time:0,tokens:200,seconds:4,model:"a"),Sample(time:0,tokens:600,seconds:20,model:"a")])=="33.3 token/s")
    let filtered = Log()
    func event(_ type:String,_ p:Obj,_ second:Int){
        let row:Obj = ["timestamp":String(format:"2026-12-17T01:49:%02d.000Z",second),"type":type,"payload":p]
        filtered.consume(try! JSONSerialization.data(withJSONObject:row),midnight:0)
    }
    event("event_msg",["type":"task_started"],10)
    let base = Int(filtered.reading.stamp*1000)
    let usage:Obj = ["usage":["output_tokens":100,"reasoning_output_tokens":20],"model":"test"]
    for i in 0...1 {
        let b = base+4000*i
        event("event_msg",["type":"item_completed","item":["type":"AgentMessage"],"started_at_ms":b+1000,"completed_at_ms":b+3000],13+i*4)
        if i==1 {event("response_item",["type":"custom_tool_call"],17)}
        event("token_usage_record",usage,14+4*i)
    }
    precondition(filtered.reading.body5.count==1 && average(filtered.reading.body5)=="40.0 token/s")
    let reordered = Log()
    let padding = String(repeating:"x",count:512)
    let row = Data(("{\"padding\":\""+padding+"\",\"timestamp\":\"2026-12-17T01:49:10.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}").utf8)
    reordered.consume(row,midnight:0)
    precondition(reordered.reading.active)
    let threadMeta: Obj = ["type": "session_meta", "timestamp": "2026-12-17T01:49:10.000Z",
                           "payload": ["id": "00112233-4455-6677-8899-AABBCCDDEEFF"]]
    reordered.consume(try! JSONSerialization.data(withJSONObject: threadMeta), midnight: 0)
    precondition(reordered.reading.thread == "00112233-4455-6677-8899-aabbccddeeff")

    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0)!
    let dayStart = utc.startOfDay(for: Date(timeIntervalSince1970: 1797590000))
    func quota(_ offset: TimeInterval, _ used: Double, resetShift: Int = 0) -> WeeklyQuotaSample {
        WeeklyQuotaSample(account: "test", time: dayStart.addingTimeInterval(offset),
                          reset: Int(dayStart.timeIntervalSince1970) + 600000 + resetShift, used: used)
    }
    let end = dayStart.addingTimeInterval(86000)
    let samples = [quota(-90000, 10), quota(-89900, 20), quota(60, 30), quota(120, 38, resetShift: 2)]
    let dates = QuotaHistory.days(samples, now: end, calendar: utc)
    precondition(dates.map(\.increase) == [8, nil, 10])
    precondition(QuotaHistory.days([quota(-20 * 86400, 1)], now: end, calendar: utc).count == 14)
    let flatDay = QuotaHistory.days([quota(60, 42), quota(120, 42)], now: end, calendar: utc)
    precondition(flatDay.first?.increase == 0)
    let correctedSamples = samples + [quota(180, 25), quota(240, 39)]
    let correctedDay = QuotaHistory.days(correctedSamples, now: end, calendar: utc).first
    precondition(correctedDay?.increase == 9 && correctedDay?.note.contains("回落") == true)
    let reset = quota(180, 2, resetShift: 3600)
    precondition(QuotaHistory.days(samples + [reset], now: end, calendar: utc).first?.increase == nil)
    let allowanceNow = Date(timeIntervalSince1970: 1797590000)
    let allowance = WeeklyAllowance(remaining: 60, resetsAt: allowanceNow.addingTimeInterval(3 * 86400), observedAt: allowanceNow)
    let forecastWindow = ResetForecast.Window(active: true, kind: "official",
        expectedAt: allowanceNow.addingTimeInterval(36 * 3600), expectedEndAt: allowanceNow.addingTimeInterval(40 * 3600),
        expectedPrecision: "range", isOverduePending: false)
    let allowanceForecast = ResetForecast(schemaVersion: "public-v1", checkedAt: allowanceNow,
        dataHealth: .init(stale: false),
        viewModel: .init(probability24h: nil, probability48h: nil, activeWindow: forecastWindow, regularResetForecast: nil))
    precondition(allowance.dailyEstimate(forecast: allowanceForecast, now: allowanceNow)?.percent == 40)
    precondition(allowance.dailyEstimate(forecast: allowanceForecast, now: allowanceNow.addingTimeInterval(1801))?.deadline == allowance.resetsAt)
    let staleAllowance = WeeklyAllowance(remaining: 54, resetsAt: allowanceNow.addingTimeInterval(3 * 86400),
                                        observedAt: allowanceNow.addingTimeInterval(-86400))
    precondition(staleAllowance.observedAt < allowanceNow)
    precondition(allowance.dailyEstimate(forecast: nil, now: allowanceNow)?.percent == 20)
    let earlierNormal = WeeklyAllowance(remaining: 60, resetsAt: allowanceNow.addingTimeInterval(12 * 3600), observedAt: allowanceNow)
    precondition(earlierNormal.dailyEstimate(forecast: allowanceForecast, now: allowanceNow)?.label == "账号正常重置")
    precondition(earlierNormal.dailyEstimate(forecast: allowanceForecast, now: allowanceNow)?.percent == 60)
    precondition(earlierNormal.dailyEstimate(forecast: allowanceForecast, now: earlierNormal.resetsAt) == nil)
    func requestSample(_ id: String, _ turn: String, _ effort: String, _ tokens: Int, _ seconds: Double,
                       time: Double = 1) -> Sample {
        Sample(time: time, tokens: tokens, seconds: seconds, model: "test", request: .init(
            response: id, thread: "thread", turn: turn, rootTurn: nil, model: "test", effort: effort, mode: .unknown))
    }
    let firstRequest = requestSample("a", "fast", "high", 100, 2)
    let groups = ModelPerformance.summarize([firstRequest, firstRequest,
        requestSample("b", "fast", "high", 900, 3), requestSample("c", "fast", "medium", 200, 4),
        requestSample("d", "standard", "high", 150, 5), requestSample("e", "unknown", "high", 500, 2),
        requestSample("old", "fast", "high", 5000, 20, time: -700000)],
        modes: [.init(thread: "thread", turn: "fast"): .fast, .init(thread: "thread", turn: "standard"): .standard],
        now: Date(timeIntervalSince1970: 2))
    precondition(groups.count == 4 && groups.first?.count == 2 && groups.first?.tokens == 1000 && groups.first?.seconds == 5,
                 "model mode grouping: expected separate fast, unknown, and standard groups")
    precondition(groups.first?.usageShare == 1000.0 / 1850.0)
    precondition(groups.map(\.tokens) == [1000, 500, 200, 150], "model mode grouping: unexpected token sorting")
    precondition(groups[1].id.mode == .unknown && groups[1].tokens == 500, "model mode grouping: missing unknown group")
    precondition(groups[2].id.mode == .fast && groups[3].id.mode == .standard, "model mode grouping: medium Fast or high standard misclassified")
    precondition(SpeedMode(tier: "priority") == .fast && SpeedMode(tier: "default") == .standard,
                 "service tier mapping: priority/default mismatch")
    precondition(SpeedMode(tier: nil) == .unknown && SpeedMode(tier: "unrecognized") == .unknown, "service tier mapping: unknown tier was classified")
    let key = TurnSpeedModes.Key(thread: "thread", turn: "fast")
    let saved = [key: TurnSpeedModes.Entry(mode: .fast, timestamp: 1)]
    precondition(TurnSpeedModes.merged(saved, [:], now: 100) == saved)
    precondition(TurnSpeedModes.merged(saved, [:], now: 700000).isEmpty)
    precondition(TurnSpeedModes.merged(saved, [key: .init(mode: .standard, timestamp: 2)], now: 3)[key]?.mode == .unknown)
    print("Menu, tokenizer, interval, weighted average and quota history tests passed")
    if CommandLine.arguments.contains("--synthetic-only") { exit(0) }
    let history = QuotaHistory().scan()
    print("quota days", QuotaHistory.days(history.samples).count, "model groups", history.models.count,
          "fast groups", history.models.filter { $0.id.mode == .fast }.count,
          "standard groups", history.models.filter { $0.id.mode == .standard }.count)
    let scanner = Scanner()
    for _ in 0..<2 {
        let snapshot = scanner.scan()
        precondition(Set(snapshot.conversations.map(\.thread)).count == snapshot.conversations.count)
        print("conversations", snapshot.conversations.count, "named", snapshot.conversations.filter { !$0.title.isEmpty }.count, "active", snapshot.active.count,
              "requests", snapshot.count, "limits", snapshot.limits.count, "errors", snapshot.errors)
    }
    exit(0)
}
if CommandLine.arguments.contains("--check") { runChecks() }
if CommandLine.arguments.contains("--animation-check") {
    let _ = NSApplication.shared
    let item = NSStatusBar.system.statusItem(withLength: StatusReadout.width)
    let button = item.button!
    let display = StatusReadout(button: button)
    var state = StatusRate()
    display.show(state)
    let initialSize = button.image?.size
    let initialWidth = item.length

    let now = Date().timeIntervalSince1970
    var thread = Reading()
    thread.active = true
    thread.live = 173.2
    state.update(PulseSnapshot(active: [thread]), now: now)
    display.show(state)
    precondition(button.image?.size == initialSize && item.length == initialWidth)
    precondition(display.isShimmering == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    thread.live = nil
    state.update(PulseSnapshot(active: [thread]), now: now)
    display.show(state)
    precondition(button.image?.size == initialSize && state.number == "173.2")

    state.update(PulseSnapshot())
    display.show(state)
    precondition(button.image?.size == initialSize && item.length == initialWidth && !display.isShimmering)
    NSStatusBar.system.removeStatusItem(item)
    print("Fixed-width readout, shimmer, and reset passed")
    exit(0)
}
// Hold the lock for the GUI process lifetime. Diagnostic commands run independently.
let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent("com.github.Miical.codex-pulse.lock")
let instanceFD = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
if instanceFD >= 0 && flock(instanceFD, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK {
    exit(0)
}
let app = NSApplication.shared
let delegate = Delegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
