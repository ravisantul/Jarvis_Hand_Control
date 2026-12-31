import SwiftUI
import AppKit
import ApplicationServices

// Efectele pe tot ecranul: zborul particulelor, undele și fulgerul de captură.
struct Effect {
    enum Kind { case travel, ripple, flash }
    let kind: Kind
    let start = Date()
    let origin: CGPoint // coordonate AppKit (y crește în sus)
    let target: CGPoint
    let color: Color
    var window: CGRect = .zero // destinația ferestrei (coordonate AppKit)
    var source: CGRect = .zero // de unde pleacă

    var duration: Double {
        switch kind {
        case .travel: return 2.9
        case .ripple: return 1.1
        case .flash: return 0.6
        }
    }
}

private struct EffectView: View {
    let effect: Effect
    let screen: CGRect

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSince(effect.start)
                guard time < effect.duration else { return }
                context.blendMode = .plusLighter
                func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screen.minX, y: screen.maxY - p.y) }
                switch effect.kind {
                case .travel:
                    // Fără fereastră, particulele înconjoară doar ținta.
                    let around = CGRect(x: effect.target.x - 60, y: effect.target.y - 40, width: 120, height: 80)
                    func box(_ rect: CGRect) -> CGRect {
                        CGRect(origin: local(CGPoint(x: rect.minX, y: rect.maxY)), size: rect.size)
                    }
                    let hasWindow = effect.window.width > 0
                    pull(&context, time, brain: local(effect.origin),
                         from: box(hasWindow ? effect.source : around), to: box(hasWindow ? effect.window : around))
                case .ripple:
                    let center = local(effect.origin)
                    for ring in 0..<3 {
                        let progress = time / effect.duration - Double(ring) * 0.15
                        guard progress > 0 else { continue }
                        let r = CGFloat(40 + progress * 150)
                        context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r,
                                                              width: r * 2, height: r * 2)),
                                       with: .color(effect.color.opacity(max(0, 1 - progress))), lineWidth: 3)
                    }
                case .flash:
                    context.fill(Path(CGRect(origin: .zero, size: size)),
                                 with: .color(.white.opacity(0.55 * max(0, 1 - time / effect.duration))))
                }
            }
        }
        .ignoresSafeArea()
    }

    // Pornire și oprire lină (accelerația începe și se termină la zero).
    private func ease(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    // Particulele pleacă din creier, apucă fereastra, o trag la destinație și se întorc.
    private func pull(_ context: inout GraphicsContext, _ time: Double, brain: CGPoint,
                      from: CGRect, to: CGRect) {
        // Numărul de particule crește cu mărimea ferestrei, ca marginea să fie continuă.
        let count = Int(min(max((from.width + from.height) / 2.5, 500), 1600))

        // Fereastra și conturul se mișcă după aceeași curbă.
        func frame(_ moment: Double) -> CGRect {
            let t = CGFloat(ease((moment - 0.8) / 1.0))
            return CGRect(x: from.minX + (to.minX - from.minX) * t, y: from.minY + (to.minY - from.minY) * t,
                          width: from.width + (to.width - from.width) * t,
                          height: from.height + (to.height - from.height) * t)
        }

        // Al i-lea punct de pe conturul ferestrei.
        func edge(_ fraction: CGFloat, _ rect: CGRect) -> CGPoint {
            var d = fraction * 2 * (rect.width + rect.height)
            if d < rect.width { return CGPoint(x: rect.minX + d, y: rect.minY) }
            d -= rect.width
            if d < rect.height { return CGPoint(x: rect.maxX, y: rect.minY + d) }
            d -= rect.height
            if d < rect.width { return CGPoint(x: rect.maxX - d, y: rect.maxY) }
            d -= rect.width
            return CGPoint(x: rect.minX, y: rect.maxY - d)
        }

        func mix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * CGFloat(t), y: a.y + (b.y - a.y) * CGFloat(t))
        }

        func position(_ index: Int, _ moment: Double) -> CGPoint {
            let node = BrainShape.nodes[index % BrainShape.nodes.count]
            let delay = Double(index % 29) / 29 * 0.15
            let home = CGPoint(x: brain.x + CGFloat(node.x * 88), y: brain.y + CGFloat(node.y * 88))
            var held = edge(CGFloat(index) / CGFloat(count), frame(moment))
            held.x += CGFloat(sin(moment * 9 + Double(index)) * 2.5)
            held.y += CGFloat(cos(moment * 8 + Double(index)) * 2.5)
            let go = ease((moment - delay) / 0.65)
            var p = mix(home, held, go)
            let bend = CGFloat((Double(index % 19) / 19 - 0.5) * 200) * CGFloat(sin(go * .pi))
            p.x += bend
            p.y -= abs(bend) * 0.4
            return mix(p, home, ease((moment - 1.95 - delay) / 0.7))
        }

        // Toate liniile și punctele se desenează dintr-o dată: mult mai fluid.
        var trails = Path()
        var dots = Path()
        for index in 0..<count {
            let now = position(index, time)
            trails.move(to: position(index, time - 0.03))
            trails.addLine(to: now)
            let r: CGFloat = index % 6 == 0 ? 2.6 : 1.7
            dots.addEllipse(in: CGRect(x: now.x - r, y: now.y - r, width: r * 2, height: r * 2))
        }
        var glow = context
        glow.addFilter(.blur(radius: 5))
        let style = StrokeStyle(lineWidth: 3, lineCap: .round)
        glow.stroke(trails, with: .color(effect.color), style: style)
        context.stroke(trails, with: .color(effect.color), style: style)
        context.fill(dots, with: .color(.white.opacity(0.9)))

        // Linie exact pe marginea ferestrei, cât particulele o țin.
        let held = ease((time - 0.65) / 0.2) * (1 - ease((time - 1.9) / 0.2))
        if held > 0.01 {
            let outline = Path(roundedRect: frame(time), cornerRadius: 12)
            glow.stroke(outline, with: .color(effect.color.opacity(held)), lineWidth: 8)
            context.stroke(outline, with: .color(.white.opacity(held * 0.85)), lineWidth: 2)
        }
    }
}

