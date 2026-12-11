import AVFoundation
import AudioToolbox

/// Non-speech cues: vibration patterns and a direction chime.
///
/// Vibration uses the system vibrate (it works with the screen locked and the phone in a pocket,
/// where finer haptics are not allowed). Patterns are counted pulses:
///   1 long pulse   = stop or yield sign
///   2 pulses       = traffic signals
///   3 quick pulses = no signals or signs mapped (take extra care)
///   4 slow pulses  = railroad or tram crossing
@MainActor
final class Cues {
    enum Pattern: String, CaseIterable {
        case signals, stopSign, uncontrolled, railroad

        var pulses: Int {
            switch self {
            case .stopSign: 1
            case .signals: 2
            case .uncontrolled: 3
            case .railroad: 4
            }
        }
        var gap: Double { self == .uncontrolled ? 0.45 : self == .railroad ? 0.8 : 0.7 }
        var label: String {
            switch self {
            case .signals: "Traffic signals: 2 pulses"
            case .stopSign: "Stop or yield sign: 1 pulse"
            case .uncontrolled: "No signals or signs: 3 quick pulses"
            case .railroad: "Railroad crossing: 4 slow pulses"
            }
        }

        static func of(_ x: Intersection) -> Pattern {
            if x.hasSignals { return .signals }
            if x.allWayStop || !x.stopStreets.isEmpty || !x.yieldStreets.isEmpty { return .stopSign }
            return .uncontrolled
        }
    }

    static let shared = Cues()

    private let engine = AVAudioEngine()
    private let environment = AVAudioEnvironmentNode()
    private let player = AVAudioPlayerNode()
    private var chime: AVAudioPCMBuffer?

    private init() {}

    // MARK: Vibration

    func vibrate(_ p: Pattern) {
        for i in 0..<p.pulses {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * p.gap) {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
    }

    /// How long the pattern takes, so speech can wait for it.
    func duration(_ p: Pattern) -> Double { Double(p.pulses - 1) * p.gap + 0.5 }

    // MARK: Direction chime

    /// Plays a short chime that seems to come from `azimuth` degrees (0 = straight ahead, 90 = right).
    /// With AirPods or other headphones it sounds like it comes from the corner's direction.
    func chime(azimuth: Double, distance: Double) {
        setUpAudio()
        guard let chime, engine.isRunning else { return }
        let a = azimuth * .pi / 180
        let d = Float(max(2, min(10, distance / 4)))   // compress so far corners are still audible
        player.position = AVAudio3DPoint(x: Float(sin(a)) * d, y: 0, z: -Float(cos(a)) * d)
        player.scheduleBuffer(chime, at: nil, options: .interrupts)
        player.play()
    }

    private func setUpAudio() {
        if engine.isRunning { return }
        if chime == nil {
            engine.attach(environment)
            engine.attach(player)
            let mono = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            engine.connect(player, to: environment, format: mono)
            engine.connect(environment, to: engine.mainMixerNode, format: nil)
            player.renderingAlgorithm = .HRTFHQ
            player.reverbBlend = 0.1
            environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
            environment.distanceAttenuationParameters.referenceDistance = 2
            environment.distanceAttenuationParameters.maximumDistance = 30
            if #available(iOS 18.0, *) { environment.isListenerHeadTrackingEnabled = true }
            chime = Self.makeChime(format: mono)
        }
        try? engine.start()
    }

    /// Two soft bell tones, rising, synthesized so there are no sound files to ship.
    private static func makeChime(format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let length = 0.55
        let frames = AVAudioFrameCount(sr * length)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buf.frameLength = frames
        let out = buf.floatChannelData![0]
        let notes: [(start: Double, freq: Double)] = [(0, 880), (0.16, 1318.5)]
        for i in 0..<Int(frames) {
            let t = Double(i) / sr
            var v = 0.0
            for n in notes where t >= n.start {
                let u = t - n.start
                let env = min(1, u / 0.005) * exp(-u * 9)
                v += env * (sin(2 * .pi * n.freq * u) + 0.3 * sin(2 * .pi * n.freq * 2.01 * u))
            }
            out[i] = Float(v * 0.35)
        }
        return buf
    }
}
