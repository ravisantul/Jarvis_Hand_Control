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
    var window: CGRect = .zero // fereastra trasă (coordonate AppKit)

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
                    var rect = CGRect(x: effect.target.x - 60, y: effect.target.y - 40, width: 120, height: 80)
                    if effect.window.width > 0 { rect = effect.window }
                    let top = local(CGPoint(x: rect.minX, y: rect.maxY))
                    pull(&context, time, brain: local(effect.origin), grab: local(effect.target),
                         window: CGRect(origin: top, size: rect.size))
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
    }

    // Pornire și oprire lină (accelerația începe și se termină la zero).
    private func ease(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    // Particulele pleacă din creier, apucă fereastra, o trag la locul ei și se întorc.
    private func pull(_ context: inout GraphicsContext, _ time: Double, brain: CGPoint,
                      grab: CGPoint, window: CGRect) {
        let count = 320
        let offset = CGPoint(x: grab.x - window.midX, y: grab.y - window.midY)
        var glow = context
        glow.addFilter(.blur(radius: 6))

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
            let delay = Double(index % 29) / 29 * 0.18
            let home = CGPoint(x: brain.x + CGFloat(node.x * 88), y: brain.y + CGFloat(node.y * 88))
            let angle = Double(index) * 2.39996 + moment * 5
            let ring = Double(12 + index % 40)
            let cloud = CGPoint(x: grab.x + CGFloat(cos(angle) * ring), y: grab.y + CGFloat(sin(angle) * ring))

            // Fereastra se mișcă după aceeași curbă ca particulele.
            let drag = ease((moment - 0.8) / 1.0)
            let rect = window.offsetBy(dx: offset.x * CGFloat(1 - drag), dy: offset.y * CGFloat(1 - drag))
            let wobble = CGFloat(sin(moment * 9 + Double(index)) * 4)
            var held = edge(CGFloat(index) / CGFloat(count), rect.insetBy(dx: -8, dy: -8))
            held.x += wobble
            held.y += wobble

            let go = ease((moment - delay) / 0.6)
            let bend = CGFloat((Double(index % 19) / 19 - 0.5) * 240) * CGFloat(sin(go * .pi))
            var p = mix(home, cloud, go)
            p.x += bend
            p.y -= abs(bend) * 0.4
            p = mix(p, held, ease((moment - 0.62) / 0.35))
            return mix(p, home, ease((moment - 1.95 - delay) / 0.7))
        }

        for index in 0..<count {
            let now = position(index, time)
            var trail = Path()
            trail.move(to: position(index, time - 0.035))
            trail.addLine(to: now)
            let style = StrokeStyle(lineWidth: index % 6 == 0 ? 3.5 : 2, lineCap: .round)
            glow.stroke(trail, with: .color(effect.color), style: style)
            context.stroke(trail, with: .color(index % 7 == 0 ? .white : effect.color), style: style)
            let r: CGFloat = index % 6 == 0 ? 2.6 : 1.6
            context.fill(Path(ellipseIn: CGRect(x: now.x - r, y: now.y - r, width: r * 2, height: r * 2)),
                         with: .color(.white.opacity(0.9)))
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
            panel.contentView = NSHostingView(rootView: EffectView(effect: effect, screen: screen.frame))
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

// Trage fereastra aplicației din punctul de apucare până la locul ei.
@MainActor
final class WindowPuller {
    private var timer: Timer?
    private var restore: (() -> Void)?

    func prepare(_ name: String) async -> (window: AXUIElement, rect: CGRect)? {
        guard let url = AppFinder.find(name), let bundle = Bundle(url: url)?.bundleIdentifier else { return nil }
        for _ in 0..<25 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first,
               let found = AppLocator.window(app) {
                return found
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    // `grab` și `rect` sunt în coordonate AppKit.
    func pull(_ window: AXUIElement, rect: CGRect, from grab: CGPoint, start: Date) {
        finish()
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let final = CGPoint(x: rect.minX, y: top - rect.maxY)
        let begin = CGPoint(x: final.x + grab.x - rect.midX, y: final.y - (grab.y - rect.midY))
        func move(_ origin: CGPoint) {
            var origin = origin
            if let value = AXValueCreate(.cgPoint, &origin) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            }
        }
        // Orice s-ar întâmpla, fereastra ajunge înapoi la locul ei.
        restore = { move(final) }
        move(begin)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let x = min(max((Date().timeIntervalSince(start) - 0.8) / 1.0, 0), 1)
                let t = CGFloat(x * x * x * (x * (x * 6 - 15) + 10))
                move(CGPoint(x: begin.x + (final.x - begin.x) * t, y: begin.y + (final.y - begin.y) * t))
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
        guard let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement],
              let window = windows.first,
              let position = attribute(window, kAXPositionAttribute),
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
