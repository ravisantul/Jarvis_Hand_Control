import SwiftUI
import AppKit
import AVFoundation
import Combine
import CoreLocation
import Speech

// Tutorialul de la prima rulare. Cât e deschis, gesturile NU acționează asupra Mac-ului.
struct GuideView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var model: DiagnosticsModel
    let finish: () -> Void

    private struct Exercise {
        let title: String
        let help: String
        let done: (HandPose) -> Bool
    }

    private let exercises: [Exercise] = [
        Exercise(title: "Cursor", help: "Ridică arătătorul, cu degetul mare desfăcut, ca un „L”.",
                 done: { $0.gesture == .point || $0.gesture == .palm }),
        Exercise(title: "Click", help: "Cu arătătorul ridicat, lipește degetul mare de palmă.",
                 done: { $0.gesture == .point && ($0.thumb ?? 1) < 0.48 }),
        Exercise(title: "Tragere", help: "Unește vârful degetului mare cu vârful arătătorului (pinch).",
                 done: { $0.gesture == .pinch }),
        Exercise(title: "Scroll și taburi", help: "Ridică trei degete: arătător, mijlociu, inelar.",
                 done: { $0.gesture == .three }),
        Exercise(title: "Volum", help: "Ridică arătătorul și degetul mic (rock).",
                 done: { $0.gesture == .rock }),
        Exercise(title: "Închidere aplicație", help: "Strânge pumnul. (Aici nu se închide nimic.)",
                 done: { $0.gesture == .fist })
    ]

    @State private var page = 0
    @State private var exercise = 0
    @State private var frames = 0
    @State private var refresh = 0
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let titles = ["Bun venit", "Permisiuni", "Vocea", "Gesturile", "Gata"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pasul \(page + 1) din \(titles.count)").font(.caption).foregroundStyle(.secondary)
            Text(titles[page]).font(.title.bold())

            switch page {
            case 0:
                Text("Jarvis controlează Mac-ul cu mâna, ochii, capul și vocea.")
                Text("Durează două minute. Poți sări peste orice pas.")
            case 1:
                permissions.id(refresh)
            case 2:
                Text("Spune, în engleză: „Hey Jarvis, what time is it”")
                    .font(.title3)
                Label(coordinator.wakeCount > 0 ? "Te-am auzit!" : "Aștept…",
                      systemImage: coordinator.wakeCount > 0 ? "checkmark.circle.fill" : "mic")
                    .foregroundStyle(coordinator.wakeCount > 0 ? .green : .secondary)
                Text("Dacă nu reacționează, verifică permisiunile de microfon și recunoaștere vocală.")
                    .font(.caption)
            case 3:
                practice
            default:
                Text("Spune „Hey Jarvis”, apoi „hand control”, „eye tracking” sau „head control”.")
                Text("„Exit” oprește camera. „Help” arată gesturile modului activ.")
                Text("Calibrarea este în panoul din bara de meniu.")
            }

            Spacer()

            HStack {
                if page > 0 { Button("Înapoi") { go(to: page - 1) } }
                Spacer()
                if page < titles.count - 1 {
                    Button("Continuă") { go(to: page + 1) }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Începe", action: finish).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(26)
        .frame(width: 500, height: 460)
        .onReceive(clock) { _ in
            if page == 1 { refresh += 1 }
        }
        .onReceive(model.$hands) { hands in
            guard page == 3, exercise < exercises.count else { return }
            // Gestul trebuie ținut câteva cadre ca să fie bifat.
            if let hand = hands.first, exercises[exercise].done(hand) {
                frames += 1
                if frames >= 12 {
                    exercise += 1
                    frames = 0
                }
            } else {
                frames = 0
            }
        }
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<exercises.count, id: \.self) { index in
                Label(exercises[index].title,
                      systemImage: index < exercise ? "checkmark.circle.fill"
                        : (index == exercise ? "arrow.right.circle.fill" : "circle"))
                    .foregroundStyle(index < exercise ? .green : (index == exercise ? .primary : .secondary))
            }
            if exercise < exercises.count {
                Text(exercises[exercise].help).font(.title3)
                ProgressView(value: Double(frames), total: 12)
                Text("Văd acum: " + (model.hands.first?.gesture.title ?? "nicio mână"))
                Button("Sari peste acest gest") {
                    exercise += 1
                    frames = 0
                }
            } else {
                Text("Excelent, ai încercat toate gesturile!").font(.title3)
            }
        }
    }

    private func go(to next: Int) {
        page = next
        if next == 3 {
            exercise = 0
            frames = 0
            coordinator.startHands()
        } else {
            coordinator.goIdle()
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 9) {
            row("Cameră", AVCaptureDevice.authorizationStatus(for: .video) == .authorized, "?Privacy_Camera")
            row("Microfon", AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, "?Privacy_Microphone")
            row("Recunoaștere vocală", SFSpeechRecognizer.authorizationStatus() == .authorized,
                "?Privacy_SpeechRecognition")
            row("Controlul Mac-ului", CGPreflightPostEventAccess(), "")
            row("Locație (pentru vreme)", [.authorizedAlways, .authorized].contains(coordinator.locationStatus),
                "?Privacy_LocationServices")
            row("Captură ecran (lupa, opțional)", CGPreflightScreenCaptureAccess(), "?Privacy_ScreenCapture")
            Text("Control: Privacy & Security → System & App Protection Override → + → alege aplicația.")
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
