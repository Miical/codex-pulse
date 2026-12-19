import SwiftUI
import AppKit

typealias Obj = [String:Any]
func int(_ obj:Obj,_ key:String)->Int { obj[key] as? Int ?? 0 }
struct Sample {
    var time:Double, tokens:Int, seconds:Double, model:String
}
func average(_ samples:[Sample])->String {
    let seconds = samples.reduce(0){$0+$1.seconds}
    return seconds>0 ? String(format:"%.1f token/s",Double(samples.reduce(0){$0+$1.tokens})/seconds):"—"
}
struct Reading {
    var choices:[String] = [], folders:[String:String] = [:], folder = ""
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
    var daily = 0, count = 0, errors = 0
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
    init(){ iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds] }
    func consume(_ line:Data, midnight:Double) {
        guard let row = try? JSONSerialization.jsonObject(with:line) as? Obj,
              let p = row["payload"] as? Obj,let t = row["timestamp"] as? String,
              let ts = iso.date(from:t)?.timeIntervalSince1970 else {return}
        let kind = row["type"] as? String ?? "", event = p["type"] as? String ?? ""
        if kind=="session_meta" {
            reading.folder = ((p["cwd"] as? String ?? "") as NSString).lastPathComponent
            reading.desktop = p["originator"] as? String == "Codex Desktop" && p["source"] is String
        }
        if kind=="turn_context" {
            reading.effort = p["effort"] as? String ?? ""
            if let m = p["model"] as? String {reading.model = m}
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
            reading.samples.append(Sample(time:ts,tokens:output,seconds:elapsed,model:reading.group))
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
        while let bytes = try file.read(upToCount:262144),!bytes.isEmpty {
            tail.append(bytes)
            while let end = tail.firstIndex(of:10) {
                consume(tail[..<end],midnight:midnight)
                offset += UInt64(end-tail.startIndex+1)
                tail = tail[(end+1)...]
            }
        }
    }
}
final class Scanner {
    let stream = DesktopStream()
    var logs:[URL:Log] = [:], day = 0.0
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    func scan(pin:String = "",listen:Bool = false)->Reading {
        let midnight = Calendar.current.startOfDay(for:Date()).timeIntervalSince1970
        if day != midnight {logs.removeAll();day = midnight}
        let fm = FileManager.default
        var candidates:[(URL,Double,Int)] = [], errors = 0
        for dir in ["sessions","archived_sessions"] {
            let root = base.appendingPathComponent(dir)
            if !fm.fileExists(atPath:root.path) {continue}
            let keys:[URLResourceKey] = [.contentModificationDateKey,.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]
            guard let files = fm.enumerator(at:root,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles],errorHandler:{_,_ in errors += 1;return true}) else {continue}
            for case let url as URL in files where url.pathExtension=="jsonl" {
                guard let v = try? url.resourceValues(forKeys:Set(keys)),v.isRegularFile==true,v.isSymbolicLink != true else {continue}
                candidates.append((url,v.contentModificationDate?.timeIntervalSince1970 ?? 0,v.fileSize ?? 0))
            }
        }
        var used = Set<URL>(), daily:[String:Int] = [:], result = Reading()
        for (url,date,size) in candidates.sorted(by:{$0.1>$1.1}) {
            if date<day && result.stamp>0 && pin.isEmpty {break}
            if date<day && !pin.isEmpty && !url.lastPathComponent.contains(pin) && result.stamp>0 {continue}
            used.insert(url)
            let log = (logs[url]?.offset ?? 0)>UInt64(size) ? Log() : logs[url] ?? Log()
            log.reading.thread = String(url.deletingPathExtension().lastPathComponent.suffix(36))
            logs[url] = log
            if log.offset<UInt64(size) {do{try log.read(url,midnight:day)}catch{errors += 1}}
            let r = log.reading
            let preferred = r.desktop && !result.desktop || r.desktop==result.desktop && r.stamp>result.stamp
            if r.thread==pin || ((pin.isEmpty || result.thread != pin) && preferred && r.stamp>0) {result = r}
            daily.merge(log.records){a,_ in a}
        }
        logs = logs.filter{used.contains($0.key)}
        for log in logs.values.sorted(by:{$0.reading.stamp>$1.reading.stamp}) {
            let v = log.reading
            guard v.desktop && v.stamp>0 && result.folders[v.thread]==nil else {continue}
            result.choices.append(v.thread)
            result.folders[v.thread] = String(v.folder.prefix(20))+" · "+String(v.thread.suffix(6))
        }
        if let q = logs.values.max(by:{$0.quotaStamp<$1.quotaStamp}) {
            result.limits = q.quota.compactMap{minutes,percent,reset in
                let date = Date(timeIntervalSince1970:Double(reset))
                guard date>Date(),minutes>0 else{return nil}
                let span = minutes%1440==0 ? "\(minutes/1440) 天" : "\(minutes/60) 小时"
                return span+"剩余 "+String(format:"%.0f%%",max(0,100-percent))+" · "+date.formatted(.dateTime.month(.twoDigits).day().hour().minute())+" 重置"
            }
        }
        if listen {
            stream.watch(result.active ? result.thread : "")
            (result.connected,result.live) = stream.value(result.thread)
        }
        result.daily = daily.values.reduce(0,+); result.count = daily.count;result.errors = errors
        return result
    }
}

