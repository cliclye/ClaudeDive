import Foundation

/// Finds the installed `claude` program and asks it about sign-in.
public enum Account {
    public enum Status: Equatable, Sendable {
        case missing
        case signedOut
        /// Signed in, but billed as API usage instead of a Claude plan.
        case wrongKind
        case signedIn(plan: String)
    }

    public static func find() -> URL? {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    public static func status() async -> Status {
        guard let claude = find() else { return .missing }
        let (_, out) = await run(claude, ["auth", "status"])
        return parse(out)
    }

    public static func parse(_ d: Data) -> Status {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              o["loggedIn"] as? Bool == true else { return .signedOut }
        guard o["authMethod"] as? String == "claude.ai" else { return .wrongKind }
        return .signedIn(plan: (o["subscriptionType"] as? String ?? "Claude").capitalized)
    }

    /// Opens Claude's own sign-in page in the browser and waits for it to finish.
    public static func signIn() async -> Bool {
        guard let claude = find() else { return false }
        return await run(claude, ["auth", "login", "--claudeai"], timeout: 300).0 == 0
    }

    private static func run(_ url: URL, _ args: [String], timeout: Double = 15) async -> (Int32, Data) {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let p = Process(), out = Pipe()
                p.executableURL = url
                p.arguments = args
                p.environment = ClaudeSession.cleanEnvironment()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { c.resume(returning: (-1, Data())); return }
                let kill = DispatchWorkItem { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
                let d = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                kill.cancel()
                c.resume(returning: (p.terminationStatus, d))
            }
        }
    }
}
