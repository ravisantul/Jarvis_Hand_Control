import Foundation
import AVFoundation
import Speech

// Toată starea se modifică doar pe firul principal.
final class WakeWordListener: @unchecked Sendable {
    var onWakeWord: ((String) -> Void)? // ce ai spus după „Hey Jarvis”
    var onWakeHeard: (() -> Void)?
    var onStopWord: (() -> Void)?
    var onExitWord: (() -> Void)?
    var onPhrase: ((String, String) -> Void)?
    var onHeard: ((String) -> Void)?
    private var silence: DispatchWorkItem?
    private var isPaused = false
    private var observer: NSObjectProtocol?

    private let engine = AVAudioEngine()
    private var recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    var onUtterance: ((String) -> Void)?
    var onSpeech: ((String) -> Void)? // textul original, netradus

    // Cuvintele românești sunt traduse în comenzile interne.
    private static let romanian = [
        "hei": "hey", "ei": "hey", "iesi": "exit", "iesire": "exit", "opreste": "stop",
        "ajutor": "help", "cap": "head", "ochi": "eye", "ochii": "eye", "mana": "hand", "maini": "hand", "deschide": "open",
        "scrie": "type", "calibreaza": "calibrate", "asta": "this", "acolo": "there",
        "da": "yes", "precizie": "precision", "lupa": "magnifier"
    ]

    static func normalize(_ text: String) -> String {
        text.lowercased().split(separator: " ").map { word -> String in
            let plain = String(word).folding(options: .diacriticInsensitive, locale: Locale(identifier: "ro_RO"))
            return romanian[plain] ?? String(word)
        }.joined(separator: " ")
    }

    var isRomanian: Bool { recognizer?.locale.identifier.hasPrefix("ro") == true }

    // Întoarce false dacă Mac-ul nu recunoaște limba cerută.
    func setRomanian(_ romanian: Bool) -> Bool {
        let next = SFSpeechRecognizer(locale: Locale(identifier: romanian ? "ro-RO" : "en-US"))
        guard let next, next.isAvailable else { return false }
        recognizer = next
        UserDefaults.standard.set(romanian, forKey: "romanian")
        beginSession()
        return true
    }
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var isRunning = false

    func start() {
        SFSpeechRecognizer.requestAuthorization { status in
            AVCaptureDevice.requestAccess(for: .audio) { micGranted in
                DispatchQueue.main.async {
                    guard status == .authorized, micGranted else {
                        print("Lipsesc permisiuni: speech=\(status.rawValue) mic=\(micGranted)")
                        return
                    }
                    self.isRunning = true
                    if UserDefaults.standard.bool(forKey: "romanian"),
                       let saved = SFSpeechRecognizer(locale: Locale(identifier: "ro-RO")) {
                        self.recognizer = saved
                    }
                    // Pornirea camerei poate reconfigura audio; repornim ascultarea.
                    if self.observer == nil {
                        self.observer = NotificationCenter.default.addObserver(
                            forName: .AVAudioEngineConfigurationChange,
                            object: self.engine, queue: .main) { _ in
                            if !self.engine.isRunning { self.beginSession() }
                        }
                    }
                    self.beginSession()
                }
            }
        }
    }

    func stop() {
        isRunning = false
        endSession()
    }

    // Începe o transcriere nouă după o comandă executată imediat.
    func flush() { beginSession() }

    func pause() {
        isPaused = true
        endSession()
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        beginSession()
    }

    private func beginSession() {
        endSession()
        guard isRunning, !isPaused else { return }
        let current = generation

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard let recognizer, recognizer.isAvailable, format.sampleRate > 0 else {
            restart(after: 3, ifStill: current)
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = ["Hey Jarvis", "Stop Jarvis", "Exit", "help", "note", "remember", "quick check", "save profile", "comfort zone", "calibrate gestures",
                                     "privacy", "save layout", "restore layout", "where was I", 
                                     "quiet mode", "draw", "media pause",
                                     "head control", "eye tracking", "hand gestures", "Open", "Type", "Calibrate"]
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.request = request

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            print("Eroare pornire microfon: \(error)")
            restart(after: 3, ifStill: current)
            return
        }

        // Sesiunile lungi pot amuți, așa că le reînnoim periodic.
        restart(after: 55, ifStill: current)

        task = recognizer.recognitionTask(with: request) { result, error in
            let spoken = result?.bestTranscription.formattedString ?? ""
            let raw = spoken.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
            let finished = result?.isFinal == true
            let failure = error?.localizedDescription

            DispatchQueue.main.async {
                // Ignoră răspunsurile de la sesiuni vechi.
                guard current == self.generation else { return }
                let text = self.isRomanian ? Self.normalize(raw) : raw

                self.silence?.cancel()
                let words = text.split(separator: " ")
                let verb = words.first.map(String.init) ?? ""
                let isPhrase = ["type", "open", "calibrate"].contains(verb)

                if !isPhrase, words.contains("exit") {
                    self.onExitWord?()
                    self.beginSession() // altfel „exit” rămâne în transcriere
                } else if !isPhrase, text.contains("stop jarvis") {
                    self.onStopWord?()
                    self.beginSession()
                } else if text.contains("hey jarvis") || text.contains("hi jarvis") {
                    self.onWakeHeard?()
                    // Așteptăm să termini fraza, ca să luăm și întrebarea.
                    let work = DispatchWorkItem {
                        guard current == self.generation else { return }
                        let parts = spoken.split(separator: " ")
                        let index = parts.lastIndex { $0.lowercased().contains("jarvis") }
                        let rest = index.map { parts[($0 + 1)...].joined(separator: " ") } ?? ""
                        self.onWakeWord?(rest)
                        self.beginSession()
                    }
                    self.silence = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
                } else if failure != nil {
                    print("Recunoaștere vocală: \(failure ?? "")")
                    self.restart(after: 1, ifStill: current)
                } else if !words.isEmpty {
                    if !isPhrase { self.onHeard?(text) }
                    // După o pauză în vorbire, executăm fraza și începem de la zero.
                    let work = DispatchWorkItem {
                        guard current == self.generation else { return }
                        if isPhrase {
                            let rest = spoken.split(separator: " ").dropFirst().joined(separator: " ")
                            self.onPhrase?(verb, rest)
                        } else {
                            self.onSpeech?(spoken)
                            self.onUtterance?(text)
                        }
                        self.beginSession()
                    }
                    self.silence = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + (finished ? 0 : 1.4), execute: work)
                } else if finished {
                    self.restart(after: 1, ifStill: current)
                }
            }
        }
    }

    private func endSession() {
        generation += 1
        silence?.cancel()
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    private func restart(after seconds: Double, ifStill expected: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            guard expected == self.generation else { return }
            self.beginSession()
        }
    }
}
