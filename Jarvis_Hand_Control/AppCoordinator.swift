import Foundation
import Combine
import AVFoundation
import AppKit
import SwiftUI
import CoreLocation

@MainActor
final class AppCoordinator: ObservableObject {
    enum Mode { case idle, choosing, hands, eyes, head }

    private var isTracking: Bool { mode == .hands || mode == .eyes || mode == .head }

    @Published private(set) var mode = Mode.idle {
        didSet { modeChanged() }
    }
    @Published private(set) var privacyOn = false
    @Published private(set) var mediaPauseOn = false
    @Published private(set) var threadOn = UserDefaults.standard.bool(forKey: "lostThread")
    private let thread = LostThread()
    private let orb = Orb()
    private let brain = Brain()
    private var conversing = false
    private var conversation = 0

    func setThread(_ on: Bool) {
        thread.isOn = on
        threadOn = on
    }

    func showThread() {
        thread.show()
    }

    private let help = HelpPanel()
    private var guideWindow: NSWindow?
    @Published private(set) var wakeCount = 0

    var locationStatus: CLAuthorizationStatus { CLLocationManager().authorizationStatus }
    private var activity: NSObjectProtocol?

    var icon: String {
        switch mode {
        case .idle, .choosing: return "waveform"
        case .hands: return "hand.raised.fill"
        case .eyes: return "eye"
        case .head: return "face.smiling"
        }
    }

    private func modeChanged() {
        help.hide()
        switch mode {
        case .hands: hud.setMode("Mâini")
        case .eyes: hud.setMode("Ochi")
        case .head: hud.setMode("Cap")
        default: hud.setMode(nil)
        }
        // Fără asta, macOS poate încetini o aplicație din fundal (App Nap).
        if isTracking, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Urmărire în timp real")
        } else if !isTracking, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    func toggleHelp() {
        if help.isVisible { help.hide() } else { help.show(mode) }
    }

    func setPrivacy(_ on: Bool) {
        _ = features.handle(on ? "privacy" : "privacy off")
        privacyOn = features.privacy
    }

    func setMediaPause(_ on: Bool) {
        _ = features.handle(on ? "media pause" : "media pause off")
        mediaPauseOn = features.mediaPause
    }

    func quietMode() {
        _ = features.handle("quiet mode")
    }

    func calibrateEyes() {
        if mode == .eyes {
            eyes.calibrate()
            return
        }
        startEyes() // prima pornire calibrează automat
    }

    func showGuide() {
        if guideWindow == nil {
            let view = GuideView(coordinator: self, model: diagnostics) { [weak self] in
                UserDefaults.standard.set(true, forKey: "tutorialDone")
                self?.guideWindow?.close()
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Bun venit la Jarvis"
            window.isReleasedWhenClosed = false
            guideWindow = window
            // Închiderea din butonul roșu oprește și exercițiul.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                   object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    UserDefaults.standard.set(true, forKey: "tutorialDone")
                    self?.goIdle()
                    self?.guideWindow = nil
                }
            }
        }
        guideWindow?.center()
        guideWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var statusText: String {
        switch mode {
        case .idle: return "Spune „Hey Jarvis” și apoi ce vrei"
        case .choosing: return "Spune „head control”, „eye tracking” sau „hand gestures”"
        case .hands: return "Gesturi active („Exit” oprește)"
        case .eyes: return "Eye tracking activ („Exit” oprește)"
        case .head: return "Control cu capul („Exit” oprește)"
        }
    }

    // Trebuie să fie prima: camera și gesturile citesc setările la creare.
    private let migration: Void = CalibrationReset.runOnce()
    private let listener = WakeWordListener()
    private var lastSeen = Date()
    private var presenceTimer: Timer?
    private var holding = false
    private let voice = VoiceFeedback()
    private let camera = HandCamera()
    private let eyeCamera = EyeCamera()
    private let gestures = GestureController()
    private let eyes = EyeController()
    private let head = HeadController()
    private let features = FeatureHub()
    private let actions = SystemController()
    private let hud = HUD()
    private let diagnostics = DiagnosticsModel()
    private var diagnosticsWindow: NSWindow?

