import AVFoundation
import Carbon.HIToolbox
import MiniClaudeCore
import Speech

// Voice: hold ⌃⌥V (or click the mic in the bubble) and talk. On release, the words become a request:
// "do it …", "document …", "plan …", "team 3 …", "explain …", "fix …" pick that button; anything else is a question.
// Recognition runs on-device when the Mac supports it.

final class VoiceController {
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var transcript = ""
    private let synth = AVSpeechSynthesizer()
    private(set) var listening = false

    var speakAnswers: Bool { UserDefaults.standard.bool(forKey: "speakAnswers") }

    func registerVoiceHotKey() {
        registerHotKey(id: 2, keyCode: kVK_ANSI_V, pressed: { [unowned self] in start() },
                                  released: { [unowned self] in stop() })
    }

    func toggle() { listening ? stop() : start() }

    func start() {
        guard !listening else { return }
        AVCaptureDevice.requestAccess(for: .audio) { micOK in
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async {
                    guard micOK, status == .authorized else {
                        self.notify("Mini Claude needs Microphone and Speech Recognition permission. Turn them on in System Settings → Privacy & Security.")
                        return
                    }
                    self.begin()
                }
            }
        }
    }

    private func begin() {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            notify("Speech recognition isn't available right now.")
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in req.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            notify("Couldn't start the microphone: \(error.localizedDescription)")
            return
        }
        transcript = ""
        request = req
        listening = true
        assist.model.listening = true
        if assist.panel == nil {  // no bubble open: the runner pops out to show it's listening
            runner.begin()
            runner.model.label = "listening…"
        }
        task = recognizer.recognitionTask(with: req) { [weak self] result, _ in
            guard let self, let result else { return }
            DispatchQueue.main.async {
                self.transcript = result.bestTranscription.formattedString
                if assist.panel != nil, case .asking = assist.model.phase { assist.model.request = self.transcript }
            }
        }
    }

    func stop() {
        guard listening else { return }
        listening = false
        assist.model.listening = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        // give the recognizer a moment to finish the last words
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.task?.cancel()
            self.task = nil
            self.request = nil
            runner.model.label = nil
            if assist.panel == nil { runner.end() }
            self.deliver(self.transcript)
        }
    }

    private func deliver(_ text: String) {
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return }
        let parsed = parseSpokenRequest(spoken)
        if assist.panel != nil, case .asking = assist.model.phase {
            // bubble open: fill it in; a spoken button word runs straight away
            assist.model.request = parsed.request
            if parsed.action != .ask || parsed.mode != nil {
                if let mode = parsed.mode { assist.model.mode = mode }
                if let team = parsed.team { assist.model.team = true; assist.model.teamSize = team }
                assist.run(parsed.action)
            }
        } else if !assist.busy {
            assist.runDirect(parsed.request, action: parsed.action, mode: parsed.mode, teamSize: parsed.team, origin: "Voice")
        }
    }

    /// Reads the first couple of sentences of an answer out loud.
    func speak(_ text: String) {
        let plain = text.replacingOccurrences(of: #"[*_`#>\[\]()]"#, with: "", options: .regularExpression)
        let sentences = plain.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let short = sentences.prefix(2).joined(separator: ". ")
        guard !short.isEmpty else { return }
        synth.stopSpeaking(at: .immediate)
        synth.speak(AVSpeechUtterance(string: short))
    }

    private func notify(_ message: String) {
        if assist.panel == nil { assist.trigger() }
        assist.model.phase = .failed(message)
        assist.resize()
    }
}

let voice = VoiceController()
