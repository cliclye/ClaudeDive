import Foundation

public struct Observation {
    public var jpeg: Data?
    /// App, window and element list, as text.
    public var state: String
    public var changed: Bool
    /// Close-up from a zoom step.
    public var closeUp: Data?
    /// Full text from a read step.
    public var text: String?
    public init(jpeg: Data?, state: String, changed: Bool, closeUp: Data? = nil) {
        self.jpeg = jpeg; self.state = state; self.changed = changed; self.closeUp = closeUp
    }
}

/// The screen Claude works on: the real Mac in the app, a pretend one in checks.
@MainActor public protocol Desktop: AnyObject {
    /// `seeing` is false when only input is needed, which skips starting the camera.
    func prepare(seeing: Bool) async throws
    var appNames: [String] { get }
    var isBrowser: Bool { get }
    func observe(after kinds: [Action.Kind]) async -> Observation
    func target(of a: Action) async -> TargetInfo
    /// Returns a warning for Claude if the step may not have worked.
    func perform(_ a: Action) async throws -> String?
    /// True while the user is using the mouse or keyboard themselves.
    var userIsActive: Bool { get }
    /// True once if the user clicked, typed or scrolled, so the screen may no longer be what Claude saw.
    func userChangedSomething() -> Bool
}

@MainActor public protocol AgentDelegate: AnyObject {
    func agentChanged(_ phase: Agent.Phase)
    func agentSaid(_ text: String, final: Bool)
    func agentFailed(_ message: String)
    func agentUsage(_ u: Usage)
    func agentModel(_ name: String)
    func approve(_ what: String) async -> Bool
}

/// One task at a time: sends the request, runs steps as they stream in, reports back.
@MainActor public final class Agent {
    public enum Phase: Equatable { case idle, thinking, checking, acting(String), asking(String), yielding }

