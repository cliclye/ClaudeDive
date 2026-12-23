import Foundation

public struct Usage: Equatable, Sendable {
    public var fiveHour: Double?
    public var week: Double?
    public var resetsAt: Date?
    public var blocked = false
    public init(fiveHour: Double? = nil, week: Double? = nil) { self.fiveHour = fiveHour; self.week = week }
}

public struct ToolReply {
    public var text: String
    public var images: [Data]
    public init(text: String, images: [Data] = []) { self.text = text; self.images = images }
}

/// A warm conversation with the user's installed `claude` program, over its
/// streaming JSON mode. Sign-in stays inside `claude`: this app never sees a token.
/// The `act` tool is served over the same pipe, so no port or socket is opened.
public final class ClaudeSession {
    public enum Event {
        case ready(model: String)
        case text(String)
        case toolInput(id: String, chunk: String)
        case toolCall(id: String, args: [String: Any], reply: (ToolReply) -> Void)
        case turnEnded(text: String, error: String?)
        case usage(Usage)
        case exited(String)
    }

    /// Called on the main queue, in order.
    public var onEvent: ((Event) -> Void)?
    public private(set) var isRunning = false
    public private(set) var contextTokens = 0

    private let process = Process()
    private let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
    private let writer = DispatchQueue(label: "claudedive.stdin")
    private var buffer = Data()
    private var errText = ""
    private var toolIDs: [Int: String] = [:]
    private var counter = 0

    public init() {}

