import AppKit
import ApplicationServices
import AVFoundation
import ClaudeDiveCore
import SwiftUI

enum BarSpot: String, CaseIterable { case left, center, right }

struct Shortcut: Hashable, Identifiable {
    var id: String
    var title: String
    var key: UInt32
    var mods: UInt32
    // Carbon modifier bits: cmd 256, shift 512, option 2048, control 4096.
    static let all = [
        Shortcut(id: "ctrl-opt-space", title: "⌃⌥ Space", key: 49, mods: 4096 | 2048),
        Shortcut(id: "ctrl-space", title: "⌃ Space", key: 49, mods: 4096),
        Shortcut(id: "opt-shift-space", title: "⌥⇧ Space", key: 49, mods: 2048 | 512),
        Shortcut(id: "ctrl-opt-d", title: "⌃⌥ D", key: 2, mods: 4096 | 2048),
    ]
}

@MainActor final class AppModel: ObservableObject, AgentDelegate {
    static let store = UserDefaults.standard

    // Bar
    @Published var draft = "" { didSet { if !draft.isEmpty { desktop.preheat() } } }
    @Published var phase: Agent.Phase = .idle
    @Published var reply = ""
    @Published var replyIsFinal = true
    @Published var problem = ""
    @Published var notice = ""
    @Published var approval: String?
    @Published var heard = ""
    @Published var level: Float = 0
    @Published var micOn = false
    @Published var activeModel = ""
    @Published var focusRequest = 0

    // Account and permissions
    @Published var account: Account.Status?
    @Published var signingIn = false
    @Published var canSee = false
    @Published var canAct = false
    @Published var micAllowed = false
    @Published var usage: Usage?

    // Settings
    @Published var choice = ModelChoice(rawValue: store.string(forKey: "model") ?? "") ?? .auto {
        didSet { Self.store.set(choice.rawValue, forKey: "model"); agent.choice = choice }
    }
    @Published var speed = ActionSpeed(rawValue: store.string(forKey: "speed") ?? "") ?? .balanced {
        didSet { Self.store.set(speed.rawValue, forKey: "speed"); desktop.hands.speed = speed }
    }
    @Published var instructions = store.string(forKey: "instructions") ?? "" {
        didSet { Self.store.set(instructions, forKey: "instructions"); agent.customInstructions = instructions }
    }
    @Published var speakReplies = store.bool(forKey: "speak") { didSet { Self.store.set(speakReplies, forKey: "speak") } }
    @Published var shortcut = Shortcut.all.first { $0.id == store.string(forKey: "shortcut") } ?? Shortcut.all[0] {
        didSet { Self.store.set(shortcut.id, forKey: "shortcut"); onShortcut?() }
    }
    @Published var language = store.string(forKey: "language") ?? "" {
        didSet {
            Self.store.set(language, forKey: "language"); voice.language = language
            if micOn { toggleMic(); toggleMic() }
        }
    }
    @Published var shortcutTaken = false
    @Published var spot = BarSpot(rawValue: store.string(forKey: "spot") ?? "") ?? .center {
        didSet { Self.store.set(spot.rawValue, forKey: "spot") }
    }

    let overlay = Overlay()
    let desktop: MacDesktop
    let agent: Agent
    let voice = Voice()
    var onShortcut: (() -> Void)?
    var openSetup: (() -> Void)?
    var closeBar: (() -> Void)?
    var onBarSize: ((CGSize) -> Void)?
    private var approvalReply: CheckedContinuation<Bool, Never>?
    private var noticeLevel = 0

    init() {
        desktop = MacDesktop(overlay: overlay)
        agent = Agent(desktop: desktop)
        agent.delegate = self
        agent.choice = choice
        agent.customInstructions = instructions
        desktop.hands.speed = speed
        desktop.watcher.onDoubleEscape = { [weak self] in self?.stop() }
        voice.language = language
        voice.onPartial = { [weak self] in
            self?.heard = $0
            if let self, self.isWorking, self.approval == nil, Turn.stopWords.contains(Turn.plain($0)) { self.stop() }
            if !$0.isEmpty { self?.desktop.preheat() }
        }
        voice.onNotice = { [weak self] in self?.notice = $0 }
        voice.onLevel = { [weak self] in self?.level = $0 }
        voice.onProblem = { [weak self] in self?.problem = $0; self?.micOn = false }
        voice.onRequest = { [weak self] in self?.spoke($0) }
    }

