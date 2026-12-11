import ARKit
import AVFoundation
import CoreImage
import UIKit
import Vision

enum CameraMode: String, CaseIterable, Identifiable {
    case all, signal, crosswalk, signs, objects
    var id: String { rawValue }
    var name: String {
        switch self {
        case .all: "Everything"
        case .signal: "Walk Signal"
        case .crosswalk: "Crosswalk Aim"
        case .signs: "Read Signs"
        case .objects: "Cars and Obstacles"
        }
    }
}

/// Uses the camera (and LiDAR when the phone has it) to describe what is in front of you.
/// It reports what it sees. It never says it is safe to cross.
final class CameraAssist: NSObject, ObservableObject, ARSessionDelegate, @unchecked Sendable {
    @Published var running = false
    @Published var status = "Camera off."
    @Published var mode: CameraMode = CameraMode(rawValue: UserDefaults.standard.string(forKey: "cameraMode") ?? "") ?? .all {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "cameraMode"); reset() }
    }

    private let ar = ARSession()
    private let frameQueue = DispatchQueue(label: "cornercue.camera.frames")
    private let workQueue = DispatchQueue(label: "cornercue.camera.work", qos: .userInitiated)
    private let ci = CIContext(options: [.useSoftwareRenderer: false])

    // Touched only on workQueue / frameQueue (serialized by `busy`).
    private var busy = false
    private var lastTick = Date.distantPast
    private var tick = 0
    private var signalHistory: [SignalKind?] = []
    private var stableSignal: SignalKind?
    private var signalLostSince: Date?
    private var lastCountdown: (Int, Date)?
    private var lastAim: (String, Date)?
    private var lastPose: Date = .distantPast
    private var lastObstacle: (Double, Date)?
    private var objectHistory: [Set<String>] = []
    private var crosswalkScores: [Double] = []
    private var lastLens = Date.distantPast
    private var matSeen = 0
    private var lastMat = Date.distantPast
    private var objectSpoken: [String: Date] = [:]
    private var textHistory: Set<String> = []
    private var textSpoken: [String: Date] = [:]

    static var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    @MainActor func toggle() { running ? stop() : start() }

    @MainActor func start() {
        guard Legal.accepted else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "demoCamera") {   // App Store screenshots in the simulator
            running = true; status = "White walk signal. Crosswalk ahead. Lined up."; return
        }
        #endif
        guard Self.isSupported else { return say("This phone can't run the camera helper.", interrupt: true) }
        Task { @MainActor in
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                return say("Camera access is off. Turn it on in Settings, CornerCue.", interrupt: true)
            }
            let config = ARWorldTrackingConfiguration()
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { config.frameSemantics.insert(.sceneDepth) }
            config.isAutoFocusEnabled = true
            frameQueue.async { self.resetState() }
            ar.delegate = self
            ar.delegateQueue = frameQueue
            ar.run(config, options: [.resetTracking])
            running = true
            UIApplication.shared.isIdleTimerDisabled = true
            status = "Camera on: \(mode.name)."
            say("Camera on, \(mode.name). Hold the phone upright at chest height and point it where you want to look. It describes what it sees. It cannot tell you when it is safe to cross.", interrupt: true)
        }
    }

    @MainActor func stop() {
        guard running else { return }
        ar.pause()
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
        status = "Camera off."
        say("Camera off.", interrupt: true)
    }

    private func reset() { frameQueue.async { self.resetState() } }
    private func resetState() {
        signalHistory = []; stableSignal = nil; signalLostSince = nil; lastCountdown = nil
        lastAim = nil; lastObstacle = nil; crosswalkScores = []; matSeen = 0; lastMat = .distantPast; objectHistory = []; objectSpoken = [:]; textHistory = []; textSpoken = [:]
    }

    private func say(_ text: String, interrupt: Bool = false) {
        Task { @MainActor in
            AppModel.shared.session.say(text, interrupt: interrupt)
            self.status = text
        }
    }
    private var speaking: Bool { DispatchQueue.main.sync { MainActor.assumeIsolated { AppModel.shared.session.isSpeaking } } }

    // MARK: Frames

    struct Snapshot {
        var image: CGImage
        var horizonY: Double?
        var referenceAngle: Double?
        var pitch: Double
        var obstacle: Double?      // meters to the nearest thing in your path, LiDAR only
        var hasDepth: Bool
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let now = Date()
        guard !busy, now.timeIntervalSince(lastTick) >= 0.45 else { return }
        if case .notAvailable = frame.camera.trackingState { return }
        lastTick = now
        guard let snap = makeSnapshot(frame) else { return }
        busy = true
        workQueue.async {
            self.analyze(snap)
            self.frameQueue.async { self.busy = false }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        say("The camera stopped. Press Camera to try again.", interrupt: true)
        Task { @MainActor in self.running = false; UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func makeSnapshot(_ frame: ARFrame) -> Snapshot? {
        let cam = frame.camera
        let res = cam.imageResolution
        let portrait = CGSize(width: res.height, height: res.width)
        // Small upright copy of the picture.
        var img = CIImage(cvPixelBuffer: frame.capturedImage).oriented(.right)
        let scale = 1440 / max(portrait.width, portrait.height)
        img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ci.createCGImage(img, from: img.extent) else { return nil }

        let t = cam.transform
        let pos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let back = SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let look = -back
        let pitch = Double(asin(max(-1, min(1, look.y)))) * 180 / .pi
        var fwd = SIMD3<Float>(look.x, 0, look.z)
        let fl = simd_length(fwd)
        guard fl > 0.1 else {
            return Snapshot(image: cg, horizonY: nil, referenceAngle: nil, pitch: pitch, obstacle: nil, hasDepth: frame.sceneDepth != nil)
        }
        fwd /= fl
        let right = SIMD3<Float>(-fwd.z, 0, fwd.x)
        func project(_ p: SIMD3<Float>) -> CGPoint? {
            // Only points in front of the camera.
            guard simd_dot(p - pos, look) > 0.1 else { return nil }
            let v = cam.projectPoint(p, orientation: .portrait, viewportSize: portrait)
            return CGPoint(x: v.x / portrait.width, y: v.y / portrait.height)
        }
        let horizon = project(pos + fwd * 200).map { Double($0.y) }
        var reference: Double?
        let ground = pos.y - 1.3
        let mid = SIMD3<Float>(pos.x, ground, pos.z) + fwd * 4
        if let a = project(mid - right), let b = project(mid + right) {
            reference = atan2(Double(b.y - a.y) * portrait.height, Double(b.x - a.x) * portrait.width) * 180 / .pi
        }
        let obstacle = frame.sceneDepth.flatMap { nearestObstacle($0, cam: cam, pos: pos, fwd: fwd, right: right) }
        return Snapshot(image: cg, horizonY: horizon, referenceAngle: reference, pitch: pitch, obstacle: obstacle, hasDepth: frame.sceneDepth != nil)
    }

    /// Distance to the nearest thing in a walking-width path ahead, from LiDAR.
    private func nearestObstacle(_ depth: ARDepthData, cam: ARCamera, pos: SIMD3<Float>, fwd: SIMD3<Float>, right: SIMD3<Float>) -> Double? {
        let map = depth.depthMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(map)
        var conf: UnsafeMutableRawPointer?
        var confRow = 0
        if let c = depth.confidenceMap { CVPixelBufferLockBaseAddress(c, .readOnly); conf = CVPixelBufferGetBaseAddress(c); confRow = CVPixelBufferGetBytesPerRow(c) }
        defer { if let c = depth.confidenceMap { CVPixelBufferUnlockBaseAddress(c, .readOnly) } }

        let K = cam.intrinsics
        let sx = Float(w) / Float(cam.imageResolution.width), sy = Float(h) / Float(cam.imageResolution.height)
        let fx = K[0][0] * sx, fy = K[1][1] * sy, cx = K[2][0] * sx, cy = K[2][1] * sy
        let T = cam.transform
        var pts: [(fwd: Float, lat: Float, y: Float)] = []
        pts.reserveCapacity(w * h / 4)
        for v in stride(from: 0, to: h, by: 2) {
            let row = base.advanced(by: v * rowBytes).assumingMemoryBound(to: Float32.self)
            for u in stride(from: 0, to: w, by: 2) {
                let d = row[u]
                guard d > 0.15, d < 4 else { continue }
                if let conf, conf.advanced(by: v * confRow + u).load(as: UInt8.self) < 2 { continue }
                let xc = (Float(u) - cx) * d / fx, yc = (Float(v) - cy) * d / fy
                let world = T * SIMD4<Float>(xc, -yc, -d, 1)
                let rel = SIMD3<Float>(world.x, world.y, world.z) - pos
                pts.append((simd_dot(rel, fwd), simd_dot(rel, right), world.y))
            }
        }
        // Ground: the low points a few steps ahead.
        var near = pts.filter { $0.fwd > 1 && $0.fwd < 3.5 && abs($0.lat) < 1 }.map(\.y)
        var ground = pos.y - 1.3
        if near.count > 50 {
            near.sort()
            let g = near[near.count / 10]
            if g > pos.y - 1.9 && g < pos.y - 0.7 { ground = g }
        }
        var hits = pts.filter { $0.fwd > 0.2 && $0.fwd < 3.0 && abs($0.lat) < 0.45 && $0.y - ground > 0.25 && $0.y - ground < 2.0 }.map(\.fwd)
        guard hits.count >= 15 else { return nil }
        hits.sort()
        return Double(hits[min(hits.count - 1, 8)])
    }

    // MARK: Analysis

    private func analyze(_ s: Snapshot) {
        tick += 1
        let m = DispatchQueue.main.sync { mode }
        let all = m == .all

        // Phone pose hints.
        if Date().timeIntervalSince(lastPose) > 12 {
            if s.pitch < -55 { lastPose = Date(); say("Raise the phone. It is pointing at the ground."); return }
            if s.pitch > 45 { lastPose = Date(); say("Lower the phone a little."); return }
        }

        if lensBlocked(s) { return }
        if all || m == .objects { obstacles(s) }
        if all || m == .crosswalk { tactile(s) }
        if all || m == .signal { signal(s) }
        if all || m == .crosswalk { crosswalk(s, quiet: all) }
        if (all && tick % 2 == 0) || m == .objects { objects(s, quiet: all) }
        if (all && tick % 4 == 1) || (m == .signs && tick % 3 == 0) { signs(s, bigOnly: all) }
    }

    /// Warns when a finger or case edge covers part of the lens.
    private func lensBlocked(_ s: Snapshot) -> Bool {
        guard let p = Pixels(s.image, maxSide: 320), let where_ = LensCheck.blocked(p) else { return false }
        record(s, note: "lens \(where_)")
        if Date().timeIntervalSince(lastLens) > 12 {
            lastLens = Date()
            say("Finger over the camera, \(where_).", interrupt: true)
        }
        return false   // keep looking; the rest of the picture may still be useful
    }

    /// The bumpy warning mat at the bottom of a curb ramp.
    private func tactile(_ s: Snapshot) {
        guard let p = Pixels(s.image, maxSide: 480) else { return }
        let top = min(0.8, max(0.3, (s.horizonY ?? 0.4) + 0.05))
        guard let t = TactileDetector.detect(p, groundTop: top) else { matSeen = 0; return }
        record(s, note: String(format: "mat x %.2f share %.3f", t.centerX, t.share))
        matSeen += 1
        guard matSeen >= 2, Date().timeIntervalSince(lastMat) > 10 else { return }
        lastMat = Date()
        let side = t.centerX < 0.3 ? " on your left" : t.centerX > 0.7 ? " on your right" : " ahead"
        say("Tactile mat\(side).")
    }

    private func obstacles(_ s: Snapshot) {
        guard let d = s.obstacle else { return }
        let now = Date()
        let feet = Int((d * 3.28084).rounded())
        if d < 1.0 {
            if let (last, t) = lastObstacle, now.timeIntervalSince(t) < 2.5, abs(last - d) < 0.4 { return }
            lastObstacle = (d, now)
            DispatchQueue.main.async { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
            say("Close. \(max(1, feet)) feet.", interrupt: true)
        } else if d < 2.5 {
            if let (last, t) = lastObstacle, now.timeIntervalSince(t) < 5, abs(last - d) < 0.7 { return }
            lastObstacle = (d, now)
            say("Something ahead, \(feet) feet.")
        }
    }

    private func signal(_ s: Snapshot) {
        // Signals sit above the horizon; look there at full detail so distant ones are big enough.
        let cut = min(0.9, max(0.3, (s.horizonY ?? 0.6) + 0.03))
        let cropH = Int(Double(s.image.height) * cut)
        guard let crop = s.image.cropping(to: CGRect(x: 0, y: 0, width: s.image.width, height: cropH)),
              let p = Pixels(crop, maxSide: max(crop.width, crop.height)) else { return }
        let blobs = SignalDetector.detect(p, horizonY: nil).map { b -> SignalBlob in
            var b = b
            b.box = CGRect(x: b.box.minX, y: b.box.minY * cut, width: b.box.width, height: b.box.height * cut)
            return b
        }
        record(s, note: "signal " + blobs.prefix(3).map { "\($0.kind.rawValue) \(String(format: "%.2f", $0.score)) \(String(format: "%.2f,%.2f", $0.box.midX, $0.box.midY))" }.joined(separator: "; "))
        let top = blobs.first
        signalHistory.append(top?.kind)
        if signalHistory.count > 3 { signalHistory.removeFirst() }
        let counts = Dictionary(grouping: signalHistory.compactMap { $0 }, by: { $0 }).mapValues(\.count)
        let now = Date()
        if let (kind, n) = counts.max(by: { $0.value < $1.value }), n >= 2 {
            signalLostSince = nil
            if kind != stableSignal {
                stableSignal = kind
                say(kind == .walk ? "White walk signal." : "Orange hand signal.", interrupt: true)
                DispatchQueue.main.async { UIImpactFeedbackGenerator(style: kind == .walk ? .light : .rigid).impactOccurred() }
            }
            if let b = top, tick % 2 == 0, let n = countdown(near: b.box, in: s.image) {
                if lastCountdown == nil || lastCountdown!.0 != n && now.timeIntervalSince(lastCountdown!.1) > 2.5 {
                    lastCountdown = (n, now)
                    if !speaking { say("\(n)") }
                }
            }
        } else if stableSignal != nil {
            if signalLostSince == nil { signalLostSince = now }
            if now.timeIntervalSince(signalLostSince!) > 4 {
                stableSignal = nil; signalLostSince = nil
                say("Signal out of view.")
            }
        }
    }

    /// Reads countdown numbers next to the signal.
    private func countdown(near box: CGRect, in image: CGImage) -> Int? {
        let roi = CGRect(x: box.minX - box.width * 2.5, y: box.minY - box.height * 1.2,
                         width: box.width * 6, height: box.height * 3.6)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !roi.isNull, roi.width > 0.01, roi.height > 0.01 else { return nil }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.regionOfInterest = CGRect(x: roi.minX, y: 1 - roi.maxY, width: roi.width, height: roi.height)
        try? VNImageRequestHandler(cgImage: image).perform([req])
        for o in req.results ?? [] {
            guard let c = o.topCandidates(1).first, c.confidence > 0.4 else { continue }
            let t = c.string.trimmingCharacters(in: .whitespaces)
            if t.count <= 2, let n = Int(t), n > 0, n < 100 { return n }
        }
        return nil
    }

    private func crosswalk(_ s: Snapshot, quiet: Bool) {
        guard let p = Pixels(s.image, maxSide: 160) else { return }
        let top = min(0.8, max(0.3, (s.horizonY ?? 0.35) + 0.05))
        let req = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: s.image).perform([req])
        let scores = Dictionary((req.results ?? []).map { ($0.identifier, Double($0.confidence)) }, uniquingKeysWith: max)
        let cw = scores["crosswalk"] ?? 0, walkway = scores["sidewalk"] ?? 0
        crosswalkScores.append(cw)
        if crosswalkScores.count > 3 { crosswalkScores.removeFirst() }
        let r = CrosswalkDetector.detect(p, topY: top)
        record(s, note: String(format: "crosswalk cls %.2f sidewalk %.2f stripes %@", cw, walkway, r.map { String(format: "%.2f %.2f %.1f", $0.centerX, $0.coverage, $0.angle ?? 99) } ?? "none"))
        // Stripes alone can be sidewalk joints or a fence; the scene must also look like a crosswalk.
        guard let r, (crosswalkScores.max() ?? 0) >= 0.15, cw >= walkway * 0.5 else { return }
        var words: String
        if let a = r.angle, let ref = s.referenceAngle {
            let diff = a - ref
            if diff < -2 { words = "Turn left a little." }
            else if diff > 2 { words = "Turn right a little." }
            else { words = "Lined up." }
        } else { words = "" }
        let side: String
        if r.centerX < 0.3 { side = "Crosswalk on your left." }
        else if r.centerX > 0.7 { side = "Crosswalk on your right." }
        else { side = "Crosswalk ahead." }
        let phrase = [side, words].filter { !$0.isEmpty }.joined(separator: " ")
        let now = Date()
        let gap: Double = quiet ? 6 : 2.5
        if let (last, t) = lastAim, (last == phrase && now.timeIntervalSince(t) < gap * 2) || now.timeIntervalSince(t) < gap { return }
        if speaking { return }
        lastAim = (phrase, now)
        say(phrase)
    }

    private static let vehicles: [String: String] = [
        "car": "car", "sportscar": "car", "police_car": "police car", "van": "van", "bus": "bus",
        "truck": "truck", "semi_truck": "truck", "firetruck": "fire truck", "motorcycle": "motorcycle",
        "bicycle": "bicycle", "scooter": "scooter", "streetcar": "streetcar",
    ]
    private static let things: [String: String] = [
        "people": "person", "stroller": "stroller", "dog": "dog", "pole": "pole", "hydrant": "fire hydrant",
        "bench": "bench", "stairs": "stairs", "shopping_cart": "cart", "road_safety_equipment": "cone or barrier",
    ]

    private func objects(_ s: Snapshot, quiet: Bool) {
        let req = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: s.image).perform([req])
        var found = Set<String>()
        for o in req.results ?? [] where o.confidence > 0.35 {
            if let v = Self.vehicles[o.identifier] { found.insert("\(v) approaching") }
            else if let t = Self.things[o.identifier] { found.insert("\(t) nearby") }
        }
        record(s, note: "objects " + found.sorted().joined(separator: ", "))
        objectHistory.append(found)
        if objectHistory.count > 2 { objectHistory.removeFirst() }
        guard objectHistory.count == 2 else { return }
        let stable = objectHistory[0].intersection(objectHistory[1])
        let now = Date()
        let cooldown: Double = quiet ? 15 : 8
        var phrases: [String] = []
        for item in stable.sorted(by: { ($0.hasSuffix("approaching") ? 0 : 1, $0) < ($1.hasSuffix("approaching") ? 0 : 1, $1) }) {
            if let t = objectSpoken[item], now.timeIntervalSince(t) < cooldown { continue }
            objectSpoken[item] = now
            phrases.append(item.prefix(1).uppercased() + item.dropFirst() + ".")
        }
        if !phrases.isEmpty && !speaking { say(phrases.prefix(3).joined(separator: " ")) }
    }

    // MARK: Test recording (debug builds only)

    private var recordedTick = -1
    private var recordCount = 0
    /// Saves the analyzed picture and what was found, so real street frames can be checked later.
    private func record(_ s: Snapshot, note: String) {
        #if DEBUG
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("frames", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = String(format: "%05d", tick)
        if recordedTick != tick, tick % 2 == 0 {
            recordedTick = tick
            recordCount += 1
            let ui = UIImage(cgImage: s.image)
            try? ui.jpegData(compressionQuality: 0.6)?.write(to: dir.appendingPathComponent(name + ".jpg"))
            // Keep the newest 400 pictures.
            if recordCount % 50 == 0, let files = try? fm.contentsOfDirectory(atPath: dir.path).filter({ $0.hasSuffix(".jpg") }).sorted(), files.count > 400 {
                for f in files.prefix(files.count - 400) { try? fm.removeItem(at: dir.appendingPathComponent(f)) }
            }
        }
        let line = String(format: "%@ %@ hz=%.2f ref=%.1f pitch=%.0f obst=%@ %@\n", name, ISO8601DateFormatter().string(from: Date()),
                          s.horizonY ?? -1, s.referenceAngle ?? 99, s.pitch, s.obstacle.map { String(format: "%.2f", $0) } ?? "-", note)
        let log = dir.appendingPathComponent("log.txt")
        if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: log) }
        #endif
    }

    private func signs(_ s: Snapshot, bigOnly: Bool) {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.minimumTextHeight = bigOnly ? 0.04 : 0.02
        try? VNImageRequestHandler(cgImage: s.image).perform([req])
        let lines = (req.results ?? [])
            .compactMap { o -> (String, CGFloat)? in
                guard let c = o.topCandidates(1).first, c.confidence >= 0.5 else { return nil }
                let t = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard t.count >= 2, t.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
                return (t, o.boundingBox.height)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(5)
            .map(\.0)
        let keys = Set(lines.map { $0.lowercased() })
        defer { textHistory = keys }
        let now = Date()
        let fresh = lines.filter { textHistory.contains($0.lowercased()) && (textSpoken[$0.lowercased()].map { now.timeIntervalSince($0) > 45 } ?? true) }
        guard !fresh.isEmpty, !speaking else { return }
        for l in fresh { textSpoken[l.lowercased()] = now }
        say("Text: " + fresh.prefix(3).joined(separator: ". ") + ".")
    }
}