    /// Subscription only: anything that would switch `claude` to API billing is removed.
    public static func cleanEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { k, _ in
            !k.hasPrefix("ANTHROPIC_") && !k.hasPrefix("CLAUDE")
        }
        let extra = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = extra + ":" + (env["PATH"] ?? "")
        return env
    }

    public func start(claude: URL, model: String, systemPrompt: String) throws {
        signal(SIGPIPE, SIG_IGN)
        let cwd = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeDive", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        process.executableURL = claude
        process.currentDirectoryURL = cwd
        process.arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json",
            "--include-partial-messages", "--verbose",
            "--model", model, "--effort", "low",
            "--tools", "", "--allowedTools", "mcp__mac__act",
            "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{"mac":{"type":"sdk","name":"mac"}}}"#,
            "--setting-sources", "", "--disable-slash-commands", "--no-session-persistence",
            "--system-prompt", systemPrompt,
        ]
        // Low effort lets Claude think briefly when a step needs it and skip it when it doesn't.
        process.environment = Self.cleanEnvironment()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { self?.consume(d) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let s = String(decoding: d, as: UTF8.self)
            DispatchQueue.main.async { self?.errText = String(((self?.errText ?? "") + s).suffix(600)) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.isRunning else { return }
                self.isRunning = false
                self.onEvent?(.exited(self.errText))
            }
        }
        try process.run()
        isRunning = true
        control(["subtype": "initialize", "sdkMcpServers": ["mac"]])
    }

    public func send(text: String, state: String, jpeg: Data?) {
        var w = Wire(reserve: (jpeg?.count ?? 0) * 4 / 3 + state.utf8.count * 2 + 4096)
        w.raw(#"{"type":"user","message":{"role":"user","content":["#)
        if let jpeg {
            w.raw(#"{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"#)
            w.base64(jpeg)
            w.raw("}},")
        }
        w.raw(#"{"type":"text","text":"#); w.string("<screen>\n\(state)\n</screen>")
        w.raw(#"},{"type":"text","text":"#); w.string(text)
        w.raw("}]}}\n")
        write(w.data)
    }

    public func setModel(_ m: String) { control(["subtype": "set_model", "model": m]) }
    public func interrupt() { control(["subtype": "interrupt"]) }

    public func close() {
        isRunning = false
        onEvent = nil
        if process.isRunning { process.terminate() }
    }

    // MARK: Wire format

    private func control(_ request: [String: Any]) {
        counter += 1
        write(["type": "control_request", "request_id": "dive-\(counter)", "request": request])
    }

    private func write(_ o: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(0x0A)
        write(d)
    }

    private func write(_ d: Data) {
        let h = stdin.fileHandleForWriting
        writer.async { try? h.write(contentsOf: d) }
    }

    /// Runs on the pipe's reader queue only.
    private func consume(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                DispatchQueue.main.async { self.handle(o) }
            }
            buffer = Data(buffer[buffer.index(after: nl)...])
        }
    }

    private func handle(_ m: [String: Any]) {
        guard isRunning else { return }
        switch m["type"] as? String {
        case "control_request": handleControl(m)
        case "system" where m["subtype"] as? String == "init":
            if let key = m["apiKeySource"] as? String, key != "none" {
                onEvent?(.exited("Claude Code is set to use an API key (\(key)). ClaudeDive only runs on your Claude plan."))
                close()
                return
            }
            onEvent?(.ready(model: m["model"] as? String ?? ""))
        case "stream_event": handleStream(m["event"] as? [String: Any] ?? [:])
        case "rate_limit_event":
            guard let i = m["rate_limit_info"] as? [String: Any] else { return }
            let w = i["unifiedWindows"] as? [String: [String: Any]]
            var u = Usage()
            u.fiveHour = (w?["five_hour"]?["utilization"] as? NSNumber)?.doubleValue
            u.week = (w?["seven_day"]?["utilization"] as? NSNumber)?.doubleValue
            u.resetsAt = (i["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            u.blocked = i["status"] as? String == "rejected"
            onEvent?(.usage(u))
        case "result":
            let isError = m["is_error"] as? Bool ?? false
            let text = m["result"] as? String ?? ""
            let list = (m["errors"] as? [String])?.joined(separator: "\n")
            onEvent?(.turnEnded(text: text, error: isError ? (text.isEmpty ? list ?? "Something went wrong" : text) : nil))
        default: break
        }
    }

    private func handleStream(_ e: [String: Any]) {
        let index = (e["index"] as? NSNumber)?.intValue ?? 0
        switch e["type"] as? String {
        case "message_start":
            toolIDs = [:]
            if let u = (e["message"] as? [String: Any])?["usage"] as? [String: Any] {
                contextTokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                    .reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) }
            }
        case "content_block_start":
            if let b = e["content_block"] as? [String: Any], b["type"] as? String == "tool_use" {
                toolIDs[index] = b["id"] as? String
            }
        case "content_block_delta":
            let d = e["delta"] as? [String: Any] ?? [:]
            if let t = d["text"] as? String { onEvent?(.text(t)) }
            if let j = d["partial_json"] as? String, !j.isEmpty, let id = toolIDs[index] {
                onEvent?(.toolInput(id: id, chunk: j))
            }
        default: break
        }
    }

    private func handleControl(_ m: [String: Any]) {
        guard let rid = m["request_id"] as? String, let r = m["request"] as? [String: Any] else { return }
        guard r["subtype"] as? String == "mcp_message", let q = r["message"] as? [String: Any] else {
            // Includes permission requests. Nothing but `act` is allowed, so refuse.
            write(["type": "control_response", "response": ["subtype": "error", "request_id": rid, "error": "not supported"]])
            return
        }
        let respond: ([String: Any]) -> Void = { [weak self] result in
            self?.write(["type": "control_response", "response": [
                "subtype": "success", "request_id": rid,
                "response": ["mcp_response": ["jsonrpc": "2.0", "id": q["id"] ?? 0, "result": result]]]])
        }
        let params = q["params"] as? [String: Any] ?? [:]
        switch q["method"] as? String {
        case "initialize":
            respond(["protocolVersion": params["protocolVersion"] ?? "2025-06-18",
                     "capabilities": ["tools": [:] as [String: Any]],
                     "serverInfo": ["name": "mac", "version": "1.0"]])
        case "tools/list": respond(["tools": [Prompt.tool]])
        case "tools/call":
            let meta = params["_meta"] as? [String: Any]
            let id = meta?["claudecode/toolUseId"] as? String ?? UUID().uuidString
            onEvent?(.toolCall(id: id, args: params["arguments"] as? [String: Any] ?? [:]) { [weak self] reply in
                // JSON-RPC ids are numbers or strings.
                let rpcID = (try? JSONSerialization.data(withJSONObject: q["id"] ?? 0, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) } ?? "0"
                var w = Wire(reserve: reply.images.reduce(reply.text.utf8.count * 2 + 4096) { $0 + $1.count * 4 / 3 })
                w.raw(#"{"type":"control_response","response":{"subtype":"success","request_id":"#); w.string(rid)
                w.raw(#","response":{"mcp_response":{"jsonrpc":"2.0","id":\#(rpcID),"result":{"content":[{"type":"text","text":"#)
                w.string(reply.text)
                w.raw("}")
                for j in reply.images { w.raw(#",{"type":"image","mimeType":"image/jpeg","data":"#); w.base64(j); w.raw("}") }
                w.raw("]}}}}}\n")
                self?.write(w.data)
            })
        default: respond([:])
        }
    }
}