func rate(_ r:Reading)->String {(r.live ?? r.speeds.last).map{String(format:"%.1f",$0)} ?? "—"}
func waiting(_ r:Reading, now:Double = Date().timeIntervalSince1970)->Bool {
    r.active && r.live == nil && (r.measured <= r.turnStart || now-r.measured >= 6)
}
func menuTitle(_ r:Reading, now:Double = Date().timeIntervalSince1970)->String {
    if waiting(r,now:now) {return ""}
    return r.active ? rate(r)+" token/s" : "0 token/s"
}
func age(_ stamp:Double)->String {
    if stamp == 0 {return "暂无记录"}
    let n = max(0,Int(Date().timeIntervalSince1970-stamp))
    return n<5 ? "刚刚" : n<60 ? "\(n) 秒前" : n<3600 ? "\(n/60) 分钟前" : "\(n/3600) 小时前"
}
final class State: ObservableObject {
    @Published var r = Reading()
    @Published var pin = ""
    @Published var expanded = false
    @Published var forecast: ResetForecast?
    @Published var forecastUnavailable = false

    var forecastLines: [String] {
        guard let forecast else { return [forecastUnavailable ? "暂时无法获取预测" : "正在获取预测…"] }
        var lines = forecast.lines()
        if forecastUnavailable { lines.append("刷新失败 · 显示上次获取的预测") }
        return lines
    }

    private var forecastTask: Task<Void, Never>?
    private var nextForecastCheck = Date.distantPast

