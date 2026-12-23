import AppKit
import ClaudeDiveCore
import ScreenCaptureKit
import CoreImage
import Vision

/// A live feed of one display. Keeps only the newest frame, in memory, and notes when
/// the picture last changed so steps can wait exactly as long as the app needs.
final class ScreenEye: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Enough to read small text. Above 2000 the API refuses longer conversations.
    static let longEdge: CGFloat = 1920
    private let queue = DispatchQueue(label: "claudedive.frames", qos: .userInteractive)
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var lastChange = Date.distantPast
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private(set) var displayID: CGDirectDisplayID = 0
    private(set) var pixels = CGSize.zero

    var isRunning: Bool { lock.withLock { stream != nil } }

    func start(_ id: CGDirectDisplayID) async throws {
        if isRunning && id == displayID { return }
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
            throw DiveError("No display to look at")
        }
        // Claude never sees this app's own bar, glow or marks.
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        // Retina screens have more pixels than points, so use them.
        let scale = min(CGFloat(filter.pointPixelScale), Self.longEdge / CGFloat(max(display.width, display.height)))
        let c = SCStreamConfiguration()
        c.width = Int(CGFloat(display.width) * scale)
        c.height = Int(CGFloat(display.height) * scale)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.queueDepth = 4
        c.showsCursor = false
        let s = SCStream(filter: filter, configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        lock.withLock { stream = s; latest = nil; motion = Motion(size: CGSize(width: c.width, height: c.height)) }
        self.filter = filter
        displayID = display.displayID
        pixels = CGSize(width: c.width, height: c.height)
        for _ in 0..<100 where lock.withLock({ latest == nil }) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func stop() async {
        let s = lock.withLock { let s = stream; stream = nil; latest = nil; return s }
        try? await s?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buf = sb.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        // Skips a blinking caret (too thin); Motion sorts out videos and games.
        let rects = (info[.dirtyRects] as? [Any] ?? []).compactMap { ($0 as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            latest = buf
            motion.changed(rects, at: now)
            if rects.contains(where: { $0.width > 5 && $0.height > 5 }) { lastChange = Date() }
            for r in rects { extent = CGSize(width: max(extent.width, r.maxX), height: max(extent.height, r.maxY)) }
        }
    }
    private var motion = Motion(size: CGSize(width: 1, height: 1))
    private(set) var extent = CGSize.zero

    func ignoreCurrentMotion() { lock.withLock { motion.ignoreCurrentMotion(at: ProcessInfo.processInfo.systemUptime) } }
    func lastChange(in areas: [CGRect]?) -> Double { lock.withLock { motion.lastChange(in: areas) } }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { self.stream = nil; latest = nil }
    }

    /// Waits until the app being used has been still for `quiet`, at most `limit`. `areas` gives its windows,
    /// asked again each time because menus and dialogs are new windows. Returns whether anything changed since `since`.
    func settle(since: Double, minimum: Double, quiet: Double, limit: Double, expecting: Double = 0, areas: () -> [CGRect]?) async -> Bool {
        let begin = ProcessInfo.processInfo.systemUptime
        while true {
            let change = lastChange(in: areas()), now = ProcessInfo.processInfo.systemUptime
            // Nothing yet: a slow button or page may still be about to react.
            if change <= since, now < begin + max(minimum, expecting) {
                try? await Task.sleep(for: .milliseconds(12), tolerance: .zero)
                continue
            }
            // Sleep exactly until the earliest moment it could be settled, instead of polling.
            let due = min(begin + limit, max(begin + minimum, change + quiet))
            if now >= due { return change > since || lastChange(in: nil) > since }
            try? await Task.sleep(for: .seconds(due - now), tolerance: .zero)
        }
    }

    /// A sharp close-up of part of the display, in points from its top left.
    func closeUp(_ r: CGRect) async -> Data? {
        guard let filter else { return nil }
        let c = SCStreamConfiguration(), k = min(3, 1400 / max(r.width, r.height))
        c.sourceRect = r
        c.width = Int(r.width * k); c.height = Int(r.height * k)
        c.showsCursor = false
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: c) else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// Text visible in the latest frame, with boxes in frame pixels from the top left.
    /// The first recognition loads a model and takes seconds, so get that over with at launch.
    static func warmUpText() {
        let c = CGContext(data: nil, width: 240, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 240, height: 60))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        ("Ready" as NSString).draw(at: NSPoint(x: 20, y: 15), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
        NSGraphicsContext.current = nil
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = false
        r.recognitionLanguages = languages
        if let i = c.makeImage() { try? VNImageRequestHandler(cgImage: i).perform([r]) }
    }

    /// Reuses the last answer while the picture hasn't changed. `area` is in frame pixels.
    func recognizeText(in area: CGRect? = nil, fast: Bool = false) -> [(String, CGRect)] {
        guard let (buf, stamp) = lock.withLock({ latest.map { ($0, lastChange) } }) else { return [] }
        if let r = lock.withLock({ lastRead }), r.stamp == stamp, r.area == area, r.fast == fast { return r.found }
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = fast ? .fast : .accurate
        r.usesLanguageCorrection = false
        if !fast { r.recognitionLanguages = Self.languages }
        let w = CGFloat(CVPixelBufferGetWidth(buf)), h = CGFloat(CVPixelBufferGetHeight(buf))
        // Results are reported relative to this region, so map them back to the whole frame below.
        var roi = CGRect(x: 0, y: 0, width: 1, height: 1)
        if let area {
            let a = area.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            if a.width > 40, a.height > 40 { roi = CGRect(x: a.minX / w, y: 1 - a.maxY / h, width: a.width / w, height: a.height / h) }
        }
        r.regionOfInterest = roi
        try? VNImageRequestHandler(cvPixelBuffer: buf).perform([r])
        let found: [(String, CGRect)] = (r.results ?? []).compactMap { o in
            guard let t = o.topCandidates(1).first, t.confidence > 0.3 else { return nil }
            let q = o.boundingBox
            let b = CGRect(x: roi.minX + q.minX * roi.width, y: roi.minY + q.minY * roi.height, width: q.width * roi.width, height: q.height * roi.height)
            return (t.string, CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
        }
        lock.withLock { lastRead = (stamp, area, fast, found) }
        return found
    }
    private var lastRead: (stamp: Date, area: CGRect?, fast: Bool, found: [(String, CGRect)])?
    private static let languages: [String] = Array(Locale.preferredLanguages.filter { !$0.hasPrefix("en") }.prefix(1)) + ["en-US"]

    func jpeg() -> Data? {
        guard let buf = lock.withLock({ latest }) else { return nil }
        return ci.jpegRepresentation(of: CIImage(cvPixelBuffer: buf), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.72])
    }
}

struct DiveError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}
