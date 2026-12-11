import AVFoundation
import AudioToolbox
import Speech

/// The in-app Speak button: listens for one command, like "take me home".
@MainActor
final class VoiceCommands: ObservableObject {
    @Published private(set) var isListening = false

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var heard = ""
    private var silence: Task<Void, Never>?
    private var model: AppModel { .shared }

    func listen() {
        if isListening { finish(); return }
        Task {
            let speechOK = await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
            }
            guard speechOK else { return say("Speech recognition is off. Turn it on in Settings, Privacy, Speech Recognition.") }
            guard await AVAudioApplication.requestRecordPermission() else {
                return say("Microphone access is off. Turn it on in Settings, Privacy, Microphone.")
            }
            begin()
        }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else { return say("Speech recognition isn't available right now.") }
        model.session.traffic.stop()   // one microphone user at a time
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .duckOthers])
        try? s.setActive(true)

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        req.contextualStrings = ["take me home", "take me to", "save this place as", "stop directions", "where am I"]
            + model.places.places.map(\.name)
        request = req
        heard = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return say("The microphone isn't available.") }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in req.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            return say("The microphone isn't available.")
        }
        AudioServicesPlaySystemSound(1113)   // start tone
        isListening = true
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if let text { self.heard = text; self.waitForSilence(1.5) }
                if final || error != nil { self.finish() }
            }
        }
        waitForSilence(7)   // give up if nothing is said
    }

    private func waitForSilence(_ seconds: Double) {
        silence?.cancel()
        silence = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { finish() }
        }
    }

    private func finish() {
        guard isListening else { return }
        isListening = false
        silence?.cancel()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        request?.endAudio()
        task?.cancel()
        request = nil; task = nil
        AudioServicesPlaySystemSound(1114)   // end tone
        model.session.resumeAudio()
        handle(heard)
    }

    /// Understands a spoken command and does it.
    func handle(_ spoken: String) {
        let t = spoken.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let s = model.session
        guard !t.isEmpty else { return say("I didn't hear anything. Try saying: take me home.") }

        func after(_ prefixes: [String]) -> String? {
            for p in prefixes where t.hasPrefix(p) {
                return String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }

        if (t.contains("share") || t.contains("send")) && t.contains("location") { return model.share.shareLocation() }
        if t.contains("bus stop") || t.contains("bus") { return s.nearestBusStop() }
        let cam = model.camera
        if t.contains("camera") && (t.contains("stop") || t.contains("off") || t.contains("close")) { return cam.stop() }
        if t == "stop" && cam.running { return cam.stop() }
        let camModes: [(CameraMode, [String])] = [
            (.signs, ["read sign", "read the sign", "read text", "read signs"]),
            (.signal, ["walk signal", "the signal", "signal"]),
            (.crosswalk, ["crosswalk", "line me up", "line up"]),
            (.objects, ["obstacle", "cars", "what's in front", "what is in front"]),
            (.all, ["camera", "what do you see", "look around"]),
        ]
        for (m, words) in camModes where words.contains(where: { t.contains($0) }) {
            if m != .all || !cam.running { cam.mode = m }
            if !cam.running { cam.start() } else { say(m.name) }
            return
        }
        if t.contains("stop") && (t.contains("direction") || t.contains("route") || t.contains("navigat")) { return s.stopDirections() }
        if t == "stop" || t.contains("stop walking") { if s.isWalking { s.stop() }; return }
        if t.contains("where am i") { return s.whereAmI() }
        if t.contains("what's ahead") || t.contains("what is ahead") || t.contains("whats ahead") { return s.whatsAhead() }
        if t.contains("repeat") || t.contains("say that again") { return s.repeatLast() }
        if t.contains("how far") || t.contains("next step") || t.contains("next turn") { return s.routeStatus() }
        if t.contains("start walking") { if !s.isWalking { s.start() }; return }
        if t.contains("list") && t.contains("place") || t == "my places" || t.contains("what places") { return listPlaces() }

        if let name = after(["save this place as", "save this location as", "save my location as", "save here as",
                             "save this place", "save this location", "save location as", "save place as", "save as", "save"]) {
            let n = name.hasPrefix("as ") ? String(name.dropFirst(3)) : name
            guard !n.isEmpty else { return say("Say save this place as, then a name. For example: save this place as home.") }
            Task { say(await model.saveHere(as: n.capitalized)) }
            return
        }

        if t.contains("take me home") || t == "go home" || t.contains("directions home") || t.contains("walk home") || t.contains("navigate home") {
            return go("home")
        }
        if let name = after(["take me to", "directions to", "navigate to", "walk me to", "walk to", "go to", "guide me to", "take me"]) {
            return go(name)
        }
        if model.places.find(t) != nil { return go(t) }
        say("Sorry, I heard \(spoken), but I don't know that command. Try: take me home, save this place as, or where am I.")
    }

    private func go(_ name: String) {
        guard let p = model.places.find(name) else {
            let names = model.places.places.map(\.name)
            return say(names.isEmpty
                ? "You have no saved places yet. Say: save this place as home."
                : "I don't have a place called \(name). Your places are \(Describer.list(names)).")
        }
        model.session.navigate(to: p)
    }

    private func listPlaces() {
        let names = model.places.places.map(\.name)
        say(names.isEmpty ? "You have no saved places yet." : "Your places: \(Describer.list(names)).")
    }

    private func say(_ text: String) { model.session.say(text, interrupt: true) }
}
