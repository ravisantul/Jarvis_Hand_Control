import SwiftUI
import AppKit
import AVFoundation
import Speech
import Combine

// Fereastra din bara de meniu.
struct PanelView: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(coordinator.statusText).font(.headline)

            HStack(spacing: 8) {
                modeButton("Mâini", "hand.raised.fill", .hands) { coordinator.startHands() }
                modeButton("Ochi", "eye.fill", .eyes) { coordinator.startEyes() }
                modeButton("Cap", "face.smiling", .head) { coordinator.startHead() }
            }

            HStack {
                Button("Oprește") { coordinator.goIdle() }
                Button("Calibrează") { coordinator.calibrate() }
                Button("Help") { coordinator.toggleHelp() }
            }
            .disabled(coordinator.mode == .idle)

            Divider()

            Toggle("Privacy (blur la a doua față)", isOn: Binding(
                get: { coordinator.privacyOn }, set: { coordinator.setPrivacy($0) }))
            Toggle("Media pause (când nu privești)", isOn: Binding(
                get: { coordinator.mediaPauseOn }, set: { coordinator.setMediaPause($0) }))
            Toggle("Firul pierdut (ține minte ce spui)", isOn: Binding(
                get: { coordinator.threadOn }, set: { coordinator.setThread($0) }))
            HStack {
                Button("Unde am rămas?") { coordinator.showThread() }
                Button("Quiet mode") { coordinator.quietMode() }
            }

            Divider()

            Menu("Mai multe") {
                Button("Cheie API Claude…") { APIKey.askUser() }
                Button("Ghid de pornire") { coordinator.showGuide() }
                Button("Diagnostic") { coordinator.showDiagnostics() }
                Menu("Antrenează gest") {
                    ForEach(Gesture.allCases.filter { $0 != .none }, id: \.self) { gesture in
                        Button(gesture.title) { coordinator.train(gesture) }
                    }
                    Divider()
                    Button("Șterge antrenamentul") { coordinator.clearTraining() }
                }
                Button("Editează comenzile vocale") { coordinator.editCommands() }
                Button("Comenzi în engleză") { coordinator.setRomanian(false) }
                Button("Comenzi în română") { coordinator.setRomanian(true) }
            }

            Button("Quit") {
                coordinator.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(14)
        .frame(width: 300)
    }

    private func modeButton(_ title: String, _ icon: String, _ mode: AppCoordinator.Mode,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title)
                Text(title)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
        }
        .buttonStyle(.borderedProminent)
        .tint(coordinator.mode == mode ? .accentColor : .gray)
    }
}

// Asistentul de pornire: permisiuni, calibrare, exercițiu.
struct GuideView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var model: DiagnosticsModel
    let finish: () -> Void
    @State private var step = 0
    @State private var refresh = 0
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(["1. Permisiuni", "2. Calibrare", "3. Exercițiu"][step]).font(.title2.bold())

            if step == 0 {
                permissions.id(refresh)
            } else if step == 1 {
                Text("Stai cum stai de obicei, cu lumina din față. Pornește un mod, apoi calibrează.")
                Button("Calibrează mâinile") {
                    coordinator.startHands()
                    coordinator.calibrate()
                }
                Button("Calibrează ochii") { coordinator.calibrateEyes() }
                Text("Capul nu are nevoie de calibrare.").foregroundStyle(.secondary)
            } else {
                Button("Pornește modul mâini") { coordinator.startHands() }
                Text("Încearcă pe rând:")
                Text("• arătător ridicat: miști cursorul")
                Text("• pinch: tragi o fereastră")
                Text("• degetul mare desfăcut, lipit, desfăcut: click")
                Text("• trei degete: scroll    • rock: volum")
                Text("Văd acum: " + (model.hands.first?.gesture.title ?? "nicio mână")).font(.title3)
            }

            Spacer()

            HStack {
                if step > 0 { Button("Înapoi") { step -= 1 } }
                Spacer()
                Button(step < 2 ? "Continuă" : "Gata") {
                    if step < 2 { step += 1 } else { finish() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460, height: 420)
        .onReceive(clock) { _ in
            if step == 0 { refresh += 1 }
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Cameră", AVCaptureDevice.authorizationStatus(for: .video) == .authorized, "?Privacy_Camera")
            row("Microfon", AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, "?Privacy_Microphone")
            row("Recunoaștere vocală", SFSpeechRecognizer.authorizationStatus() == .authorized,
                "?Privacy_SpeechRecognition")
            row("Controlul Mac-ului", CGPreflightPostEventAccess(), "")
            row("Captură ecran (lupă)", CGPreflightScreenCaptureAccess(), "?Privacy_ScreenCapture")
            Text("Pentru control: Privacy & Security → System & App Protection Override → + și alege aplicația.")
                .font(.caption)
            Button("Arată aplicația în Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
        }
    }

    private func row(_ name: String, _ granted: Bool, _ pane: String) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? .green : .orange)
            Text(name)
            Spacer()
            if !granted {
                Button("Deschide") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

// Panoul „Help”: doar gesturile modului curent.
@MainActor
final class HelpPanel {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    var isVisible: Bool { panel?.isVisible == true }

    func show(_ mode: AppCoordinator.Mode) {
        let lines: [String]
        switch mode {
        case .hands:
            lines = ["Arătător / palmă: cursor", "Lipește și desfă degetul mare: click",
                     "La fel cu arătător + mijlociu: click dreapta", "Pinch: trage fereastra",
                     "Două pinch-uri: redimensionare", "Trei degete sus/jos: scroll",
                     "Trei degete lateral: tab", "Rock: volum",
                     "Pumn de două ori: închide aplicația", "Degetul mic: pauză"]
        case .eyes:
            lines = ["Privește: cursorul te urmează", "Clipire lungă: lupă",
                     "A doua clipire: click", "„Quick check”: corectează decalajul"]
        case .head:
            lines = ["Cap încet: reglaj fin", "Cap rapid: distanțe mari",
                     "Clipire lungă: click", "„Faster” / „Slower”: viteza"]
        default:
            lines = ["Spune „Hey Jarvis”"]
        }
        let view = VStack(alignment: .leading, spacing: 8) {
            ForEach(lines, id: \.self) { Text($0) }
            Text("„Exit”: oprire   „Help”: închide panoul").font(.caption).opacity(0.7)
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(20)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
        .fixedSize()

        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        let size = host.fittingSize
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrame(NSRect(x: frame.maxX - size.width - 20, y: frame.maxY - size.height - 20,
                                  width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
        self.panel = panel
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        panel?.orderOut(nil)
    }
}
