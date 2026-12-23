import ClaudeDiveCore
import SwiftUI

struct SetupView: View {
    @ObservedObject var m: AppModel
    var start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up ClaudeDive").font(.system(size: 20, weight: .semibold))
                    Text("Claude sees your screen and works your Mac while you watch.").foregroundStyle(.secondary)
                }
            }.padding(.bottom, 18)

            accountRow
            Divider()
            row("Screen Recording", "Lets Claude see what's on screen. Frames stay in memory and go only to Claude while it works.", done: m.canSee) {
                Button("Turn On…") {
                    // Same here: the prompt appears once, the page opens every time.
                    if !CGRequestScreenCaptureAccess() { Self.open("Privacy_ScreenCapture") }
                }
            }
            Divider()
            row("Accessibility", "Lets Claude click and type, and lets you take over by moving the mouse.", done: m.canAct) {
                Button("Turn On…") {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    // This adds ClaudeDive to the list, but macOS only shows its own prompt once,
                    // so always open the page as well.
                    if !AXIsProcessTrustedWithOptions([key: true] as CFDictionary) { Self.open("Privacy_Accessibility") }
                }
            }
            Divider()
            row("Microphone", "Optional. You can always type instead.", done: m.micAllowed) {
                Button("Turn On…") { if !m.micOn { m.toggleMic() } }
            }

            HStack {
                Text("Open the bar anywhere with \(m.shortcut.title)").foregroundStyle(.secondary)
                Spacer()
                Button("Start", action: start).buttonStyle(.borderedProminent).tint(.coral).disabled(!m.ready)
                    .keyboardShortcut(.defaultAction)
            }.padding(.top, 20)
            if m.canSee && !m.canAct || !m.canSee && m.canAct {
                Text("If a switch is on but still shows as missing here, quit and reopen ClaudeDive.").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            }
        }
        .padding(24).frame(width: 520)
    }

    @ViewBuilder private var accountRow: some View {
        switch m.account {
        case nil: row("Claude account", "Checking…", done: false) { ProgressView().controlSize(.small) }
        case .missing:
            row("Claude account", "ClaudeDive runs on Claude Code, which holds your sign-in. Install it first, then come back.", done: false) {
                Button("Get Claude Code") { NSWorkspace.shared.open(URL(string: "https://claude.com/product/claude-code")!) }
            }
        case .signedOut:
            row("Claude account", "Sign in on Claude's own page. Usage comes from your Claude plan, not an API key.", done: false) { signIn }
        case .wrongKind:
            row("Claude account", "Claude Code is signed in with API billing. Sign in with your Claude plan instead.", done: false) { signIn }
        case .signedIn(let plan):
            row("Claude account", "Signed in on your \(plan) plan.", done: true) { EmptyView() }
        }
    }
    @ViewBuilder private var signIn: some View {
        if m.signingIn { ProgressView().controlSize(.small) } else { Button("Sign In…") { m.signIn() } }
    }

    private func row(_ title: String, _ text: String, done: Bool, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.system(size: 18))
                .foregroundStyle(done ? Color.coral : .secondary.opacity(0.5)).accessibilityLabel(done ? "Done" : "Not done")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if !done { action() }
        }.padding(.vertical, 12)
    }

    static func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

struct SettingsView: View {
    @ObservedObject var m: AppModel
    @State private var languages: [Locale] = []

    var body: some View {
        Form {
            Section {
                Picker("Model", selection: $m.choice) { ForEach(ModelChoice.allCases, id: \.self) { Text($0.title).tag($0) } }
                Text("Auto uses Haiku for one-step requests such as “open Safari”, and Sonnet for everything else.")
                    .font(.callout).foregroundStyle(.secondary)
                Picker("Action speed", selection: $m.speed) { ForEach(ActionSpeed.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                    .pickerStyle(.segmented)
            }
            Section("Custom instructions") {
                TextEditor(text: $m.instructions).font(.body).frame(height: 76).accessibilityLabel("Custom instructions")
                Text("For example: Use Apple Mail for email.").font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Picker("Shortcut", selection: $m.shortcut) { ForEach(Shortcut.all) { Text($0.title).tag($0) } }
                if m.shortcutTaken { Text("Another app is using that shortcut. Pick a different one.").font(.callout).foregroundStyle(Color.coral) }
                Picker("Voice language", selection: $m.language) {
                    Text("Same as this Mac").tag("")
                    ForEach(languages, id: \.identifier) { Text(Locale.current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier).tag($0.identifier) }
                }
                Toggle("Speak replies when the microphone is on", isOn: $m.speakReplies)
            }
            Section("Claude plan") {
                usage("5-hour limit", m.usage?.fiveHour)
                usage("Weekly limit", m.usage?.week)
                if m.usage == nil { Text("Shows after your first request.").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped).tint(.coral).frame(width: 480, height: 600)
            .task { languages = await Voice.languages() }
    }
    @ViewBuilder private func usage(_ t: String, _ v: Double?) -> some View {
        if let v { LabeledContent(t) { ProgressView(value: min(1, v)).frame(width: 150); Text("\(Int(v * 100))%").monospacedDigit() } }
    }
}
