import Foundation
import Darwin

// Offline byte-pair encoding, with a bounded text window for live estimates.
final class Vocabulary {
    var rank:[Data:Int] = [:]
    init(){
        guard let url = Bundle.main.url(forResource:"o200k_base",withExtension:"tiktoken"),
              let text = try? String(contentsOf:url,encoding:.utf8) else{return}
        rank.reserveCapacity(200000)
        for row in text.split(separator:"\n"){
            let pair = row.split(separator:" ")
            if pair.count==2,let key = Data(base64Encoded:String(pair[0])),let number = Int(pair[1]){rank[key] = number}
        }
    }
    func count(_ text:String)->Int {
        guard !rank.isEmpty else{return 0}
        var total = 0
        for part in text.matches(of: /[ ]?[\p{L}\p{M}]+|[0-9]{1,3}| ?[^\s\p{L}\p{M}0-9]+|\s/) {
            let bytes = Array(part.output.utf8)
            for base in stride(from:0,to:bytes.count,by:96){
                var pieces = bytes[base..<min(base+96,bytes.count)].map{Data([$0])}
                while pieces.count>1 {
                    var best = Int.max, index = -1
                    for i in 1..<pieces.count {
                        if let n = rank[pieces[i-1]+pieces[i]],n<best {best = n;index = i}
                    }
                    if index<0 {break}
                    let next = pieces.remove(at:index);pieces[index-1].append(next)
                }
                total += pieces.count
            }
        }
        return total
    }
}
struct TextWindow {
    var key = "", previous = "", points:[(Double,Int)] = []
    mutating func observe(_ id:String,_ text:String,_ t:Double,_ vocab:Vocabulary)->Double? {
        guard !text.isEmpty else{return nil}
        if key != id || !text.hasPrefix(previous) || t-(points.last?.0 ?? 0)>3 {
            key = id;previous = text;points = [(t,0)];return nil
        }
        if previous == text {return nil}
        let suffix = String(text.dropFirst(previous.count))
        previous = text
        guard suffix.utf8.count<8192 else{points = [(t,0)];return nil}
        let joined = String(points.isEmpty ? "" : text.prefix(text.count-suffix.count).suffix(24))
        let n = max(0,vocab.count(joined+suffix)-vocab.count(joined))
        points.append((t,(points.last?.1 ?? 0)+n))
        while points.count>2 && t-points[1].0>3 {points.removeFirst()}
        let duration = t-points[0].0
        guard duration>=0.65,points.count>=3 else{return nil}
        let v = Double(points.last!.1-points[0].1)/duration
        return v>0 && v<500 ? v:nil
    }
}
final class DesktopStream {
    private let lock = NSLock()
    private var target = "", linked = "", running = false, retry = 0.0
    private var last:(Double,Double) = (0,0)
    private let vocab: Vocabulary
    init(vocabulary: Vocabulary) { self.vocab = vocabulary }
    func value(_ id:String)->(Bool,Double?) {
        lock.lock();defer{lock.unlock()}
        guard !id.isEmpty,id==linked,id==target else{return (false,nil)}
        return (true,Date().timeIntervalSince1970-last.0<2 ? last.1:nil)
    }
    func watch(_ id:String){
        lock.lock();defer{lock.unlock()}
        if target != id {target = id;last = (0,0)}
        guard UUID(uuidString:id) != nil,!running,Date().timeIntervalSince1970>=retry else{return}
        running = true
        DispatchQueue.global(qos:.utility).async {
            self.connectToApp(id)
            self.lock.lock();self.running = false;self.linked = "";self.last = (0,0)
            self.retry = self.target==id ? Date().timeIntervalSince1970+30:0
            self.lock.unlock()
        }
    }
    private func connectToApp(_ id:String){
        let path = NSHomeDirectory()+"/.codex/ipc/ipc.sock"
        var info = stat()
        guard lstat(path,&info)==0,info.st_uid==getuid(),info.st_mode & S_IFMT == S_IFSOCK else{return}
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        guard fd>=0 else{return}
        defer{close(fd)}
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count<MemoryLayout.size(ofValue:addr.sun_path) else{return}
        withUnsafeMutableBytes(of:&addr.sun_path){ $0.copyBytes(from:path.utf8CString.map{UInt8(bitPattern:$0)}) }
        let ok = withUnsafePointer(to:&addr){p in p.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        guard ok==0 else{return}
        var one:Int32 = 1
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,4)
        var timeout = timeval(tv_sec:2,tv_usec:0)
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        func emit(_ obj:Obj)->Bool {
            guard let payload = try? JSONSerialization.data(withJSONObject:obj) else{return false}
            var n = UInt32(payload.count).littleEndian
            let data = Data(bytes:&n,count:4)+payload
            return data.withUnsafeBytes {buf in
                var offset = 0
                while offset<buf.count {
                    let sent = send(fd,buf.baseAddress!.advanced(by:offset),buf.count-offset,0)
                    if sent<=0{return false};offset += sent
                }
                return true
            }
        }
        var client = ""
        func follow(_ on:Bool)->Bool {
            emit(["sourceClientId":client,"version":1,"type":"broadcast","method":"thread-stream-following-changed","params":["hostId":"local","following":on,"conversationId":id] as Obj])
        }
        defer{if !client.isEmpty {_ = follow(false)}}
        guard emit(["type":"request","method":"initialize","requestId":UUID().uuidString,"version":0,"sourceClientId":"initializing-client","params":["clientType":"codex-pulse"]]) else{return}
        var data = Data(), bytes = [UInt8](repeating:0,count:65536)
        var window = TextWindow()
        let begin = Date()
        while true {
            lock.lock();let valid = target==id;lock.unlock()
            if !valid || (client.isEmpty && Date().timeIntervalSince(begin)>5) {return}
            var poller = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            let ready = poll(&poller,1,500)
            if ready==0 {continue}
            if ready<0 {return}
            let n = read(fd,&bytes,65536)
            if n<=0 {return}
            data.append(contentsOf:bytes.prefix(n))
            while data.count>=4 {
                let size = data.withUnsafeBytes{Int(UInt32(littleEndian:$0.loadUnaligned(as:UInt32.self)))}
                guard size>0 && size<=32*1024*1024 else{return}
                if data.count<size+4 {break}
                let frame = data.dropFirst(4).prefix(size)
                data.removeFirst(4+size)
                guard let row = try? JSONSerialization.jsonObject(with:frame) as? Obj else{return}
                let method = row["method"] as? String
                if method=="initialize",let result = row["result"] as? Obj,let name = result["clientId"] as? String {
                    client = name;if !follow(true){return};continue
                }
                if row["type"] as? String=="client-discovery-request",let request = row["requestId"] {
                    _ = emit(["type":"client-discovery-response","requestId":request,"response":["canHandle":false]])
                }
                guard method=="thread-stream-state-changed",int(row,"version")==11,
                      let p = row["params"] as? Obj,p["conversationId"] as? String==id,
                      let change = p["change"] as? Obj else{continue}
                lock.lock();linked = id;lock.unlock()
                if change["type"] as? String=="snapshot" {window = TextWindow();continue}
                for patch in change["patches"] as? [Obj] ?? [] {
                    guard let path = patch["path"] as? [Any],path.count>=2 else {continue}
                    let k = path.last as? String
                    guard k=="text" || path.dropLast().last as? String=="items" else {continue}
                    let item = patch["value"] as? Obj
                    let token = path.map{String(describing:$0)}.joined(separator:"/")
                    if item?["type"] as? String=="agentMessage" {
                        window = TextWindow();window.key = token+"/text"
                    }
                    guard k=="text",token==window.key,let text = patch["value"] as? String else{continue}
                    let time = Date().timeIntervalSince1970
                    if let v = window.observe(token,text,time,vocab) {
                        lock.lock();last = (time,v);lock.unlock()
                    }
                }
            }
        }
    }
}
