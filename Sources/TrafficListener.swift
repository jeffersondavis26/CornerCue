import AVFoundation
import SoundAnalysis

/// Listens through the microphone for traffic sounds, using Apple's on-device sound classifier.
/// Nothing is recorded or saved; audio is analyzed in memory and thrown away.
@MainActor
final class TrafficListener: NSObject, ObservableObject {
    static let vehicleLabels: Set<String> = ["car_passing_by", "traffic_noise", "truck", "bus", "motorcycle", "race_car",
                                             "engine", "engine_idling", "engine_accelerating_revving", "engine_starting",
                                             "car_horn", "air_horn", "vehicle_skidding", "reverse_beeps"]
    static let sirenLabels: Set<String> = ["siren", "emergency_vehicle", "police_siren", "ambulance_siren", "fire_engine_siren"]
    static let trainLabels: Set<String> = ["train", "rail_transport", "train_horn", "train_whistle", "railroad_car", "train_wheels_squealing"]

    struct Sample { let time: Date; let vehicle: Double; let siren: Double; let train: Double }

    @Published private(set) var isListening = false
    /// Called when a siren or train is heard (once a minute at most per kind).
    var onAlert: ((String) -> Void)?
    /// While true (the app is speaking or chiming), results are ignored so the app doesn't hear itself.
    var muted = false

    private let engine = AVAudioEngine()
    private var analyzer: SNAudioStreamAnalyzer?
    private let queue = DispatchQueue(label: "traffic.analysis")
    private var samples: [Sample] = []
    private var lastAlert: [String: Date] = [:]

    static var permitted: Bool { AVAudioApplication.shared.recordPermission == .granted }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() {
        guard !isListening, Self.permitted else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }
        let analyzer = SNAudioStreamAnalyzer(format: format)
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48000)
            request.overlapFactor = 0.5
            try analyzer.add(request, withObserver: self)
        } catch { return }
        self.analyzer = analyzer
        input.installTap(onBus: 0, bufferSize: 8192, format: format) { [queue] buffer, when in
            queue.async { analyzer.analyze(buffer, atAudioFramePosition: when.sampleTime) }
        }
        do {
            try engine.start()
            isListening = true
        } catch {
            input.removeTap(onBus: 0)
            self.analyzer = nil
        }
    }

    func stop() {
        guard isListening else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        analyzer?.removeAllRequests()
        analyzer = nil
        samples.removeAll()
        isListening = false
    }

    /// A short spoken summary of the last 10 seconds, or nil if not listening or too little heard yet.
    func summary() -> String? {
        let recent = samples.filter { Date().timeIntervalSince($0.time) <= 10 }
        guard isListening, recent.count >= 3 else { return nil }
        let busy = Double(recent.filter { $0.vehicle >= 0.3 }.count) / Double(recent.count)
        var s: String
        if busy >= 0.6 { s = "Microphone hears steady traffic." }
        else if busy >= 0.2 { s = "Microphone hears some traffic." }
        else { s = "Microphone hears little traffic." }
        if recent.contains(where: { $0.siren >= 0.4 }) { s += " Siren heard." }
        if recent.contains(where: { $0.train >= 0.4 }) { s += " Train heard." }
        return s
    }

    fileprivate func add(_ result: SNClassificationResult) {
        guard !muted else { return }
        func score(_ labels: Set<String>) -> Double {
            // Apple spreads confidence across related labels, so add them up.
            min(1, result.classifications.filter { labels.contains($0.identifier) }.map(\.confidence).reduce(0, +))
        }
        let s = Sample(time: Date(), vehicle: score(Self.vehicleLabels), siren: score(Self.sirenLabels), train: score(Self.trainLabels))
        samples.append(s)
        samples.removeAll { Date().timeIntervalSince($0.time) > 30 }
        if s.siren >= 0.6 { alert("siren", "Siren nearby.") }
        if s.train >= 0.6 { alert("train", "Train sounds nearby.") }
    }

    private func alert(_ kind: String, _ text: String) {
        if let t = lastAlert[kind], Date().timeIntervalSince(t) < 60 { return }
        lastAlert[kind] = Date()
        onAlert?(text)
    }
}

extension TrafficListener: SNResultsObserving {
    nonisolated func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        Task { @MainActor in self.add(r) }
    }
}