    var ready: Bool {
        if case .signedIn = account { return canSee && canAct }
        return false
    }
    var isWorking: Bool { phase != .idle }

    func refreshPermissions() {
        let s = MacDesktop.canSee, a = MacDesktop.canAct, m = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if canSee != s { canSee = s }
        if canAct != a { canAct = a; desktop.watcher.start() }
        if micAllowed != m { micAllowed = m }
    }
    func refreshAccount() async { account = await Account.status() }

    func signIn() {
        signingIn = true
        Task {
            _ = await Account.signIn()
            agent.reset()
            await refreshAccount()
            signingIn = false
        }
    }

    // MARK: Requests

    func submitDraft() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        draft = ""
        request(t)
    }

    private func spoke(_ t: String) {
        let word = Turn.plain(t)
        if approval != nil {
            if ["yes", "yeah", "yep", "allow", "go ahead", "do it", "네", "응", "그래"].contains(word) { return answer(true) }
            if ["no", "nope", "don't", "cancel", "아니", "아니요", "취소"].contains(word) { return answer(false) }
        }
        if Turn.stopWords.contains(word) { return stop() }
        request(t)
    }

    func request(_ t: String) {
        guard ready else { openSetup?(); return }
        if usage?.blocked == true, let r = usage?.resetsAt, r > Date() {
            problem = "Your Claude plan's limit is used up until \(r.formatted(date: .omitted, time: .shortened))."
            return
        }
        answer(false)
        voice.hush()
        reply = ""; problem = ""
        overlay.clearMarks()
        desktop.releaseKeyFocus()
        agent.submit(t)
    }

    func stop() {
        answer(false)
        voice.hush()
        agent.stop()
        reply = ""
    }

    func toggleMic() {
        if voice.isOn { voice.stop(); micOn = false; heard = "" }
        else { micOn = true; problem = ""; Task { await voice.start(); micOn = voice.isOn; refreshPermissions() } }
    }

    func copyLastRun() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(agent.history.isEmpty ? "No runs yet." : agent.history.joined(separator: "\n"), forType: .string)
    }

    func answer(_ ok: Bool) {
        // Reaching for the button isn't taking over.
        if approval != nil { desktop.watcher.clear() }
        approval = nil
        approvalReply?.resume(returning: ok)
        approvalReply = nil
    }

    // MARK: AgentDelegate

    func agentChanged(_ p: Agent.Phase) {
        phase = p
        overlay.working = p != .idle
        if p == .idle { desktop.rest() }
    }
    func agentSaid(_ text: String, final: Bool) {
        reply = text
        replyIsFinal = final
        if final && micOn && speakReplies { voice.say(text) }
    }
    func agentFailed(_ message: String) {
        problem = message
        Task { await refreshAccount() }
    }
    func agentModel(_ name: String) { activeModel = Router.title(name) }
    func agentUsage(_ u: Usage) {
        usage = u
        let pct = Int((max(u.fiveHour ?? 0, u.week ?? 0)) * 100)
        let step = pct >= 90 ? 90 : pct >= 75 ? 75 : pct >= 50 ? 50 : 0
        if step > noticeLevel {
            notice = "You've used \(pct)% of your Claude plan's \((u.week ?? 0) > (u.fiveHour ?? 0) ? "weekly" : "5-hour") limit."
            Task { try? await Task.sleep(for: .seconds(12)); notice = "" }
        }
        noticeLevel = step
    }
    func approve(_ what: String) async -> Bool {
        answer(false)
        approval = what
        NSSound(named: "Tink")?.play()
        return await withCheckedContinuation { approvalReply = $0 }
    }
}