    @MainActor func refreshForecast() {
        guard expanded, forecastTask == nil, Date() >= nextForecastCheck else { return }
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
struct Panel: View {
    @ObservedObject var state:State
    @Environment(\.colorScheme) var scheme
    var r:Reading {state.r}
    var ink:Color { scheme == .dark ? .mint : Color(red:0.0,green:0.48,blue:0.43) }
    func metric(_ name:String,_ value:String)->some View {
        HStack {Text(name).foregroundStyle(.secondary);Spacer();Text(value).monospacedDigit().fontWeight(.medium)}
    }
    var graph:some View {
        Canvas {ctx,size in
            let values = r.speeds, peak = max(1,values.max() ?? 1)
            for (i,v) in values.enumerated(){
                let step = size.width/24, h = max(3,(size.height-1)*v/peak)
                let rect = CGRect(x:step*Double(24-values.count+i)+1.5,y:size.height-h,width:step-3,height:h)
                ctx.fill(Path(roundedRect:rect,cornerRadius:3),with:.color(ink.opacity(i==values.count-1 ? 1:0.2+0.45*Double(i)/Double(values.count))))
            }
        }.frame(height:38).help("最近 24 次请求的平均输出速度，右侧为最新记录")
    }
    var body:some View {
        VStack(alignment:.leading,spacing:13){
            HStack(spacing:6){
                Image(systemName:"waveform.path.ecg").foregroundStyle(ink)
                Text("Codex Pulse").font(.headline)
                Spacer()
                Circle().fill(r.active ? ink : Color.secondary.opacity(0.5)).frame(width:6,height:6)
                Text(r.active ? "运行中":"空闲").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment:.leading,spacing:9){
                HStack(alignment:.center){
                    if waiting(r) {
                        ProgressView().controlSize(.small)
                        Text("等待用量更新").foregroundStyle(.secondary)
                    } else {
                        HStack(alignment:.lastTextBaseline,spacing:5){
                            Text(r.active ? rate(r):"0").font(.system(size:35,weight:.semibold,design:.rounded)).monospacedDigit()
                            Text("token/s").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    graph.frame(width:128)
                }.frame(height:44)
                HStack {
                    Text(r.live != nil ? "正文流速（估算）" : r.active && !waiting(r) ? "请求均速（估算）" : "请求均速  "+rate(r)+" token/s")
                    Spacer()
                    Text(r.live != nil ? "实时" : age(r.measured))
                }.font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            VStack(spacing:9){
                metric("正文均速 · 近 "+String(r.body5.count)+" 次",average(r.body5)).help("仅统计有效正文时间，排除含工具调用的请求")
                metric("本轮输出",r.turnOutput.formatted()+" tokens")
                metric("首 Token 延迟",r.ttft.map{String(format:"%.2f 秒",Double($0)/1000)} ?? "—").help("最近已完成轮次")
                metric("上下文",r.limit>0 ? String(format:"%.1f%%",100*Double(r.context)/Double(r.limit)):"—")
                ProgressView(value:min(1,Double(r.context)/Double(max(1,r.limit)))).tint(ink).controlSize(.small)
                metric("今日用量",r.daily.formatted()+" tokens")
            }
            if state.expanded {
                Divider()
                VStack(spacing:7){
                    HStack {
                        Text(state.pin.isEmpty ? "自动跟随" : "固定会话").foregroundStyle(.secondary)
                        Spacer()
                        Menu(r.folders[r.thread] ?? String(r.thread.suffix(6))) {
                            Button("自动跟随最近活动"){state.pin = ""}
                            ForEach(r.choices,id: \.self){id in
                                Button(r.folders[id] ?? id){state.pin = id}
                            }
                        }.frame(maxWidth:193)
                    }
                    metric("数据源",r.connected ? "桌面事件 + 日志":"本地日志")
                    metric("模型",r.model+" "+r.effort)
                    metric("请求均速 · 15 分钟",average(r.recent(15)))
                    metric("请求均速 · 30 分钟",average(r.recent(30)))
                    metric("最近正文起始等待",r.firstVisible.map{String(format:"%.2f 秒",Double($0)/1000)} ?? "—")
                    if r.input>0 {metric("缓存命中率",String(format:"%.1f%%",100*Double(r.cached)/Double(r.input)))}
                    ForEach(r.limits,id: \.self){v in Text(v).font(.caption).foregroundStyle(ink)}
                    VStack(alignment: .leading, spacing: 4) {
                        Link("重置预测 ↗", destination: ResetForecast.source)
                            .foregroundStyle(ink)
                            .help("Codex 重置观测站")
                        ForEach(state.forecastLines, id: \.self) { line in
                            Text(line).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    metric("会话输入",r.input.formatted())
                    metric("缓存命中",r.cached.formatted())
                    metric("会话输出",r.output.formatted())
                    metric("上下文用量",r.context.formatted()+" / "+r.limit.formatted())
                    metric("今日请求",r.count.formatted())
                }.font(.callout)
            }
            Divider()
            HStack(spacing:14){
                Button {
                    state.expanded.toggle()
                    state.refreshForecast()
                } label:{
                    HStack(spacing:4){Text(state.expanded ? "收起":"详情");Image(systemName:state.expanded ? "chevron.up":"chevron.down").font(.system(size:9,weight:.semibold))}
                }
                if r.errors>0 {Text("部分日志无法读取").foregroundStyle(.orange)}
                Spacer()
                Button("说明"){NSWorkspace.shared.open(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("使用说明.txt"))}
                Button("退出"){NSApp.terminate(nil)}
            }.font(.callout).foregroundStyle(.secondary).buttonStyle(.plain)
        }.padding(17).frame(width:322).fixedSize(horizontal:false,vertical:true)
    }
}
final class Spinner {
    private var timer:Timer?
    private var index = 0
    private lazy var frames:[NSImage] = (0..<12).map { phase in
        let image = NSImage(size:NSSize(width:18,height:18),flipped:false){ _ in
            for i in 0..<12 {
                let angle = Double(phase-i)*Double.pi/6
                let x = 9+6*sin(angle), y = 9+6*cos(angle)
                NSColor.black.withAlphaComponent(1-Double(i)*0.078).setFill()
                NSBezierPath(ovalIn:NSRect(x:x-1.1,y:y-1.1,width:2.2,height:2.2)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
    func show(_ title:String, on b:NSStatusBarButton){
        if !title.isEmpty {
            timer?.invalidate();timer = nil
            b.image = nil;b.imagePosition = .noImage;b.title = title
            return
        }
        guard timer == nil else{return}
        b.title = "";b.image = frames[0];b.imagePosition = .imageOnly;index = 0
        let tick = Timer(timeInterval:1.0/12,repeats:true){[weak self,weak b] _ in
            guard let self else{return}
            self.index = (self.index+1)%12
            b?.image = self.frames[self.index]
        }
        RunLoop.main.add(tick,forMode:.common);timer = tick
    }
}
final class Delegate:NSObject,NSApplicationDelegate {
    let scanner = Scanner(), state = State(), pop = NSPopover()
    let queue = DispatchQueue(label:"pulse.scan",qos:.utility)
    let spinner = Spinner()
    var status:NSStatusItem!, busy = false
    func applicationDidFinishLaunching(_ notification:Notification){
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        if let b = status.button {
            b.setAccessibilityLabel("Codex Pulse")
            b.title = "0 token/s";b.target = self;b.action = #selector(toggle)
            b.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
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
        let pin = state.pin
        queue.async {
            let r = self.scanner.scan(pin:pin,listen:true)
            DispatchQueue.main.async {
                self.busy = false;self.state.r = r
                if self.pop.isShown { self.state.refreshForecast() }
                if !pin.isEmpty && pin != r.thread {self.state.pin = ""}
                if let button = self.status.button {self.spinner.show(menuTitle(r),on:button)}
                self.status.button?.toolTip = r.live != nil ? "流式正文估算 · "+rate(r)+" token/s" : (r.active ? "本轮已确认输出 "+r.turnOutput.formatted()+" tok" : "空闲")+" · 请求均速约 "+rate(r)+" token/s · "+age(r.measured)
            }
        }
    }
}
if CommandLine.arguments.contains("--check"){
    let test = Log()
    func feed(_ kind:String,_ second:Int) {
        let row:Obj = ["timestamp":String(format:"2026-12-17T01:49:%02d.000Z",second),
                       "type":kind=="usage" ? "token_usage_record":"event_msg",
                       "payload":["type":kind,"usage":["output_tokens":100]] as Obj]
        test.consume(try! JSONSerialization.data(withJSONObject:row),midnight:0)
    }
    feed("task_started",10);feed("usage",15)
    precondition(menuTitle(test.reading,now:test.reading.measured)=="20.0 token/s")
    feed("usage",19)
    precondition(menuTitle(test.reading,now:test.reading.measured)=="25.0 token/s")
    precondition(menuTitle(test.reading,now:test.reading.measured+6)=="")
    feed("task_complete",20)
    precondition(menuTitle(test.reading)=="0 token/s")
    feed("task_started",21)
    precondition(menuTitle(test.reading)=="")
    feed("turn_aborted",22)
    precondition(menuTitle(test.reading)=="0 token/s")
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
    if CommandLine.arguments.contains("--synthetic-only"){exit(0)}
    print("Menu, tokenizer, interval and weighted average tests passed")
    let scanner = Scanner()
    var pinned = ""
    for _ in 0..<2 {
        let r = scanner.scan(pin:pinned)
        if !pinned.isEmpty {precondition(pinned==r.thread)}
        pinned = r.thread
        print("body",r.body5.count,average(r.body5),"15min",average(r.recent(15)),"limits",r.limits.count);print(menuTitle(r),"confirmed",r.turnOutput,"requests",r.count,"daily",r.daily,"input",r.input,"output",r.output,"context",r.context,"limit",r.limit,"ttft",r.ttft ?? -1,"rate",rate(r),"errors",r.errors)
    }
    exit(0)
}
if CommandLine.arguments.contains("--animation-check"){
    let _ = NSApplication.shared
    let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    let b = item.button!
    let spinner = Spinner()
    spinner.show("",on:b)
    let first = b.image
    RunLoop.main.run(until:Date().addingTimeInterval(0.32))
    precondition(first != nil && b.image !== first && b.title.isEmpty)
    spinner.show("20.0 token/s",on:b)
    RunLoop.main.run(until:Date().addingTimeInterval(0.18))
    precondition(b.image == nil && b.title == "20.0 token/s")
    NSStatusBar.system.removeStatusItem(item)
    print("Animation start and stop passed")
    exit(0)
}
let app = NSApplication.shared
let delegate = Delegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
