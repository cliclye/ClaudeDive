import AppKit
import AVFoundation
import ClaudeDiveCore

/// `open -n ClaudeDive.app --args --diagnose out.txt`: counts and timings, never screen text.
@MainActor enum Diagnose {
    /// The shortest possible gap between a step landing and Claude getting the next picture.
    /// Looks at whatever is in front without touching it, and reports times only.
    static func look() async -> String {
        var out = ""
        let desk = MacDesktop(overlay: Overlay())
        if (try? await desk.prepare(seeing: true)) != nil {
            _ = await desk.observe(after: [])
            for kinds in [[], [.scroll], [.click]] as [[Action.Kind]] {
                var times: [Double] = []
                for _ in 0..<15 { desk.pretendToAct(); let t = Date(); _ = await desk.observe(after: kinds); times.append(Date().timeIntervalSince(t) * 1000) }
                times.sort()
                out += "look \(kinds.isEmpty ? "at request" : kinds == [.scroll] ? "after a step, once the app is still" : "after a click that does nothing"): median \(Int(times[7]))ms, best \(Int(times[0])), worst \(Int(times[14]))\n"
            }
            out += "change areas reach \(desk.eye.extent), frame is \(desk.eye.pixels)\n"
            await desk.eye.stop()
        }
        return out
    }

    static func run(to path: String) async {
        if CommandLine.arguments.contains("--look") {
            try? await look().write(toFile: path, atomically: true, encoding: .utf8)
            exit(0)
        }
        var out = "see \(MacDesktop.canSee) act \(MacDesktop.canAct)\n"
        let b = CGDisplayBounds(CGMainDisplayID())
        out += "display \(b)\n"
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            for (tag, budget) in [("0.22s", 0.22), ("1.5s", 1.5)] {
                let t = Date()
                let e = await Task.detached { AX.scan(pid, within: CGRect(x: -5000, y: -5000, width: 12000, height: 12000), limit: 400, budget: budget) }.value
                let ms = Int(Date().timeIntervalSince(t) * 1000)
                let named = e.filter { !$0.label.isEmpty }.count
                out += "\(app.localizedName ?? "?") [\(tag)]: \(e.count) elements, \(named) named, \(ms)ms\n"
            }
        }
        let eye = ScreenEye()
        var t = Date()
        do { try await eye.start(CGMainDisplayID()) } catch { out += "capture error \(error)\n" }
        out += "capture start \(Int(Date().timeIntervalSince(t) * 1000))ms, pixels \(eye.pixels)\n"
        t = Date()
        let j = eye.jpeg()
        out += "jpeg \(j?.count ?? 0) bytes \(Int(Date().timeIntervalSince(t) * 1000))ms\n"
        t = Date()
        t = Date()
        ScreenEye.warmUpText()
        out += "warm-up \(Int(Date().timeIntervalSince(t) * 1000))ms\n"
        for (name, area, fast) in [("whole", nil, false), ("whole again", nil, false), ("window-size", CGRect(x: 300, y: 150, width: 1200, height: 800), false), ("whole fast", nil, true)] as [(String, CGRect?, Bool)] {
            t = Date()
            let seen = eye.recognizeText(in: area, fast: fast)
            out += "picture text \(name): \(seen.count) items \(Int(Date().timeIntervalSince(t) * 1000))ms\n"
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            t = Date()
            let n = await Task.detached { AX.text(pid) }.value.count
            out += "read \(app.localizedName ?? "?"): \(n) characters \(Int(Date().timeIntervalSince(t) * 1000))ms\n"
        }
        await eye.stop()

        // Web page contents, before and after asking the browser for them. Counts only.
        if let c = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.google.Chrome" }) {
            let pid = c.processIdentifier, e = AXUIElementCreateApplication(pid), all = CGRect(x: -5000, y: -5000, width: 12000, height: 12000)
            func count() async -> String { let n = await Task.detached { AX.scan(pid, within: all, limit: 600, budget: 1) }.value.count; return "\(n) web:\(await Task.detached { AX.hasWebContent(pid) }.value)" }
            out += "chrome default \(await count())\n"
            AXUIElementSetAttributeValue(e, "AXManualAccessibility" as CFString, kCFBooleanTrue); try? await Task.sleep(for: .milliseconds(700))
            out += "chrome manual \(await count())\n"
            AXUIElementSetAttributeValue(e, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            for i in 1...10 { try? await Task.sleep(for: .milliseconds(150)); out += "chrome enhanced +\(i * 150)ms \(await count())\n" }
            AXUIElementSetAttributeValue(e, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }

        out += await look()

        // Does the app recognise its own pointer events? Nudges the pointer and puts it back.
        let w = UserWatcher(), hands = Hands(), p = CGEvent(source: nil)!.location
        w.start()
        for _ in 0..<3 { await hands.move(to: CGPoint(x: p.x + 60, y: p.y)); await hands.move(to: p) }
        try? await Task.sleep(for: .milliseconds(200))
        out += "own moves recognised \(w.ownSeen), counted as user \(w.userSeen)\n"
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
        exit(0)
    }

    /// Plays clips through the real voice pipeline at normal speed, without the microphone.
    static func voice(_ clips: [String], to path: String) async {
        let v = Voice()
        var out = "", ended = Date(), got = 0
        v.onProblem = { out += "problem \($0)\n" }
        v.onRequest = { out += String(format: "%+.2fs after speech: %@\n", Date().timeIntervalSince(ended), $0); got += 1 }
        guard await v.prepare() else { try? out.write(toFile: path, atomically: true, encoding: .utf8); exit(1) }
        for c in clips {
            guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: c)) else { continue }
            let format = f.processingFormat, n = AVAudioFrameCount(format.sampleRate * 0.03)
            func send(_ b: AVAudioPCMBuffer) async { v.pushForTest(b); try? await Task.sleep(for: .milliseconds(29)) }
            var last = Date()
            while f.framePosition < f.length, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n), (try? f.read(into: b, frameCount: n)) != nil {
                await send(b)
                var peak: Float = 0
                for i in 0..<Int(b.frameLength) { peak = max(peak, abs(b.floatChannelData![0][i])) }
                if peak > 0.02 { last = Date(); ended = last }
            }
            let before = got
            for _ in 0..<80 {
                let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
                b.frameLength = n
                for i in 0..<Int(n) { b.floatChannelData![0][i] = Float.random(in: -0.002...0.002) }
                await send(b)
                if got > before && Date().timeIntervalSince(last) > 1 { break }
            }
        }
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
        exit(0)
    }
}