    public weak var delegate: AgentDelegate?
    public var choice: ModelChoice = .auto
    public var customInstructions = ""
    public var maxSteps = 60
    public private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { delegate?.agentChanged(phase) } }
    }
    public var isWorking: Bool { working }

    private final class Batch {
        var parser = ActionStream()
        var streamed = 0
        let feed: AsyncStream<Result<Action, Error>>.Continuation
        var task: Task<[String], Never>?
        var kinds: [Action.Kind] = []
        init(_ c: AsyncStream<Result<Action, Error>>.Continuation) { feed = c }
    }

    private let desktop: Desktop
    private var session: ClaudeSession?
    private var sessionPrompt = ""
    private var model = ""
    private var batches: [String: Batch] = [:]
    private var lastBatch: Task<[String], Never>?
    /// Bumped to cancel everything belonging to an older request.
    private var generation = 0
    private var working = false
    private var spoken = ""
    private var steps = 0, stuck = 0
    private var lastUsed = Date()
    private var turnOpen = false
    /// Shown early, before Claude has checked the result.
    private var early: String?
    /// What Claude expects to say if its check passes.
    private var planned: String?
    /// Instant commands Claude hasn't heard about yet.
    private var unseen: [String] = []
    /// What happened in the latest run, kept in memory only. The user can copy it to report a problem.
    public private(set) var history: [String] = []
    private var began = Date()
    private var turnWaiters: [CheckedContinuation<Void, Never>] = []

    public init(desktop: Desktop) { self.desktop = desktop }

    /// Starts `claude` ahead of time so the first request doesn't wait for it.
    public func warmUp() {
        guard !working else { return }
        _ = try? ensureSession(model: choice == .haiku ? Router.haiku : Router.sonnet)
    }

    /// Starting `claude` takes seconds, so replace an old conversation while nobody is waiting.
    private var freshen: Task<Void, Never>?
    private func scheduleFreshen(after seconds: Double) {
        freshen?.cancel()
        freshen = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.warmUp()
        }
    }

    /// A new request, or a change of mind while a task is running.
    public func submit(_ text: String) {
        let changing = working
        generation += 1
        let mine = generation
        working = true
        steps = 0; stuck = 0; spoken = ""; early = nil; planned = nil
        if !changing { history = []; began = Date() }
        note((changing ? "changed to: " : "asked: ") + text)
        phase = .thinking
        Task {
            if changing || turnOpen { await cancelTurn() }
            guard mine == generation else { return }
            do {
                if !changing, await reflex(text, mine) { return }
                guard mine == generation else { return }
                try await desktop.prepare(seeing: true)
                let wanted = Router.pick(text, choice: choice)
                // Changing course keeps the stronger model if the task already needed it.
                let pick = changing && choice == .auto && model == Router.sonnet ? Router.sonnet : wanted
                note("model: \(pick)")
                let s = try ensureSession(model: pick)
                if model != pick { s.setModel(pick); model = pick }
                delegate?.agentModel(pick)
                let o = await desktop.observe(after: [])
                guard mine == generation else { return }
                turnOpen = true
                lastUsed = Date()
                let before = unseen.isEmpty ? "" : "(Since your last turn the app did this for the user: \(unseen.joined(separator: "; ")))\n"
                unseen = []
                s.send(text: before + (changing ? "The user changed the request while you were working: \(text)" : text),
                       state: o.state, jpeg: o.jpeg)
            } catch {
                guard mine == generation else { return }
                finish()
                delegate?.agentFailed("\(error)")
            }
        }
    }

    /// Handles the plainest requests on the spot. False means Claude should take it.
    private func reflex(_ text: String, _ mine: Int) async -> Bool {
        guard let m = Reflex.match(text, apps: desktop.appNames, inBrowser: desktop.isBrowser) else { return false }
        do {
            try await desktop.prepare(seeing: false)
            guard case .allow = Policy.check(m.action, await desktop.target(of: m.action)), mine == generation else { return false }
            phase = .acting(m.action.caption(target: nil))
            _ = try await desktop.perform(m.action)
        } catch { note("instant step failed: \(error)"); return false }
        guard mine == generation else { return true }
        note("instant: \(m.said)")
        unseen.append(m.said)
        finish()
        delegate?.agentSaid(m.said, final: true)
        return true
    }

    public func stop() {
        guard working else { return }
        generation += 1
        finish()
        Task { await cancelTurn() }
    }

    /// Forget the conversation, for example after settings change.
    public func reset() {
        if working { stop() }
        session?.close()
        session = nil
        closeTurn()
    }

    // MARK: Session

    private func ensureSession(model m: String) throws -> ClaudeSession {
        let prompt = Prompt.system(custom: customInstructions)
        if let s = session, s.isRunning, prompt == sessionPrompt, s.contextTokens < 120_000,
           Date().timeIntervalSince(lastUsed) < 900 { return s }
        session?.close()
        closeTurn()
        guard let claude = Account.find() else { throw Action.ParseError(description: "Claude Code isn't installed") }
        let s = ClaudeSession()
        s.onEvent = { [weak self, weak s] e in
            MainActor.assumeIsolated {
                guard let self, let s, s === self.session else { return }
                self.handle(e)
            }
        }
        session = s
        sessionPrompt = prompt
        model = m
        lastUsed = Date()
        try s.start(claude: claude, model: m, systemPrompt: prompt)
        return s
    }

    private func cancelTurn() async {
        for b in batches.values { b.feed.finish() }
        batches = [:]
        guard turnOpen, let s = session else { return }
        s.interrupt()
        // If `claude` doesn't confirm quickly, drop it and start fresh.
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.turnOpen, self.session === s else { return }
            s.close()
            self.session = nil
            self.closeTurn()
        }
        await withCheckedContinuation { turnWaiters.append($0) }
        timeout.cancel()
    }

    private func closeTurn() {
        turnOpen = false
        let w = turnWaiters
        turnWaiters = []
        w.forEach { $0.resume() }
    }

    private func finish() {
        scheduleFreshen(after: (session?.contextTokens ?? 0) >= 120_000 ? 1 : 901)
        working = false
        phase = .idle
    }

    private func handle(_ e: ClaudeSession.Event) {
        // While an interrupt is pending, everything belongs to the old request.
        let live = working && turnWaiters.isEmpty
        switch e {
        case .ready: break
        case .usage(let u): delegate?.agentUsage(u)
        case .text(let t):
            guard live else { return }
            spoken += t
            // An early answer is already showing; don't replace it with half a sentence, or with a bare "ok".
            guard early == nil, planned == nil || Turn.plain(spoken).count > 6 else { return }
            delegate?.agentSaid(spoken, final: false)
        case .toolInput(let id, let chunk):
            guard live else { return }
            let b = batch(id)
            for d in b.parser.feed(chunk) {
                b.streamed += 1
                b.feed.yield(Result { try Action.parse(d) })
            }
        case .toolCall(let id, let args, let reply):
            guard live else { reply(ToolReply(text: "Cancelled by the user.")); return }
            let b = batch(id)
            for d in (args["actions"] as? [[String: Any]] ?? []).dropFirst(b.streamed) {
                b.feed.yield(Result { try Action.parse(d) })
            }
            b.feed.finish()
            batches[id] = nil
            let mine = generation
            Task {
                let results = await b.task?.value ?? []
                guard mine == generation else { reply(ToolReply(text: "Cancelled by the user.")); return }
                let o = await desktop.observe(after: b.kinds)
                guard mine == generation else { reply(ToolReply(text: "Cancelled by the user.")); return }
                noteProgress(results, o)
                results.forEach(note)
                note(o.changed ? "looked again" : "looked again: no change")
                if steps >= maxSteps {
                    reply(ToolReply(text: "Step limit reached."))
                    generation += 1
                    finish()
                    delegate?.agentSaid("I've taken \(maxSteps) steps, so I paused. Say “keep going” to continue.", final: true)
                    await cancelTurn()
                    return
                }
                phase = .thinking
                spoken = ""
                early = nil
                let say = args["say"] as? String ?? ""
                planned = say.isEmpty ? nil : say
                // Saving, sending and form steps can fail with an error on screen, so those wait for the check.
                let sure: Set<Action.Kind> = [.open_app, .open_url, .scroll, .mark, .clear_marks, .hover]
                if !say.isEmpty, o.changed, !b.kinds.isEmpty, b.kinds.allSatisfy(sure.contains),
                   !results.contains(where: { $0.contains("FAILED") || $0.contains("DECLINED") || $0.contains("skipped") || $0.contains("NOTE") }) {
                    early = say
                    note("told the user early: \(say)")
                    phase = .checking
                    delegate?.agentSaid(say, final: false)
                }
                let still = o.changed ? "" : "\nThe screen did not change."
                let page = o.text.map { "\n<page_text>\n\($0)\n</page_text>" } ?? ""
                reply(ToolReply(text: results.joined(separator: "\n") + still + page + "\n<screen>\n\(o.state)\n</screen>", images: [o.jpeg, o.closeUp].compactMap { $0 }))
            }
        case .turnEnded(let text, let error):
            let wasLive = live
            closeTurn()
            lastUsed = Date()
            guard wasLive else { return }
            finish()
            note(error.map { "error: \($0)" } ?? "said: \(text)")
            if let error { delegate?.agentFailed(Self.friendly(error)) }
            else {
                let ok = ["", "ok", "okay", "done"].contains(Turn.plain(text))
                delegate?.agentSaid(ok ? early ?? planned ?? "Done." : text, final: true)
            }
        case .exited(let why):
            session = nil
            closeTurn()
            if !live { scheduleFreshen(after: 5) }
            guard live else { return }
            generation += 1
            finish()
            delegate?.agentFailed(Self.friendly(why.isEmpty ? "Claude stopped unexpectedly. Try again." : why))
        }
    }

    static func friendly(_ e: String) -> String {
        let l = e.lowercased()
        if l.contains("/login") || l.contains("not logged in") || l.contains("authenticat") {
            return "You're signed out of Claude. Open Setup to sign in."
        }
        return String(e.prefix(240))
    }

    private func noteProgress(_ results: [String], _ o: Observation) {
        steps += 1
        stuck = !o.changed || results.contains { $0.contains("FAILED") } ? stuck + 1 : 0
        if choice == .auto, model == Router.haiku, stuck >= 1 || steps == 4 {
            model = Router.sonnet
            session?.setModel(model)
            note("switched to \(model)")
            delegate?.agentModel(model)
        }
    }

    private func note(_ s: String) {
        history.append(String(format: "%6.2fs  %@", Date().timeIntervalSince(began), s))
        if history.count > 400 { history.removeFirst(100) }
    }

    // MARK: Running steps

    private func batch(_ id: String) -> Batch {
        if let b = batches[id] { return b }
        let (stream, cont) = AsyncStream.makeStream(of: Result<Action, Error>.self)
        let b = Batch(cont)
        let mine = generation, previous = lastBatch
        b.task = Task { [weak self] in
            _ = await previous?.value
            return await self?.run(stream, b, mine) ?? []
        }
        lastBatch = b.task
        batches[id] = b
        return b
    }

    private func run(_ stream: AsyncStream<Result<Action, Error>>, _ b: Batch, _ mine: Int) async -> [String] {
        var out: [String] = [], n = 0, halted = false
        for await item in stream {
            n += 1
            if halted || mine != generation { continue }
            do {
                let a = try item.get()
                if desktop.userIsActive {
                    phase = .yielding
                    while desktop.userIsActive && mine == generation { try? await Task.sleep(for: .milliseconds(50)) }
                }
                // Only moving the mouse leaves the screen as it was, so the plan still holds.
                if desktop.userChangedSomething() {
                    out.append("\(n). skipped: the user was using the Mac. Check the screen before going on.")
                    halted = true
                    continue
                }
                let t = await desktop.target(of: a)
                switch Policy.check(a, t) {
                case .allow: break
                case .block(let why): throw Action.ParseError(description: "not allowed: \(why)")
                case .ask(let what):
                    phase = .asking(what)
                    let ok = await delegate?.approve(what) ?? false
                    guard mine == generation else { continue }
                    if !ok {
                        out.append("\(n). DECLINED by the user: \(what). Stop and tell them.")
                        halted = true
                        continue
                    }
                }
                guard mine == generation else { continue }
                phase = .acting(a.caption(target: t.label))
                b.kinds.append(a.kind)
                let warning = try await desktop.perform(a)
                out.append("\(n). \(a.kind.rawValue)\(t.label.isEmpty ? "" : " “\(t.label.prefix(40))”") ok" + (a.kind == .mark ? " (the user sees it; your screenshots don't show marks)" : "")
                    + (warning.map { " NOTE: \($0)" } ?? ""))
            } catch {
                out.append("\(n). FAILED: \(error). Later steps were skipped.")
                halted = true
            }
        }
        return out
    }
}
