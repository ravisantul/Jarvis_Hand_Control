import Foundation
import AppKit
import ApplicationServices

// Mută ferestrele pe o coadă separată: dacă o aplicație răspunde încet,
// cursorul nu se blochează, iar pozițiile vechi sunt sărite.
private final class WindowMover: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Jarvis.Windows", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: (window: AXUIElement, origin: CGPoint, size: CGSize?)?

    func move(_ window: AXUIElement, to origin: CGPoint, size: CGSize? = nil) {
        lock.lock()
        let idle = pending == nil
        pending = (window, origin, size)
        lock.unlock()
        guard idle else { return }

        queue.async {
            self.lock.lock()
            let next = self.pending
            self.pending = nil
            self.lock.unlock()
            guard let next else { return }

            var origin = next.origin
            if let value = AXValueCreate(.cgPoint, &origin) {
                AXUIElementSetAttributeValue(next.window, kAXPositionAttribute as CFString, value)
            }
            if var size = next.size, let value = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(next.window, kAXSizeAttribute as CFString, value)
            }
        }
    }
}

// Acțiunile asupra sistemului. Au nevoie de permisiunea de Accesibilitate.
@MainActor
final class SystemController {
    private enum Drag { case none, pending, mouse, window }

    private var drag = Drag.none
    private var grabbedWindow: AXUIElement?
    private var grabOffset = CGPoint.zero
    private var startFrame = CGRect.zero

    private var cursor = CGPoint.zero
    private var target = CGPoint.zero
    private var timer: Timer?
    private var lastTick = Date()
    private let mover = WindowMover()
    static var precision = false
    var smoothing = 0.022 // secunde; mai mare = mai lin
    var magnetRadius: CGFloat = 45
    private var velocity = CGPoint.zero
    private let magnetQueue = DispatchQueue(label: "Jarvis.Magnet", qos: .userInteractive)
    private var magnetBusy = false
    private var snapped: CGPoint?
    private var checkedTarget = CGPoint.zero
    private var checkedTime = Date.distantPast
    private var precisionAnchor: CGPoint?
    private var precisionBase = CGPoint.zero
    private var heldWindow: AXUIElement?

    func click(at point: CGPoint) {
        velocity = .zero
        snapped = nil
        cursor = point
        target = point
        post(.mouseMoved, at: point)
        post(.leftMouseDown, at: point)
        post(.leftMouseUp, at: point)
    }

    // „this” ... „there”
    func holdWindow() -> Bool {
        heldWindow = window(at: CGEvent(source: nil)?.location ?? cursor)
        return heldWindow != nil
    }