    init() {
        listener.onWakeHeard = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.conversation += 1 // un răspuns vechi nu mai închide fereastra
                self.conversing = false
                self.wakeCount += 1
                self.thread.showIfUnseen()
                self.orb.show(.listening, caption: "Listening…")
                NSSound(named: "Tink")?.play()
            }
        }
        listener.onAck = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.orb.show(.listening, caption: "Yes, sir?")
                self.voice.speak("Yes sir") {} // fără pauză la microfon
            }
        }
        listener.onWakeWord = { [weak self] command in
            Task { @MainActor in
                guard let self else { return }
                if command.isEmpty {
                    self.keepActive()
                } else {
                    self.converse(command)
                }
            }
        }
        voice.onWord = { [weak self] in
            MainActor.assumeIsolated { self?.orb.model.lastWord = Date() }
        }
        listener.onLevel = { [weak self] level in
            MainActor.assumeIsolated { self?.orb.setLevel(level) }
        }
        orb.onTap = { [weak self] in self?.wake("") }
        listener.onStopWord = { [weak self] in
            Task { @MainActor in self?.goIdle() }
        }
        // „Exit” nu mai închide aplicația, doar revine în așteptare.
        listener.onExitWord = { [weak self] in
            Task { @MainActor in self?.goIdle() }
        }
        listener.onHeard = { [weak self] text in
            Task { @MainActor in
                guard let self else { return }
                if self.isTracking { self.quickCommand(text) }
                guard self.mode == .choosing else { return }
                if text.contains("head") || text.contains("face") {
                    self.startHead()
                } else if text.contains("eye") {
                    self.startEyes()
                } else if text.contains("hand") || text.contains("gesture") {
                    self.startHands()
                }
            }
        }
        listener.onPhrase = { [weak self] verb, rest in
            Task { @MainActor in
                guard let self else { return }
                if self.conversing {
                    self.converse(verb + " " + rest)
                    return
                }
                guard self.isTracking else { return }
                switch verb {
                case "type": self.actions.typeText(rest)
                case "open":
                    if !self.actions.openApp(named: rest) { self.hud.show("Nu găsesc „\(rest)”") }
                case "calibrate":
                    let what = rest.lowercased()
                    if what.contains("gesture") || what.contains("gesturi") {
                        self.calibrateGestures()
                    } else {
                        self.calibrate()
                    }
                default: break
                }
            }
        }
        listener.onUtterance = { [weak self] text in
            Task { @MainActor in
                guard let self else { return }
                // „Where was I” merge și după pauza automată.
                if text.contains("where was i") { return } // tratat de „Firul pierdut”
                guard self.isTracking else { return }
                if text == "help" || text == "close help" {
                    self.toggleHelp()
                    return
                }
                if self.featureCommand(text) {
                    self.privacyOn = self.features.privacy
                    self.mediaPauseOn = self.features.mediaPause
                    return
                }
                if let command = VoiceCommand.load().first(where: { text.contains($0.phrase.lowercased()) }) {
                    self.actions.open(command)
                } else if text == "precision" {
                    SystemController.precision.toggle()
                    self.hud.show(SystemController.precision ? "Precizie activă" : "Precizie oprită")
                } else if text == "magnifier" {
                    self.eyes.useLoupe.toggle()
                    self.hud.show(self.eyes.useLoupe ? "Lupă activă" : "Lupă oprită")
                } else if self.mode == .head, text == "faster" || text == "slower" {
                    self.head.adjustSpeed(faster: text == "faster")
                } else if text == "yes" {
                    self.gestures.confirmQuit()
                }
            }
        }
        camera.onPresence = { [weak self] in
            Task { @MainActor in self?.lastSeen = Date() }
        }
        // Pauză automată dacă nu mai e nimeni în față timp de un minut.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isTracking,
                      Date().timeIntervalSince(self.lastSeen) > 60 else { return }
                self.goIdle()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        presenceTimer = timer
        head.onStatus = { [weak self] text in self?.hud.show(text) }
        features.onStatus = { [weak self] text in self?.hud.show(text) }
        let face: @Sendable (FaceInfo) -> Void = { [weak self] info in
            Task { @MainActor in
                guard let self, self.isTracking else { return }
                self.features.observe(face: info)
                self.thread.observe(present: info.count > 0)
            }
        }
        camera.onFace = face
        eyeCamera.onFace = face
        camera.onMessage = { [weak self] text in
            Task { @MainActor in self?.hud.show(text) }
        }
        camera.onShush = { [weak self] in
            Task { @MainActor in
                guard let self, self.mode == .hands else { return }
                _ = self.features.handle("quiet mode")
            }
        }
        listener.onSpeech = { [weak self] phrase in
            Task { @MainActor in
                guard let self else { return }
                if self.conversing {
                    let single = ["exit", "goodbye", "mute", "pause", "play"]
                    let words = phrase.lowercased().split(separator: " ")
                    if words.count > 1 || words.contains(where: { single.contains(String($0)) }) {
                        self.converse(phrase)
                    }
                    return
                }
                self.thread.heard(phrase)
                let plain = phrase.lowercased()
                    .folding(options: .diacriticInsensitive, locale: Locale(identifier: "ro_RO"))
                if plain.contains("where was i") || plain.contains("unde am ramas") {
                    self.thread.show()
                }
            }
        }
        gestures.onStatus = { [weak self] text in self?.hud.show(text) }
        eyes.onStatus = { [weak self] text in self?.hud.show(text) }
        camera.onPose = { [weak self] hands in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.mode == .hands else { return }
                    if !hands.isEmpty { self.lastSeen = Date() }
                    if self.diagnosticsWindow?.isVisible == true || self.guideWindow?.isVisible == true { self.diagnostics.update(hands) }
                    // În tutorial doar recunoaștem gesturile, fără să facem nimic pe Mac.
                    if self.guideWindow?.isKeyWindow != true { self.gestures.handle(hands) }
                }
            }
        }
        eyeCamera.onSample = { [weak self] sample in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.mode == .eyes || self.mode == .head else { return }
                    self.lastSeen = Date()
                    if self.mode == .head {
                        self.head.handle(sample)
                    } else {
                        self.eyes.handle(sample)
                    }
                }
            }
        }
        camera.onTrainingDone = { [weak self] success in
            Task { @MainActor in
                self?.hud.show(success ? "Gest învățat" : "Antrenare nereușită")
            }
        }
        SystemController.requestAccessibility()
        listener.start()
        if !UserDefaults.standard.bool(forKey: "tutorialDone") {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.showGuide()
            }
        }
    }

    // Comenzi care trebuie prinse imediat, cât încă privești ținta.
    private func quickCommand(_ text: String) {
        let last = text.split(separator: " ").last.map(String.init) ?? ""
        if last == "this", !holding, actions.holdWindow() {
            holding = true
            hud.show("Fereastră aleasă. Privește destinația și spune „there”.")
            listener.flush()
        } else if last == "there", holding {
            holding = false
            if actions.dropWindow() { hud.show("Mutată") }
            listener.flush()
        }
    }

    func setRomanian(_ romanian: Bool) {
        if !listener.setRomanian(romanian) { hud.show("Limba nu este disponibilă pe acest Mac") }
    }

    func editCommands() {
        _ = VoiceCommand.load()
        NSWorkspace.shared.open(VoiceCommand.fileURL)
    }

    private func calibrateGestures() {
        if mode != .hands { startHands() }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if mode == .hands { camera.calibrateThresholds() }
        }
    }

    // Comenzile funcțiilor suplimentare.
    private func featureCommand(_ text: String) -> Bool {
        if text.contains("quick check") {
            if mode == .eyes { eyes.quickCheck() } else { hud.show("Doar în modul ochi") }
        } else if text.contains("save profile") {
            if mode == .eyes { eyes.saveProfile() } else { hud.show("Doar în modul ochi") }
        } else if text.contains("comfort zone") {
            if mode != .hands { startHands() }
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if mode == .hands { gestures.calibrateCorners() }
            }
        } else if text == "draw" {
            if mode == .hands { gestures.startDrawing() } else { hud.show("Doar în modul mâini") }
        } else {
            return features.handle(text)
        }
        return true
    }

    // Click pe creier: același lucru ca „Hey Jarvis”.
    private func wake(_ command: String) {
        thread.showIfUnseen()
        if command.isEmpty {
            reply("Yes sir?")
        } else {
            converse(command)
        }
    }

    // O singură comandă sau întrebare din dialog.
    private func converse(_ command: String) {
        conversing = false
        let q = command.lowercased()
        orb.show(.thinking, caption: command)
        if q.contains("hand gesture") || q.contains("hand control") || q.contains("hand tracking") {
            startHands()
            orb.travel(to: topCenter, color: .mint)
            reply("Hand control on.")
        } else if q.contains("eye tracking") || q.contains("eye control") {
            startEyes()
            orb.travel(to: topCenter, color: .mint)
            reply("Eye tracking on.")
        } else if q.contains("head control") || q.contains("head tracking") {
            startHead()
            orb.travel(to: topCenter, color: .mint)
            reply("Head control on.")
        } else if !handleAction(q) {
            let turn = conversation
            Task {
                let text = await brain.answer(command)
                guard turn == conversation else { return }
                reply(text)
                // O iconiță pe măsura răspunsului.
                let symbols = [("clear", "sun.max.fill"), ("cloudy", "cloud.sun.fill"), ("rainy", "cloud.rain.fill"),
                               ("snowy", "snowflake"), ("foggy", "cloud.fog.fill"), ("stormy", "cloud.bolt.fill"),
                               ("Timer set", "timer"), ("It is ", "clock.fill"), ("Today is", "calendar")]
                orb.model.symbol = symbols.first { text.contains($0.0) }?.1
            }
        }
    }

    // Comenzile care fac ceva pe Mac, indiferent cum formulezi fraza.
    private func handleAction(_ q: String) -> Bool {
        var words = q.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let polite = ["please", "can", "could", "you", "the", "app", "application", "for", "me"]
        words.removeAll { polite.contains($0) }
        guard let first = words.first else { return false }
        let rest = words.dropFirst().joined(separator: " ")
        let phrase = words.joined(separator: " ")

        let mentionsDisplay = words.contains { ["display", "displays", "monitor", "monitors", "screen", "screens"].contains($0) }
        if ["show", "identify"].contains(first), mentionsDisplay, !phrase.contains("screenshot") {
            Displays.identify()
            let count = NSScreen.screens.count
            reply("I see \(count) display\(count == 1 ? "" : "s").")
        } else if first == "set", mentionsDisplay, words.contains(where: { $0 == "main" || $0 == "primary" }) {
            let numbers = Displays.numbers(in: words.filter { $0 != "main" && $0 != "primary" && $0 != "as" })
            if let number = numbers.first, Displays.setMain(number) {
                Displays.identify()
                reply("Display \(number) is now the main one.")
            } else {
                reply("I couldn't find that display.")
            }
        } else if first == "move", mentionsDisplay {
            moveWindow(words)
        } else if ["exit", "stop", "goodbye", "bye"].contains(first) {
            goIdle()
            reply("Goodbye.", dismiss: true)
        } else if ["open", "launch", "start"].contains(first), !rest.isEmpty, !rest.contains("timer") {
            if actions.openApp(named: rest) {
                reply("Opening \(rest).")
                Task { await orb.bring(rest) }
            } else {
                reply("I couldn't find \(rest).")
                orb.ripple(.red)
            }
        } else if ["close", "quit"].contains(first), !rest.isEmpty {
            // Întâi zburăm la fereastră, apoi o închidem.
            Task {
                let point = await AppLocator.point(for: rest)
                orb.travel(to: point, color: .pink)
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                if let name = AppFinder.quit(rest) {
                    reply("Closing \(name).")
                } else {
                    reply("\(rest) is not running.")
                }
            }
        } else if first == "type", !rest.isEmpty {
            actions.typeText(rest)
            let mouse = NSEvent.mouseLocation
            orb.travel(to: mouse, color: .mint)
            keepActive()
        } else if first == "search" || first == "google" {
            var search = URLComponents(string: "https://www.google.com/search")!
            search.queryItems = [URLQueryItem(name: "q", value: rest)]
            if let url = search.url { NSWorkspace.shared.open(url) }
            reply("Here is what I found.")
            Task { orb.travel(to: await AppLocator.point(for: "safari"), color: .blue) }
        } else if phrase.contains("volume up") || phrase.contains("louder") {
            for _ in 0..<3 { actions.changeVolume(up: true) }
            reply("Louder.")
            orb.model.symbol = "speaker.wave.3.fill"
            orb.ripple(.mint)
        } else if phrase.contains("volume down") || phrase.contains("quieter") {
            for _ in 0..<3 { actions.changeVolume(up: false) }
            reply("Quieter.")
            orb.model.symbol = "speaker.wave.1.fill"
            orb.ripple(.blue)
        } else if first == "mute" || first == "unmute" {
            actions.mediaKey(7)
            keepActive()
            orb.model.symbol = "speaker.slash.fill"
            orb.ripple(.purple)
        } else if ["play", "pause", "resume"].contains(first), words.count < 3 {
            actions.mediaKey(16)
            keepActive()
            orb.model.symbol = "playpause.fill"
            orb.ripple()
        } else if phrase.contains("screenshot") {
            actions.shortcut(20, [.maskCommand, .maskShift])
            reply("Done.")
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                orb.flash() // după captură, ca să nu apară în ea
            }
        } else {
            return false
        }
        return true
    }

    // „move Safari from display one to display two”
    private func moveWindow(_ words: [String]) {
        let numbers = Displays.numbers(in: words)
        guard let target = numbers.last else {
            reply("To which display?")
            return
        }
        let end = words.firstIndex { ["from", "to", "on"].contains($0) } ?? words.count
        let name = words[1..<max(end, 1)].joined(separator: " ")
        let app: NSRunningApplication?
        if ["", "this", "window", "this window", "it"].contains(name) {
            app = NSWorkspace.shared.frontmostApplication
        } else {
            let wanted = AppFinder.find(name).flatMap { Bundle(url: $0)?.bundleIdentifier }
            app = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == wanted && wanted != nil }
        }
        guard let app, let found = AppLocator.window(app) else {
            reply("I couldn't find an open window for \(name.isEmpty ? "that" : name).")
            return
        }
        guard let destination = Displays.destination(for: found.rect, on: target) else {
            reply("I couldn't find display \(target). I see \(NSScreen.screens.count).")
            return
        }
        if numbers.count > 1, let current = Displays.number(of: found.rect), current != numbers[0] {
            reply("Moving it from display \(current) to display \(target).")
        } else {
            reply("Moving to display \(target).")
        }
        app.activate()
        orb.carry(found.window, from: found.rect, to: destination)
    }

    func identifyDisplays() {
        Displays.identify()
    }

    func setMainDisplay(_ number: Int) {
        if Displays.setMain(number) { Displays.identify() }
    }

    private var topCenter: CGPoint {
        let frame = NSScreen.main?.visibleFrame ?? .zero
        return CGPoint(x: frame.midX, y: frame.maxY - 30)
    }

    // Jarvis rămâne pe ecran; 20 de secunde mai ascultă și fără „Hey Jarvis”.
    private func keepActive(caption: String = "") {
        conversation += 1
        let turn = conversation
        conversing = true
        orb.show(.listening, caption: caption)
        Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard turn == self.conversation, self.conversing else { return }
            self.conversing = false
            self.orb.show(.listening, caption: "Say “Hey Jarvis”")
        }
    }

    private func reply(_ text: String, dismiss: Bool = false) {
        conversation += 1
        let turn = conversation
        conversing = false
        orb.show(.speaking, caption: text)
        orb.model.failed = text.hasPrefix("I couldn't") || text.hasPrefix("Sorry") || text.contains("is not running")
        listener.pause()

        var finished = false
        let done: () -> Void = { [weak self] in
            guard let self, !finished, turn == self.conversation else { return }
            finished = true
            self.listener.resume()
            if dismiss {
                self.orb.hide(after: 2)
            } else {
                self.keepActive(caption: text)
            }
        }
        voice.speak(text, then: done)
        // Siguranță: dacă sinteza vocală nu anunță sfârșitul, repornim microfonul oricum.
        let longest = Double(text.split(separator: " ").count) * 0.45 + 8
        Task {
            try? await Task.sleep(nanoseconds: UInt64(longest * 1_000_000_000))
            done()
        }
    }

    func startHands() {
        start(.hands) {
            self.camera.start()
            self.hud.show("Gesturi active")
        }
    }

    func startEyes() {
        start(.eyes) {
            self.eyeCamera.start()
            self.eyes.start()
        }
    }

    func startHead() {
        start(.head) {
            self.eyeCamera.start()
            self.hud.show("Mișcă încet capul; clipire lungă = click")
        }
    }

    private func start(_ newMode: Mode, then begin: @escaping @MainActor @Sendable () -> Void) {
        stopTracking()
        mode = newMode
        if !CGPreflightPostEventAccess() {
            Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                hud.show("Fără permisiune de control: adaugă din nou aplicația în System & App Protection Override")
            }
        }
        lastSeen = Date()
        listener.resume()
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor in
                // Dacă între timp ai spus „Exit”, nu mai pornim camera.
                guard let self, self.mode == newMode else { return }
                if granted {
                    begin()
                } else {
                    self.goIdle()
                    self.hud.show("Camera nu are permisiune")
                }
            }
        }
    }

    private func stopTracking() {
        camera.stop()
        eyeCamera.stop()
        gestures.endSession()
        eyes.stop()
        head.stop()
        features.stop()
        holding = false
    }

    func goIdle() {
        orb.hide(after: 3)
        guard mode != .idle else { return }
        stopTracking()
        mode = .idle
        listener.resume()
        hud.show("În așteptare. Spune „Hey Jarvis”.")
    }

    func calibrate() {
        if mode == .head {
            hud.show("Controlul cu capul nu cere calibrare. Spune „faster” sau „slower”.")
            return
        }
        if mode == .eyes {
            eyes.calibrate()
            return
        }
        if mode != .hands { startHands() }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if mode == .hands { gestures.calibrate() }
        }
    }

    func train(_ gesture: Gesture) {
        if mode != .hands { startHands() }
        Task {
            hud.show("Pregătește gestul: \(gesture.title)")
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard mode == .hands else { return }
            hud.show("Ține „\(gesture.title)” și mișcă ușor mâna")
            camera.train(gesture)
        }
    }

    func clearTraining() {
        camera.clearTraining()
        hud.show("Antrenament șters")
    }

    func showDiagnostics() {
        if mode != .hands { startHands() }
        if diagnosticsWindow == nil {
            let view = DiagnosticsView(model: diagnostics, session: camera.session)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Jarvis – Diagnostic"
            window.isReleasedWhenClosed = false
            diagnosticsWindow = window
        }
        diagnosticsWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func shutdown() {
        stopTracking()
        listener.stop()
    }
}
