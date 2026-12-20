import AppKit
import Darwin
import Foundation

/// Reads the signed-in account's quota through the installed Codex app-server.
enum LiveQuota {
    private struct Reply: Decodable {
        let id: Int?
        let result: Limits?
    }

    private struct Limits: Decodable {
        let rateLimits: Snapshot?
        let rateLimitsByLimitId: [String: Snapshot]?
    }

    private struct Snapshot: Decodable {
        let limitId: String?
        let primary: Window?
        let secondary: Window?
    }

    private struct Window: Decodable {
        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: Double?
    }

    static func read(executables: [URL]) -> WeeklyAllowance? {
        for executable in executables where FileManager.default.isExecutableFile(atPath: executable.path) {
            if let allowance = try? read(executable: executable) { return allowance }
        }
        return nil
    }

    @MainActor static func installedExecutables() -> [URL] {
        let apps = NSWorkspace.shared
        let codex = apps.urlForApplication(withBundleIdentifier: "com.openai.codex")
            ?? URL(fileURLWithPath: "/Applications/Codex.app", isDirectory: true)
        let chatGPT = apps.urlForApplication(withBundleIdentifier: "com.openai.chat")
            ?? URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true)
        return [
            codex.appendingPathComponent("Contents/Resources/codex"),
            chatGPT.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        ]
    }

    private static func read(executable: URL) throws -> WeeklyAllowance? {
        let uptime = ProcessInfo.processInfo.systemUptime
        let deadline = uptime + 8
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Both client requests fit in the pipe and retain their order on stdio.
        try input.fileHandleForWriting.write(contentsOf: Data("""
        {"id":0,"method":"initialize","params":{"clientInfo":{"name":"codex-pulse","version":"2.0.0"}}}
        {"method":"initialized"}
        {"id":1,"method":"account/rateLimits/read","params":null}

        """.utf8))
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
        }

        let decoder = JSONDecoder()
        let reader = output.fileHandleForReading
        var buffer = Data()
        while true {
            let timeLeft = deadline - ProcessInfo.processInfo.systemUptime
            guard timeLeft > 0 else { return nil }
            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let readiness = poll(&descriptor, 1, Int32((timeLeft * 1000).rounded(.up)))
            if readiness < 0 && errno == EINTR { continue }
            guard readiness > 0, descriptor.revents & Int16(POLLIN) != 0 else { return nil }
            let data = reader.availableData
            guard !data.isEmpty else { return nil }
            buffer.append(data)
            while let boundary = buffer.firstIndex(of: 10) {
                let line = buffer.prefix(upTo: boundary)
                buffer.removeFirst(line.count + 1)
                guard let reply = try? decoder.decode(Reply.self, from: line), reply.id == 1 else { continue }
                return allowance(from: reply.result, now: Date())
            }
            guard buffer.count < 1024 * 1024 else { return nil }
        }
    }

    private static func allowance(from result: Limits?, now: Date) -> WeeklyAllowance? {
        guard let result else { return nil }
        let legacy = result.rateLimits.flatMap { $0.limitId == nil || $0.limitId == "codex" ? $0 : nil }
        guard let limits = result.rateLimitsByLimitId?["codex"] ?? legacy else { return nil }
        for window in [limits.primary, limits.secondary].compactMap({ $0 }) {
            guard window.windowDurationMins == 10080, (0...100).contains(window.usedPercent),
                  let reset = window.resetsAt, reset > now.timeIntervalSince1970 else { continue }
            return WeeklyAllowance(remaining: 100 - window.usedPercent, resetsAt: Date(timeIntervalSince1970: reset),
                                   observedAt: now, isLive: true)
        }
        return nil
    }
}
