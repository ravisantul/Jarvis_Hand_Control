import Foundation
import AppKit
import ApplicationServices

struct FaceInfo: Sendable {
    let count: Int
    let yaw: Double
    let width: Double
}

private struct SavedWindow: Codable {
    var bundle: String
    var title: String
    var x, y, width, height: Double
}

// Funcțiile de zi cu zi. Nu sunt anunțate de Jarvis; se pornesc prin voce.
@MainActor
final class FeatureHub {
    var onStatus: ((String) -> Void)?
    private let system = SystemController()

    private(set) var privacy = false
    private var shields: [NSPanel] = []
    private var secondSince: Date?
    private var aloneSince: Date?

    private(set) var mediaPause = false
    private var awaySince: Date?
    private var pausedByUs = false

    private var lastWindow: AXUIElement?
    private var leftWindow: AXUIElement?
    private var lastWindowCheck = Date.distantPast
    private var lastFace = Date()

    // MARK: comenzi fără mod special
    func handle(_ text: String) -> Bool {
        if text.contains("privacy off") {
            privacy = false
            hideShield()
            onStatus?("Scut oprit")
        } else if text.contains("privacy") {
            privacy = true
            onStatus?("Scut de intimitate pornit")
        } else if text.contains("save layout") {
            saveLayout()
        } else if text.contains("restore layout") {
            restoreLayout()
        } else if text.contains("where was i") {
            showLastWindow()
        } else if text.contains("media pause off") {
            mediaPause = false
            onStatus?("Pauză media automată oprită")
        } else if text.contains("media pause") {
            mediaPause = true
            onStatus?("Pauză media automată pornită")
        } else if text.contains("quiet mode") {
            quietMode()
        } else {
            return false
        }
        return true
    }

    // Camera s-a oprit: ascundem tot ce depinde de ea.
    func stop() {
        hideShield()
        awaySince = nil
        pausedByUs = false
        lastFace = Date()
    }

    func observe(face: FaceInfo) {
        // Praguri în secunde, ca să meargă la fel la orice număr de cadre.
        if privacy {
            if face.count > 1 {
                aloneSince = nil
                secondSince = secondSince ?? Date()
                if Date().timeIntervalSince(secondSince ?? Date()) > 0.5 { showShield() }
            } else {
                secondSince = nil
                aloneSince = aloneSince ?? Date()
                if Date().timeIntervalSince(aloneSince ?? Date()) > 1.5 { hideShield() }
            }
        }
        if mediaPause { updateMedia(face) }
        guard face.count > 0 else { return }
        // Dacă ai lipsit, păstrăm fereastra la care erai înainte să pleci.
        if Date().timeIntervalSince(lastFace) > 8 { leftWindow = lastWindow }
        lastFace = Date()
        if Date().timeIntervalSince(lastWindowCheck) > 3 {
            lastWindowCheck = Date()
            rememberWindow()
        }
    }

    private func updateMedia(_ face: FaceInfo) {
        if face.count == 0 || abs(face.yaw) > 0.6 {
            if awaySince == nil { awaySince = Date() }
            if !pausedByUs, Date().timeIntervalSince(awaySince ?? Date()) > 2 {
                system.mediaKey(16) // redare / pauză
                pausedByUs = true
            }
        } else {
            awaySince = nil
            if pausedByUs {
                system.mediaKey(16)
                pausedByUs = false
            }
        }
    }

    private func quietMode() {
        system.mediaKey(7) // fără sunet
        // Notificările se opresc doar printr-o scurtătură creată de tine în Shortcuts.
        if let url = URL(string: "shortcuts://run-shortcut?name=Jarvis%20DND") {
            NSWorkspace.shared.open(url)
        }
        onStatus?("Mod liniște")
    }

    private func showShield() {
        guard shields.isEmpty else { return }
        shields = NSScreen.screens.map { screen in
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let blur = NSVisualEffectView()
            blur.material = .fullScreenUI
            blur.blendingMode = .behindWindow
            blur.state = .active
            panel.contentView = blur
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            return panel
        }
    }

    private func hideShield() {
        shields.forEach { $0.orderOut(nil) }
        shields = []
        secondSince = nil
    }

    // MARK: ferestre
    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private func windows() -> [(bundle: String, title: String, element: AXUIElement)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .flatMap { app -> [(bundle: String, title: String, element: AXUIElement)] in
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 0.2)
                let list = attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
                return list.map {
                    (app.bundleIdentifier ?? "", attribute($0, kAXTitleAttribute) as? String ?? "", $0)
                }
            }
    }

    private var layoutURL: URL {
        VoiceCommand.fileURL.deletingLastPathComponent().appendingPathComponent("layout.json")
    }

    private func saveLayout() {
        let saved = windows().compactMap { window -> SavedWindow? in
            guard let position = attribute(window.element, kAXPositionAttribute),
                  let size = attribute(window.element, kAXSizeAttribute) else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return SavedWindow(bundle: window.bundle, title: window.title,
                               x: origin.x, y: origin.y, width: extent.width, height: extent.height)
        }
        try? JSONEncoder().encode(saved).write(to: layoutURL)
        onStatus?("Am salvat \(saved.count) ferestre")
    }

    private func restoreLayout() {
        guard let data = try? Data(contentsOf: layoutURL),
              let saved = try? JSONDecoder().decode([SavedWindow].self, from: data) else {
            onStatus?("Nu există un aranjament salvat")
            return
        }
        var open = windows()
        for item in saved {
            guard let index = open.firstIndex(where: { $0.bundle == item.bundle && $0.title == item.title })
                    ?? open.firstIndex(where: { $0.bundle == item.bundle }) else { continue }
            let element = open.remove(at: index).element
            var origin = CGPoint(x: item.x, y: item.y)
            var size = CGSize(width: item.width, height: item.height)
            if let value = AXValueCreate(.cgPoint, &origin) {
                AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
            }
            if let value = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
            }
        }
        onStatus?("Aranjament restaurat")
    }

    private func rememberWindow() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.05)
        if let window = attribute(element, kAXFocusedWindowAttribute) {
            lastWindow = (window as! AXUIElement)
        }
    }

    private func showLastWindow() {
        guard let lastWindow = leftWindow ?? lastWindow else {
            onStatus?("Nu am încă o fereastră memorată")
            return
        }
        var pid: pid_t = 0
        AXUIElementGetPid(lastWindow, &pid)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                                     kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(lastWindow, kAXRaiseAction as CFString)
        let title = attribute(lastWindow, kAXTitleAttribute) as? String ?? ""
        onStatus?("Aici ai rămas: \(title)")
    }
}
