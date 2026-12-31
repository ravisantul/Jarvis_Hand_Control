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

            Menu("Monitoare (\(NSScreen.screens.count))") {
                Button("Arată numerele") { coordinator.identifyDisplays() }
                ForEach(Array(1...max(NSScreen.screens.count, 1)), id: \.self) { number in
                    Button("Fă monitorul \(number) principal") { coordinator.setMainDisplay(number) }
                }
            }

            Menu("Mai multe") {
                Button("Resetează calibrarea mâinilor (repornește apoi)") { CalibrationReset.run() }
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
