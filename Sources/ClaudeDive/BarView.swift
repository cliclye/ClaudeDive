import ClaudeDiveCore
import SwiftUI

extension Color {
    static let coral = Color(nsColor: Palette.coral)
    static let cream = Color(nsColor: Palette.cream)
    static let ink = Color(nsColor: Palette.ink)
}

/// ClaudeDive's mark: beads falling along an arc. They run while Claude works.
struct FallGlyph: View {
    var active: Bool
    var level: Float = 0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active || still)) { tl in
            Canvas { g, size in
                let time = active && !still ? tl.date.timeIntervalSinceReferenceDate * 0.9 : 0
                for i in 0..<5 {
                    let t = (Double(i) / 5 + time).truncatingRemainder(dividingBy: 1)
                    let r = 1.1 + 1.9 * t + Double(level) * 1.4
                    let x = 3 + (size.width - 7) * t, y = 4 + (size.height - 8) * t * t
                    g.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                           with: .color(.coral.opacity(0.3 + 0.7 * t)))
                }
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

struct RoundButton: View {
    var icon: String
    var label: String
    var filled = false
    var action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(filled ? Color.ink : .cream.opacity(over ? 1 : 0.75))
                .frame(width: 28, height: 28)
                .background(Circle().fill(filled ? Color.coral : .cream.opacity(over ? 0.14 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct BarView: View {
    @ObservedObject var m: AppModel
    @FocusState private var typing: Bool
    static let width: CGFloat = 440

    var body: some View {
        VStack(spacing: 8) {
            bar
            if let a = m.approval { approvalCard(a) }
            else if !m.problem.isEmpty { note(m.problem, icon: "exclamationmark.triangle.fill") { m.problem = "" } }
            else if !m.reply.isEmpty { note(m.reply, icon: nil) { m.reply = ""; m.overlay.clearMarks() } }
            if !m.notice.isEmpty { note(m.notice, icon: "gauge.with.dots.needle.67percent") { m.notice = "" } }
        }
        .padding(14)
        .frame(width: Self.width + 28)
        .fixedSize(horizontal: false, vertical: true)
        // The window follows the content; pinned to the top so the bar never moves or gets cut off.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { m.onBarSize?($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: m.focusRequest) { typing = true }
        .environment(\.colorScheme, .dark)
        .tint(.coral)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            FallGlyph(active: m.isWorking, level: m.micOn ? m.level : 0)
            VStack(alignment: .leading, spacing: 1) {
                if m.isWorking {
                    Text(status).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.coral).lineLimit(1)
                        .accessibilityLabel("Status: \(status)")
                }
                if m.micOn && !m.heard.isEmpty {
                    Text(m.heard).font(.system(size: 14)).foregroundStyle(Color.cream).lineLimit(2).truncationMode(.head)
                } else {
                    TextField("", text: $m.draft, prompt: Text(prompt).foregroundStyle(Color.cream.opacity(0.5)), axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(Color.cream)
                        .lineLimit(1...4).focused($typing)
                        .onSubmit { m.submitDraft() }
                        .accessibilityLabel("What should Claude do?")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                Picker("Model", selection: $m.choice) {
                    Text("Auto: Haiku for one step, Sonnet for the rest").tag(ModelChoice.auto)
                    Text("Haiku: fastest").tag(ModelChoice.haiku)
                    Text("Sonnet: more careful").tag(ModelChoice.sonnet)
                }.pickerStyle(.inline)
            } label: {
                Text(m.choice == .auto && m.isWorking && !m.activeModel.isEmpty ? m.activeModel : m.choice.title)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.cream.opacity(0.7))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Model: \(m.choice.title)")

            RoundButton(icon: m.micOn ? "mic.fill" : "mic", label: m.micOn ? "Stop listening (⌘D)" : "Speak (⌘D)", filled: m.micOn) { m.toggleMic() }
            if m.isWorking { RoundButton(icon: "stop.fill", label: "Stop (Esc twice)", filled: true) { m.stop() } }
            else { RoundButton(icon: "chevron.up", label: "Hide") { m.closeBar?() } }
        }
        .padding(.leading, 14).padding(.trailing, 9).padding(.vertical, 9)
        .background(slab)
    }

    private var prompt: String {
        m.isWorking ? "Change course…" : m.micOn ? "Listening…" : "What should Claude do?"
    }
    private var status: String {
        switch m.phase {
        case .idle: ""
        case .thinking: "Looking"
        case .checking: "Checking"
        case .acting(let c): c
        case .asking: "Needs your OK"
        case .yielding: "You have the controls. Waiting"
        }
    }

    private var slab: some View {
        UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 22, topTrailingRadius: 14, style: .continuous)
            .fill(Color.ink)
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 22, topTrailingRadius: 14, style: .continuous)
                .strokeBorder(m.isWorking ? Color.coral.opacity(0.6) : .cream.opacity(0.13), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 9, y: 4)
    }

    private func note(_ t: String, icon: String?, close: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 9) {
            if let icon { Image(systemName: icon).foregroundStyle(Color.coral).font(.system(size: 12)).padding(.top, 2) }
            if t.count > 700 { ScrollView { noteText(t) }.frame(height: 280) } else { noteText(t) }
            if !m.isWorking {
                Button { close() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.cream.opacity(0.55))
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).background(slab)
    }

    private func noteText(_ t: String) -> some View {
        Text(t).font(.system(size: 13.5)).foregroundStyle(Color.cream).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func approvalCard(_ what: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Claude wants to:").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.coral)
            Text(what).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.cream)
                .fixedSize(horizontal: false, vertical: true).lineLimit(6)
            HStack(spacing: 8) {
                Spacer()
                Button { m.answer(false) } label: { choiceLabel("Don't", Color.cream.opacity(0.1), .cream) }.buttonStyle(.plain)
                Button { m.answer(true) } label: { choiceLabel("Allow", .coral, .ink) }.buttonStyle(.plain)
            }
        }
        .padding(14).background(slab)
    }
    private func choiceLabel(_ t: String, _ bg: Color, _ fg: Color) -> some View {
        Text(t).font(.system(size: 13, weight: .semibold)).foregroundStyle(fg)
            .padding(.horizontal, 16).padding(.vertical, 7).background(Capsule().fill(bg)).contentShape(Capsule())
    }
}