    func dropWindow() -> Bool {
        guard let held = heldWindow else { return false }
        heldWindow = nil
        var sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(held, kAXSizeAttribute as CFString, &sizeRef)
        var size = CGSize(width: 800, height: 600)
        if let sizeRef { AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) }
        let point = CGEvent(source: nil)?.location ?? cursor
        mover.move(held, to: CGPoint(x: point.x - size.width / 2, y: point.y - 20))
        raise(held)
        return true
    }

    func open(_ command: VoiceCommand) {
        for item in command.apps {
            guard openApp(named: item.name) else { continue }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.place(item)
            }
        }
    }

    private func place(_ item: VoiceCommand.App) {
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            key($0.bundleURL?.deletingPathExtension().lastPathComponent ?? "") == key(item.name)
        }), NSScreen.screens.indices.contains(item.screen - 1) else { return }

        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                      kAXWindowsAttribute as CFString, &windows)
        guard let window = (windows as? [AXUIElement])?.first else { return }
        var area = appKitRect(NSScreen.screens[item.screen - 1].visibleFrame) // conversie simetrică
        if item.position != "full" { area.size.width /= 2 }
        if item.position == "right" { area.origin.x += area.width }
        var origin = area.origin
        var size = area.size
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
        raise(window)
    }

    // Profil pe aplicație: în video, trei degete derulează; altfel schimbă taburile.
    func swipe(forward: Bool) {
        guard isVideoInFront() else {
            switchTab(forward: forward)
            return
        }
        for isDown in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: forward ? 124 : 123, keyDown: isDown)?
                .post(tap: .cghidEventTap)
        }
    }

    private func isVideoInFront() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let players = ["com.apple.QuickTimePlayerX", "org.videolan.vlc",
                       "com.colliderli.iina", "com.apple.TV"]
        if players.contains(app.bundleIdentifier ?? "") { return true }
        var window: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                      kAXFocusedWindowAttribute as CFString, &window)
        guard let window else { return false }
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title)
        return (title as? String)?.contains("YouTube") == true
    }

    private var pinchStart = CGPoint.zero
    private var handStart = CGPoint.zero
    private var lastClickTime = Date.distantPast
    private var lastClickPoint = CGPoint.zero

    static func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // Cursorul se mișcă de 120 de ori pe secundă, între cadrele camerei.
    func moveCursor(to point: CGPoint) {
        startTimer()
        // Modul de precizie: mișcarea este redusă la un sfert.
        guard Self.precision else {
            precisionAnchor = nil
            target = point
            return
        }
        let anchor = precisionAnchor ?? point
        if precisionAnchor == nil {
            precisionAnchor = point
            precisionBase = cursor
        }
        target = CGPoint(x: precisionBase.x + (point.x - anchor.x) * 0.25,
                         y: precisionBase.y + (point.y - anchor.y) * 0.25)
    }

    private func startTimer() {
        guard timer == nil else { return }
        cursor = CGEvent(source: nil)?.location ?? .zero
        target = cursor
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        updateMagnet()
        let goal = snapped ?? target
        let dx = goal.x - cursor.x
        let dy = goal.y - cursor.y
        let now = Date()
        let dt = min(now.timeIntervalSince(lastTick), 0.033)
        lastTick = now
        // Când mâna stă, lăsăm mouse-ul fizic liber.
        guard hypot(dx, dy) > 0.5 || hypot(velocity.x, velocity.y) > 5 else { return }
        // Arc amortizat critic: pornește și se oprește lin, fără să treacă de țintă.
        let omega = 1.6 / smoothing
        let decay = CGFloat(exp(-omega * dt))
        let w = CGFloat(omega), t = CGFloat(dt)
        let tempX = (velocity.x - w * dx) * t
        let tempY = (velocity.y - w * dy) * t
        velocity = CGPoint(x: (velocity.x - w * tempX) * decay, y: (velocity.y - w * tempY) * decay)
        cursor = CGPoint(x: goal.x + (-dx + tempX) * decay, y: goal.y + (-dy + tempY) * decay)

        post(drag == .mouse ? .leftMouseDragged : .mouseMoved, at: cursor)

        if drag == .window, let grabbedWindow {
            mover.move(grabbedWindow, to: CGPoint(x: cursor.x - grabOffset.x,
                                                  y: cursor.y - grabOffset.y))
        }
    }

    // Sare pe buton când ajungi foarte aproape de el.
    private func updateMagnet() {
        guard drag == .none else {
            snapped = nil
            return
        }
        let now = Date()
        guard now.timeIntervalSince(checkedTime) > 0.09,
              hypot(target.x - checkedTarget.x, target.y - checkedTarget.y) > 3 else { return }
        checkedTime = now
        checkedTarget = target
        // Odată lipit, rămâne până te depărtezi clar (fără pâlpâire).
        if let current = snapped, hypot(target.x - current.x, target.y - current.y) < magnetRadius * 0.5 { return }
        guard !magnetBusy else { return }
        magnetBusy = true
        let asked = target
        let radius: CGFloat = Self.precision ? 20 : magnetRadius
        // Interogarea butoanelor durează, așa că rulează în fundal.
        magnetQueue.async { [weak self] in
            let point = Magnet.point(near: asked, radius: radius)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.magnetBusy = false
                    // Rezultatul contează doar dacă ținta nu s-a mutat între timp.
                    guard hypot(self.target.x - asked.x, self.target.y - asked.y) < radius else { return }
                    self.snapped = point == asked ? nil : point
                }
            }
        }
    }

    private func post(_ type: CGEventType, at point: CGPoint, clicks: Int64 = 1,
                      button: CGMouseButton = .left) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type,
                            mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: clicks)
        event?.setIntegerValueField(.eventSourceUserData, value: 0x4A52) // marcaj „de la Jarvis”
        event?.post(tap: .cghidEventTap)
    }

    func click(right: Bool) {
        startTimer()
        target = cursor // cursorul rămâne pe țintă

        // Dacă nu l-am mișcat noi, folosim poziția reală a mouse-ului.
        let point = Magnet.point(near: CGEvent(source: nil)?.location ?? cursor)
        let isDouble = !right && Date().timeIntervalSince(lastClickTime) < 0.9
            && hypot(point.x - lastClickPoint.x, point.y - lastClickPoint.y) < 40
        let clicks: Int64 = isDouble ? 2 : 1

        post(right ? .rightMouseDown : .leftMouseDown, at: point, clicks: clicks,
             button: right ? .right : .left)
        post(right ? .rightMouseUp : .leftMouseUp, at: point, clicks: clicks,
             button: right ? .right : .left)

        lastClickTime = right || isDouble ? .distantPast : Date()
        lastClickPoint = point
    }

    // Pinch cu arătătorul = doar tragere.
    func pinchBegan(at handPoint: CGPoint) {
        startTimer()
        drag = .pending
        target = cursor
        pinchStart = Magnet.point(near: cursor, radius: magnetRadius)
        handStart = handPoint
    }

    func pinchMoved(to handPoint: CGPoint) {
        guard drag != .none else { return }
        let dx = handPoint.x - handStart.x
        let dy = handPoint.y - handStart.y

        if drag == .pending {
            guard hypot(dx, dy) > 15 else { return }
            // Taburile se trag cu mouse-ul; restul mută fereastra.
            if !isTab(at: pinchStart), grab(at: pinchStart) {
                drag = .window
            } else {
                drag = .mouse
                post(.leftMouseDown, at: pinchStart)
            }
        }
        target = CGPoint(x: pinchStart.x + dx, y: pinchStart.y + dy)
    }

    func pinchEnded() {
        if drag == .window, let grabbedWindow {
            mover.move(grabbedWindow, to: CGPoint(x: target.x - grabOffset.x, y: target.y - grabOffset.y))
            snap(grabbedWindow, at: target)
            raise(grabbedWindow)
        }
        let droppedTab = drag == .mouse
        let drop = target
        if droppedTab { cursor = target; post(.leftMouseDragged, at: cursor) }
        release()
        // Tabul scos din fereastră devine o fereastră nouă; o aducem deasupra.
        if droppedTab {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard let self, let window = self.window(at: drop) else { return }
                self.raise(window)
            }
        }
    }

    func resizeBegan() {
        release()
        let point = CGEvent(source: nil)?.location ?? cursor
        guard grab(at: point), let window = grabbedWindow else { return }

        var sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef)
        guard let sizeRef else {
            grabbedWindow = nil
            return
        }
        var size = CGSize.zero
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        startFrame = CGRect(x: point.x - grabOffset.x, y: point.y - grabOffset.y,
                            width: size.width, height: size.height)
    }

    func resize(by factor: CGFloat) {
        guard let window = grabbedWindow else { return }
        let size = CGSize(width: max(300, startFrame.width * factor),
                          height: max(200, startFrame.height * factor))
        let origin = CGPoint(x: startFrame.midX - size.width / 2,
                             y: startFrame.midY - size.height / 2)
        mover.move(window, to: origin, size: size)
    }

    // Mâna a dispărut sau gesturile s-au oprit: eliberăm totul, fără click.
    func stopPointer() {
        release()
        timer?.invalidate()
        timer = nil
    }

    private func release() {
        if drag == .mouse { post(.leftMouseUp, at: cursor) }
        drag = .none
        snapped = nil
        velocity = .zero
        checkedTarget = .zero
        grabbedWindow = nil
        target = cursor
    }

    private func isTab(at point: CGPoint) -> Bool {
        var element: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
                                         Float(point.x), Float(point.y), &element)
        guard let element else { return false }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        return role as? String == kAXRadioButtonRole
    }

    private func window(at point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
                                         Float(point.x), Float(point.y), &element)
        guard let element else { return nil }

        var windowRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowRef)
        let window: AXUIElement
        if let windowRef {
            window = windowRef as! AXUIElement
        } else {
            window = element
        }

        var roleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef)
        return roleRef as? String == kAXWindowRole ? window : nil
    }

    // Aduce fereastra și aplicația ei în față.
    private func raise(_ window: AXUIElement) {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    private func grab(at point: CGPoint) -> Bool {
        guard let window = window(at: point) else { return false }
        raise(window)
        // Unele aplicații animează fiecare mutare; dezactivăm asta.
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                                     "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)

        var positionRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionRef)
        guard let positionRef else { return false }
        var origin = CGPoint.zero
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &origin)

        grabOffset = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        AXUIElementSetMessagingTimeout(window, 0.05)
        grabbedWindow = window
        return true
    }

    // Fereastra lăsată la margine ocupă jumătate de ecran; sus = tot ecranul.
    private func snap(_ window: AXUIElement, at point: CGPoint) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for screen in NSScreen.screens {
            let full = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY,
                              width: screen.frame.width, height: screen.frame.height)
            guard full.insetBy(dx: -1, dy: -1).contains(point) else { continue }
            var area = CGRect(x: screen.visibleFrame.minX, y: top - screen.visibleFrame.maxY,
                              width: screen.visibleFrame.width, height: screen.visibleFrame.height)
            if point.x < full.minX + 30 {
                area.size.width /= 2
            } else if point.x > full.maxX - 30 {
                area.size.width /= 2
                area.origin.x += area.width
            } else if point.y > full.minY + 30 {
                return
            }
            var origin = area.origin
            var size = area.size
            if let value = AXValueCreate(.cgPoint, &origin) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            }
            if let value = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
            }
            return
        }
    }

    func scroll(_ pixels: Int32) {
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                wheel1: pixels, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }

    func typeText(_ text: String) {
        for character in text {
            let units = Array(String(character).utf16)
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: isDown)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    func openApp(named name: String) -> Bool {
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = key(name)
        guard !wanted.isEmpty else { return false }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities"]
        let apps = folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { $0.hasSuffix(".app") }
                .map { URL(fileURLWithPath: folder).appendingPathComponent($0) }
        }
        func title(_ url: URL) -> String { key(url.deletingPathExtension().lastPathComponent) }
        guard let url = apps.first(where: { title($0) == wanted })
                ?? apps.first(where: { title($0).contains(wanted) }) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    // Taste multimedia: 0 volum sus, 1 jos, 7 mut, 16 redare/pauză.
    func mediaKey(_ key: Int) {
        for state in [0xA, 0xB] {
            NSEvent.otherEvent(with: .systemDefined, location: .zero,
                               modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                               timestamp: 0, windowNumber: 0, context: nil,
                               subtype: 8, data1: (key << 16) | (state << 8), data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }

    func shortcut(_ key: CGKeyCode, _ flags: CGEventFlags = []) {
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    func changeVolume(up: Bool) {
        let key = up ? 0 : 1 // tastele multimedia: volum sus / jos
        for state in [0xA, 0xB] { // apăsare, eliberare
            NSEvent.otherEvent(with: .systemDefined, location: .zero,
                               modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                               timestamp: 0, windowNumber: 0, context: nil,
                               subtype: 8, data1: (key << 16) | (state << 8), data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }

    func switchTab(forward: Bool) {
        // Control+Tab / Control+Shift+Tab
        let flags: CGEventFlags = forward ? .maskControl : [.maskControl, .maskShift]
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    func quitFrontmostApp() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != "com.apple.finder",
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        // Command+Q, ca de la tastatură.
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: isDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}
