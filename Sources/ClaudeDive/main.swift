import AppKit
import Carbon.HIToolbox
import ClaudeDiveCore
import SwiftUI

/// Floats over everything without taking the user's app out of focus.
final class BarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let m = AppModel()
    private(set) var panel: BarPanel!
    private var host: NSHostingView<BarView>!
    private var status: NSStatusItem!
    private var setup: NSWindow?, settings: NSWindow?
    private var hotKey: EventHotKeyRef?
    private(set) var barSize = CGSize(width: BarView.width + 28, height: 80)

    func applicationDidFinishLaunching(_ n: Notification) {
        makeMenus()
        makePanel()
        installHotKeyHandler()
        registerHotKey()
        m.onShortcut = { [weak self] in self?.registerHotKey() }
        m.openSetup = { [weak self] in self?.showSetup() }
        m.closeBar = { [weak self] in self?.hideBar() }
        m.desktop.releaseKeyFocus = { [weak self] in self?.releaseKey() }
        m.desktop.barIsBeingUsed = { [weak self] in
            guard let self else { return false }
            return self.panel.isKeyWindow && !self.m.draft.isEmpty
        }
        m.desktop.watcher.start()
        Task.detached(priority: .utility) { ScreenEye.warmUpText() }
        m.refreshPermissions()
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.setup?.isVisible == true { self?.m.refreshPermissions() } }
        }
        Task {
            await m.refreshAccount()
            if m.ready { m.agent.warmUp(); showBar() } else { showSetup() }
        }
    }
    func applicationWillTerminate(_ n: Notification) { m.agent.reset() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if m.ready { showBar() } else { showSetup() }
        return false
    }

    // MARK: Bar

    func makePanel() {
        panel = BarPanel(contentRect: NSRect(x: 0, y: 0, width: BarView.width + 28, height: 80),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true // Clicking Allow or Stop leaves the keyboard with the user's app.
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.title = "ClaudeDive"
        host = NSHostingView(rootView: BarView(m: m))
        host.sizingOptions = []
        panel.contentView = host
        m.onBarSize = { [weak self] size in
            // Resizing during SwiftUI's own layout pass is ignored, so do it right after.
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, size.height > 1, size != self.barSize else { return }
                self.barSize = size
                self.place()
            } }
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseUp]) { [weak self] e in
            let swallow = MainActor.assumeIsolated { () -> Bool in
                guard let self, e.window === self.panel else { return false }
                if e.type == .leftMouseUp { self.snap(); return false }
                guard e.modifierFlags.contains(.command), e.keyCode == UInt16(kVK_ANSI_D) else { return false }
                self.m.toggleMic()
                return true
            }
            return swallow ? nil : e
        }
    }

    private func screen() -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    /// Keeps the bar's top edge fixed as cards appear below it.
    private func place(on s: NSScreen? = nil) {
        guard let v = (s ?? panel.screen ?? screen())?.visibleFrame else { return }
        let size = barSize
        let x: CGFloat = switch m.spot {
        case .left: v.minX
        case .center: v.midX - size.width / 2
        case .right: v.maxX - size.width
        }
        panel.setFrame(NSRect(x: x, y: v.maxY - size.height + 4, width: size.width, height: size.height), display: true)
    }
    private func snap() {
        guard let v = panel.screen?.visibleFrame else { return }
        let f = (panel.frame.midX - v.minX) / v.width
        m.spot = f < 0.36 ? .left : f > 0.64 ? .right : .center
        place()
    }

    @objc func toggleBar() { panel.isVisible && !m.isWorking ? hideBar() : showBar() }
    @objc func showBar() {
        guard m.ready else { showSetup(); return }
        place(on: screen())
        panel.orderFrontRegardless()
        panel.makeKey()
        m.focusRequest += 1
        m.agent.warmUp()
    }
    func hideBar() {
        if m.isWorking { m.stop() }
        if m.micOn { m.toggleMic() }
        m.overlay.clearMarks()
        panel.orderOut(nil)
    }
    /// Hands the keyboard back to the app underneath while the bar stays visible.
    private func releaseKey() {
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    // MARK: Windows

    @objc func showSetup() {
        m.refreshPermissions()
        Task { await m.refreshAccount() }
        if setup == nil {
            setup = window("ClaudeDive Setup", SetupView(m: m) { [weak self] in self?.setup?.close(); self?.showBar() })
        }
        present(setup!)
    }
    @objc func copyRun() { m.copyLastRun() }
    @objc func showSettings() {
        if settings == nil { settings = window("ClaudeDive Settings", SettingsView(m: m)) }
        present(settings!)
    }
    private func window(_ title: String, _ v: some View) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: v))
        w.title = title
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        if let v = NSScreen.screens.first?.visibleFrame {
            w.setFrameOrigin(NSPoint(x: v.midX - w.frame.width / 2, y: v.midY - w.frame.height / 2))
        }
        return w
    }
    private func present(_ w: NSWindow) {
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    private func makeMenus() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            for i in 0..<5 {
                let t = CGFloat(i) / 4, r = 1 + 1.5 * t
                NSBezierPath(ovalIn: NSRect(x: 3 + 11 * t - r, y: 3.5 + 10.5 * t * t - r, width: 2 * r, height: 2 * r)).fill()
            }
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "ClaudeDive"
        status.button?.image = icon
        let menu = NSMenu()
        for (t, a, k) in [("Open Bar", #selector(showBar), ""), ("Settings…", #selector(showSettings), ","), ("Setup…", #selector(showSetup), ""), ("Copy Last Run", #selector(copyRun), "")] {
            menu.addItem(withTitle: t, action: a, keyEquivalent: k).target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ClaudeDive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

        // Without an Edit menu, copy and paste don't work in text fields.
        let main = NSMenu(), edit = NSMenu(title: "Edit"), item = NSMenuItem()
        for (t, a, k) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: t, action: Selector((a)), keyEquivalent: k)
        }
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(NSMenuItem())
        item.submenu = edit
        main.addItem(item)
        NSApp.mainMenu = main
    }

    // MARK: Shortcut

    private func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.toggleBar() } }
            return noErr
        }, 1, &spec, nil, nil)
    }
    private func registerHotKey() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        let r = RegisterEventHotKey(m.shortcut.key, m.shortcut.mods, EventHotKeyID(signature: 0x44495645, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        m.shortcutTaken = r != noErr
    }
}

let app = NSApplication.shared
AX.limitWaiting()
if let i = CommandLine.arguments.firstIndex(of: "--snapshots"), CommandLine.arguments.count > i + 1 {
    // Draws every state of the interface to PNG files, for checking the design.
    let ok = MainActor.assumeIsolated { () -> Bool in
        Snapshots.write(to: CommandLine.arguments[i + 1])
        Snapshots.pointer(to: CommandLine.arguments[i + 1])
        return Snapshots.panel(AppDelegate(), to: CommandLine.arguments[i + 1])
    }
    if !ok { exit(1) }
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--diagnose"), CommandLine.arguments.count > i + 1 {
    let path = CommandLine.arguments[i + 1]
    app.setActivationPolicy(.accessory)
    let clips = CommandLine.arguments[(i + 2)...].filter { !$0.hasPrefix("--") }
    Task { @MainActor in clips.isEmpty ? await Diagnose.run(to: path) : await Diagnose.voice(clips, to: path) }
    app.run()
}
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
