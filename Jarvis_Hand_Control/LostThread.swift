import Foundation
import SwiftUI
import AppKit
import ApplicationServices

// „Firul pierdut”: ce făceai și ce ai spus înainte să pleci.
struct ThreadSnapshot: Codable {
    var date: Date
    var app: String
    var window: String
    var spoken: [String]
    var note: String?
    var open: [String]
}

@MainActor
final class LostThread {
    var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: "lostThread") }
        set {
            UserDefaults.standard.set(newValue, forKey: "lostThread")
            if !newValue { spoken = [] }
        }
    }

    private var spoken: [(date: Date, text: String)] = []
    private var note: String?
    private var current: ThreadSnapshot?
    private var currentWindow: AXUIElement?
    private var savedWindow: AXUIElement?
    private var lastCapture = Date.distantPast
    private var lastSeen = Date()
    private var away = false
    private var unseen = false
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    private var fileURL: URL {
        VoiceCommand.fileURL.deletingLastPathComponent().appendingPathComponent("thread.json")
    }

    // Vorbirea obișnuită se ține doar în memorie, ultimele 3 fraze din 10 minute.
    func heard(_ phrase: String) {
        let words = phrase.split(separator: " ")
        guard let first = words.first?.lowercased() else { return }
        if ["note", "remember", "notează", "noteaza"].contains(first), words.count > 1 {
            note = words.dropFirst().joined(separator: " ")
            show(message: "Am notat: \(note ?? "")")
            return
        }
        let lower = phrase.lowercased()
        let commands = ["where was i", "unde am", "save ", "restore ", "quiet mode", "media pause",
                        "quick check", "comfort zone", "privacy", "help", "jarvis"]
        guard isOn, words.count >= 3, !commands.contains(where: { lower.contains($0) }) else { return }
        spoken.append((Date(), phrase))
        if spoken.count > 3 { spoken.removeFirst() }
    }

    // Numai cât e activ un mod, adică atunci când camera e pornită.
    func observe(present: Bool) {
        guard isOn else { return }
        if present {
            if away {
                away = false
                show()
            }
            lastSeen = Date()
            if Date().timeIntervalSince(lastCapture) > 3 {
                lastCapture = Date()
                capture()
            }
        } else if !away, Date().timeIntervalSince(lastSeen) > 8 {
            away = true
            save()
        }
    }

    // Dacă aplicația s-a oprit automat cât lipseai, cardul apare la „Hey Jarvis”.
    func showIfUnseen() {
        if unseen { show() }
        lastSeen = Date()
        away = false
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private func capture() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.05)
        var title = ""
        currentWindow = nil
        if let value = attribute(element, kAXFocusedWindowAttribute) {
            let window = value as! AXUIElement
            currentWindow = window
            title = attribute(window, kAXTitleAttribute) as? String ?? ""
        }
        let others = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isHidden && $0 != app }
            .compactMap(\.localizedName)
        current = ThreadSnapshot(date: Date(), app: app.localizedName ?? "", window: title,
                                 spoken: [], note: nil, open: Array(others.prefix(6)))
    }

    func save() {
        guard var snapshot = current else { return }
        snapshot.date = Date()
        snapshot.spoken = spoken.filter { Date().timeIntervalSince($0.date) < 600 }.map(\.text)
        snapshot.note = note
        savedWindow = currentWindow
        unseen = true
        try? JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
    }

    func forget() {
        spoken = []
        note = nil
        current = nil
        savedWindow = nil
        unseen = false
        try? FileManager.default.removeItem(at: fileURL)
        panel?.orderOut(nil)
    }

    private func goBack() {
        panel?.orderOut(nil)
        guard let savedWindow else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(savedWindow, &pid)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                                     kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(savedWindow, kAXRaiseAction as CFString)
    }

    func show() {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(ThreadSnapshot.self, from: data) else {
            show(message: isOn ? "Nu am încă un fir salvat" : "Activează „Firul pierdut” din panou")
            return
        }
        unseen = false
        let view = VStack(alignment: .leading, spacing: 10) {
            Text("Firul pierdut").font(.title2.bold())
            Text(snapshot.date, style: .relative).font(.caption).foregroundStyle(.secondary)
            Text("Erai în \(snapshot.app)" + (snapshot.window.isEmpty ? "" : ": \(snapshot.window)"))
            if !snapshot.spoken.isEmpty {
                Text("Cu puțin înainte ai spus:").font(.headline)
                ForEach(Array(snapshot.spoken.enumerated()), id: \.offset) { Text("„\($0.element)”") }
            }
            if let note = snapshot.note {
                Text("Nota ta: \(note)").font(.headline)
            }
            if !snapshot.open.isEmpty {
                Text("Mai aveai deschise: " + snapshot.open.joined(separator: ", ")).font(.caption)
            }
            HStack {
                Button("Du-mă acolo") { [weak self] in self?.goBack() }
                    .disabled(savedWindow == nil)
                Button("Închide") { [weak self] in self?.panel?.orderOut(nil) }
                Button("Șterge") { [weak self] in self?.forget() }
            }
        }
        .padding(20)
        .frame(width: 380, alignment: .leading)
        present(view, seconds: 30)
    }

    private func show(message: String) {
        present(Text(message).font(.headline).padding(20).frame(width: 380), seconds: 4)
    }

    private func present<Content: View>(_ content: Content, seconds: UInt64) {
        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
        self.panel = panel
        panel.title = "Jarvis"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.center()
        panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.panel?.orderOut(nil)
        }
    }
}
