import Foundation
import AVFoundation
import Speech

/// Dictation for quick capture. Listens on the default mic and streams what you say as text.
/// Uses Apple's on-device recognizer where the language supports it, so audio stays on the Mac.
@MainActor
final class VoiceInput: ObservableObject {
    static let shared = VoiceInput()

    @Published private(set) var listening = false
    /// Everything recognised since `start()`.
    @Published private(set) var transcript = ""
    /// Mic level, 0...1, for the small meter.
    @Published private(set) var level: Float = 0
    /// Set when access is missing or the recognizer fails.
    @Published var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Bumped on every start/stop so late callbacks from an old session are ignored.
    private var session = 0
    private var tapped = false

    /// Settings toggle: start listening as soon as quick capture opens.
    static var autoVoice: Bool {
        get { UserDefaults.standard.bool(forKey: "autoVoice") }
        set { UserDefaults.standard.set(newValue, forKey: "autoVoice") }
    }
    /// "" follows the system language; otherwise a locale id such as en-GB or de-DE.
    static var language: String {
        get { UserDefaults.standard.string(forKey: "voiceLanguage") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "voiceLanguage") }
    }

    func toggle() { listening ? stop() : start() }

    func start() {
        guard !listening else { return }
        problem = nil
        transcript = ""
        session += 1
        let mine = session
        listening = true    // show the meter straight away; access checks follow
        Self.authorize { [weak self] ok, why in
            guard let self, self.session == mine else { return }
            if ok { self.begin(mine) } else { self.fail(why) }
        }
    }

    func stop() {
        session += 1
        guard listening || tapped || task != nil else { return }
        if engine.isRunning { engine.stop() }
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        listening = false
        level = 0
    }

    private func fail(_ why: String) {
        stop()
        problem = why
    }

    private func begin(_ mine: Int) {
        let locale = Self.language.isEmpty ? Locale.current : Locale(identifier: Self.language)
        guard let rec = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), rec.isAvailable else {
            return fail("Speech recognition isn't available right now")
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return fail("No microphone found") }
        if tapped { input.removeTap(onBus: 0) }
        tapped = true
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            req.append(buffer)
            let lvl = Self.rms(buffer)
            Task { @MainActor in
                guard let self, self.session == mine else { return }
                self.level = self.level * 0.6 + lvl * 0.4
            }
        }
        engine.prepare()
        do { try engine.start() } catch { return fail("Couldn't start the microphone") }

        task = rec.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let done = error != nil || (result?.isFinal ?? false)
            Task { @MainActor in
                guard let self, self.session == mine else { return }
                if let text { self.transcript = text }
                if done { self.stop() }
            }
        }
    }

    /// Loudness of one buffer, mapped to 0...1 for the meter.
    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += ch[i] * ch[i] }
        let db = 20 * log10(max(sqrt(sum / Float(n)), 0.000_01))
        return max(0, min(1, (db + 55) / 45))   // about -55 dB (quiet room) to -10 dB (speaking up close)
    }

    /// Asks for speech recognition, then the microphone. Calls back on the main queue.
    private static func authorize(_ done: @escaping @MainActor (Bool, String) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                Task { @MainActor in done(false, "Allow Speech Recognition for \(Brand.name) in System Settings › Privacy") }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in
                    done(ok, ok ? "" : "Allow the Microphone for \(Brand.name) in System Settings › Privacy")
                }
            }
        }
    }
}