@MainActor
final class EffectPlayer {
    private var panels: [NSPanel] = []
    private var generation = 0

    // Câte o fereastră pe fiecare monitor, fără să prindă clickuri.
    func play(_ effect: Effect) {
        clear()
        let current = generation
        panels = NSScreen.screens.map { screen in
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let host = NSHostingView(rootView: EffectView(effect: effect, screen: screen.frame))
            host.sizingOptions = [] // fereastra rămâne cât tot monitorul
            panel.contentView = host
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            return panel
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(effect.duration * 1_000_000_000))
            guard current == generation else { return }
            clear()
        }
    }

    func clear() {
        generation += 1
        panels.forEach { $0.orderOut(nil) }
        panels = []
    }
}

// Mută fereastra aplicației de la un dreptunghi la altul, în același ritm cu particulele.
@MainActor
final class WindowPuller {
    private var timer: Timer?
    private var restore: (() -> Void)?
    private let mover = WindowMover()

    // Așteaptă până când fereastra își termină deschiderea și are mărimea finală.
    func prepare(_ name: String) async -> (window: AXUIElement, rect: CGRect)? {
        guard let url = AppFinder.find(name), let bundle = Bundle(url: url)?.bundleIdentifier else { return nil }
        var last: CGRect?
        var latest: (window: AXUIElement, rect: CGRect)?
        for _ in 0..<30 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first,
               let found = AppLocator.window(app) {
                if found.rect == last { return found }
                last = found.rect
                latest = found
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return latest
    }

    // Dreptunghiurile sunt în coordonate AppKit.
    func move(_ window: AXUIElement, from: CGRect, to: CGRect, start: Date) {
        finish()
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let begin = CGPoint(x: from.minX, y: top - from.maxY)
        let end = CGPoint(x: to.minX, y: top - to.maxY)
        let mover = self.mover
        // Orice s-ar întâmpla, fereastra ajunge la destinație cu mărimea corectă.
        restore = { mover.move(window, to: end, size: to.size) }
        mover.move(window, to: begin)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let x = min(max((Date().timeIntervalSince(start) - 0.8) / 1.0, 0), 1)
                let t = CGFloat(x * x * x * (x * (x * 6 - 15) + 10))
                // Doar poziția se animă; redimensionarea la fiecare cadru ar sacada.
                mover.move(window, to: CGPoint(x: begin.x + (end.x - begin.x) * t,
                                               y: begin.y + (end.y - begin.y) * t))
                if x >= 1 { self?.finish() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func finish() {
        timer?.invalidate()
        timer = nil
        restore?()
        restore = nil
    }
}

// Unde se află aplicația pe ecran: fereastra ei sau, dacă nu are, iconița din Dock.
@MainActor
enum AppLocator {
    // Fereastra principală și dreptunghiul ei în coordonate AppKit.
    static func window(_ app: NSRunningApplication) -> (window: AXUIElement, rect: CGRect)? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        var chosen = attribute(element, kAXMainWindowAttribute) ?? attribute(element, kAXFocusedWindowAttribute)
        if chosen == nil {
            chosen = (attribute(element, kAXWindowsAttribute) as? [AXUIElement])?.first
        }
        guard let chosen else { return nil }
        let window = chosen as! AXUIElement
        guard let position = attribute(window, kAXPositionAttribute),
              let size = attribute(window, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        guard extent.width > 100 else { return nil }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        AXUIElementSetMessagingTimeout(window, 0.05)
        return (window, CGRect(x: origin.x, y: top - origin.y - extent.height,
                               width: extent.width, height: extent.height))
    }

    static func point(for name: String) async -> CGPoint {
        let screen = NSScreen.main?.frame ?? .zero
        let fallback = CGPoint(x: screen.midX, y: screen.midY)
        guard let url = AppFinder.find(name), let bundle = Bundle(url: url)?.bundleIdentifier else {
            return fallback
        }
        for _ in 0..<12 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first,
               let center = windowCenter(app) {
                return center
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return dockPoint(url.deletingPathExtension().lastPathComponent) ?? fallback
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    // Accessibility numără de sus în jos, AppKit de jos în sus.
    private static func center(_ element: AXUIElement) -> CGPoint? {
        guard let position = attribute(element, kAXPositionAttribute),
              let size = attribute(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: origin.x + extent.width / 2, y: top - origin.y - extent.height / 2)
    }

    private static func windowCenter(_ app: NSRunningApplication) -> CGPoint? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement],
              let window = windows.first else { return nil }
        return center(window)
    }

    private static func dockPoint(_ title: String) -> CGPoint? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let element = AXUIElementCreateApplication(dock.processIdentifier)
        let lists = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for list in lists {
            for item in attribute(list, kAXChildrenAttribute) as? [AXUIElement] ?? []
            where attribute(item, kAXTitleAttribute) as? String == title {
                return center(item)
            }
        }
        return nil
    }
}
