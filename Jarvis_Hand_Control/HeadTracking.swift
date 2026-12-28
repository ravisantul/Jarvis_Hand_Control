import Foundation
import AppKit

// Capul mișcă cursorul ca un mouse; o clipire lungă dă click.
@MainActor
final class HeadController {
    var onStatus: ((String) -> Void)?

    private let system = SystemController()
    private var filterX = OneEuroFilter(minCutoff: 0.7, beta: 0.06)
    private var filterY = OneEuroFilter(minCutoff: 0.7, beta: 0.06)
    private var previous: CGPoint?
    private var position: CGPoint?
    private var baseline: Double?
    private var closedSince: Date?
    private var settle = 0
    private var sensitivity: Double {
        get { UserDefaults.standard.object(forKey: "headSpeed") as? Double ?? 9 }
        set { UserDefaults.standard.set(newValue, forKey: "headSpeed") }
    }

    func adjustSpeed(faster: Bool) {
        sensitivity = min(max(sensitivity * (faster ? 1.25 : 0.8), 3), 30)
        onStatus?(faster ? "Mai rapid" : "Mai lent")
    }

    func stop() {
        previous = nil
        position = nil
        closedSince = nil
        baseline = nil
        filterX = OneEuroFilter(minCutoff: 0.7, beta: 0.06)
        filterY = OneEuroFilter(minCutoff: 0.7, beta: 0.06)
        system.stopPointer()
    }

    func handle(_ sample: GazeSample) {
        let nose = CGPoint(x: filterX.filter(Double(sample.nose.x)),
                           y: filterY.filter(Double(sample.nose.y)))
        let open = baseline ?? sample.openness
        let ratio = sample.openness / max(open, 0.01)
        if ratio < 0.65 {
            if closedSince == nil { closedSince = Date() }
            return
        }
        if let since = closedSince {
            closedSince = nil
            settle = 4
            if (0.3...1.2).contains(Date().timeIntervalSince(since)) {
                system.click(right: false)
                onStatus?("Click")
            }
        }
        if ratio > 0.8 { baseline = open + 0.02 * (sample.openness - open) }

        defer { previous = nose }
        guard let last = previous else { return }
        if settle > 0 {
            settle -= 1
            return
        }
        let dx = Double(last.x - nose.x)
        let dy = Double(last.y - nose.y)
        let speed = hypot(dx, dy)
        let dead = 0.15 // zgomotul camerei
        guard speed > dead else { return }
        // Curbă continuă: foarte fin la mișcări mici, rapid la mișcări mari.
        let curve = min(speed / 4, 1)
        let gain = sensitivity * (0.25 + 2.75 * curve * curve) * (speed - dead) / speed

        let mouse = CGEvent(source: nil)?.location ?? .zero
        var point = position ?? mouse
        if hypot(point.x - mouse.x, point.y - mouse.y) > 200 { point = mouse }
        point.x += CGFloat(dx * gain)
        point.y += CGFloat(dy * gain)
        point = onScreen(point)
        position = point
        system.smoothing = 0.05
        system.magnetRadius = 32 // mic, ca să nu rămână lipit la mișcări fine
        system.moveCursor(to: point)
    }

    private func onScreen(_ point: CGPoint) -> CGPoint {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &count)
        return ids.prefix(Int(count)).map { id -> CGPoint in
            let area = CGDisplayBounds(id)
            return CGPoint(x: min(max(point.x, area.minX), area.maxX - 1),
                           y: min(max(point.y, area.minY), area.maxY - 1))
        }.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) } ?? point
    }
}
