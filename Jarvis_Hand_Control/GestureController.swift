import Foundation
import CoreGraphics
import AppKit

// Filtru „One Euro”: stabil când mâna stă, rapid când se mișcă.
struct OneEuroFilter {
    private var value: Double?
    private var speed = 0.0
    private var time = Date()

    var minCutoff = 1.6
    var beta = 12.0

    init(minCutoff: Double = 1.6, beta: Double = 12.0) {
        self.minCutoff = minCutoff
        self.beta = beta
    }

    mutating func filter(_ raw: Double) -> Double {
        let now = Date()
        guard let previous = value else {
            value = raw
            time = now
            return raw
        }
        let dt = max(now.timeIntervalSince(time), 1.0 / 120)
        time = now
        func alpha(_ cutoff: Double) -> Double { 1 / (1 + 1 / (2 * .pi * cutoff * dt)) }
        speed += alpha(1) * ((raw - previous) / dt - speed)
        let result = previous + alpha(minCutoff + beta * abs(speed)) * (raw - previous)
        value = result
        return result
    }
}

// Transformă gesturile în acțiuni.
@MainActor
final class GestureController {
    var onStatus: ((String) -> Void)?

    private let system = SystemController()
    private var candidate = Gesture.none
    private var current = Gesture.none
    private var frames = 0
    private var misses = 0
    private var lost = 0
    private var filterX = OneEuroFilter(minCutoff: 0.9, beta: 14)
    private var filterY = OneEuroFilter(minCutoff: 0.9, beta: 14)
    private var lastPointer = CGPoint.zero
    private var reference = CGPoint.zero
    private var swiped = false
    private var scrolling = false
    // „Trăgaciul”: deget mare desfăcut, apoi lipit, apoi desfăcut = click.
    private var triggerArmed = false
    private var pressedSince: Date?
    private var pressedRight = false
    private var otherFrames = 0
    private var paused = false
    private var lastClose = Date.distantPast
    private var quitAsked: (date: Date, app: pid_t)?
    private var drawEnd: Date?
    private var lastStroke = Date()
    private var stroke: [CGPoint] = []
    private var cornerStart: Date?
    private var cornerShown = -1
    private var cornerSums = [CGPoint](repeating: .zero, count: 4)
    private var cornerCounts = [Int](repeating: 0, count: 4)
    private var corners: [Double] = UserDefaults.standard.array(forKey: "corners") as? [Double] ?? []

    func startDrawing() {
        reset()
        stroke = []
        drawEnd = Date().addingTimeInterval(9)
        onStatus?("Desenează cu arătătorul: cerc = captură, Z = anulare")
    }

    func calibrateCorners() {
        reset()
        cornerSums = [CGPoint](repeating: .zero, count: 4)
        cornerCounts = [Int](repeating: 0, count: 4)
        cornerStart = Date()
        cornerShown = -1
    }

    private func collectCorner(_ hands: [HandPose], since start: Date) {
        let time = Date().timeIntervalSince(start)
        let step = Int(time / 3)
        let names = ["stânga-sus", "dreapta-sus", "dreapta-jos", "stânga-jos"]
        if step < 4 {
            if step != cornerShown {
                cornerShown = step
                onStatus?("Ține mâna în colțul \(names[step])")
            }
            if time - Double(step) * 3 > 1.2, let hand = hands.first {
                cornerSums[step].x += hand.position.x
                cornerSums[step].y += hand.position.y
                cornerCounts[step] += 1
            }
            return
        }
        cornerStart = nil
        guard cornerCounts.allSatisfy({ $0 > 8 }) else {
            onStatus?("Calibrare nereușită")
            return
        }
        corners = (0..<4).flatMap { i in
            [Double(cornerSums[i].x) / Double(cornerCounts[i]), Double(cornerSums[i].y) / Double(cornerCounts[i])]
        }
        UserDefaults.standard.set(corners, forKey: "corners")
        onStatus?("Zona de confort salvată")
    }

    // Transformă patrulaterul tău în tot ecranul (interpolare biliniară inversă).
    private func unit(_ hand: CGPoint) -> CGPoint {
        guard corners.count == 8 else {
            return CGPoint(x: (hand.x - area.minX) / area.width, y: (hand.y - area.minY) / area.height)
        }
        let c = corners
        var u = 0.5, v = 0.5
        for _ in 0..<10 {
            let fx = (1 - v) * ((1 - u) * c[0] + u * c[2]) + v * (u * c[4] + (1 - u) * c[6]) - Double(hand.x)
            let fy = (1 - v) * ((1 - u) * c[1] + u * c[3]) + v * (u * c[5] + (1 - u) * c[7]) - Double(hand.y)
            let ax = (1 - v) * (c[2] - c[0]) + v * (c[4] - c[6])
            let ay = (1 - v) * (c[3] - c[1]) + v * (c[5] - c[7])
            let bx = (1 - u) * (c[6] - c[0]) + u * (c[4] - c[2])
            let by = (1 - u) * (c[7] - c[1]) + u * (c[5] - c[3])
            let det = ax * by - bx * ay
            guard abs(det) > 1e-9 else { break }
            u -= (fx * by - bx * fy) / det
            v -= (ax * fy - fx * ay) / det
        }
        return CGPoint(x: u, y: v)
    }

    private func finishDrawing() {
        drawEnd = nil
        guard stroke.count > 20, let first = stroke.first, let last = stroke.last else {
            onStatus?("Desen prea scurt")
            return
        }
        let xs = stroke.map(\.x), ys = stroke.map(\.y)
        let size = hypot(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        let center = CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
        var turned = 0.0
        var previous = atan2(Double(first.y - center.y), Double(first.x - center.x))
        for point in stroke {
            let angle = atan2(Double(point.y - center.y), Double(point.x - center.x))
            var step = angle - previous
            if step > .pi { step -= 2 * .pi }
            if step < -.pi { step += 2 * .pi }
            turned += step
            previous = angle
        }
        let a = stroke.indices.prefix(stroke.count * 2 / 3).max { stroke[$0].x < stroke[$1].x } ?? 0
        let b = stroke.indices.dropFirst(a).min { stroke[$0].x < stroke[$1].x } ?? a

        if size > 0.15, hypot(last.x - first.x, last.y - first.y) < size * 0.35, abs(turned) > 5 {
            system.shortcut(20, [.maskCommand, .maskShift]) // Command+Shift+3
            onStatus?("Captură de ecran")
        } else if stroke[a].x - first.x > 0.12, stroke[a].x - stroke[b].x > 0.1,
                  stroke[b].y - stroke[a].y > 0.08, last.x - stroke[b].x > 0.12 {
            system.shortcut(6, .maskCommand) // Command+Z
            onStatus?("Anulat")
        } else {
            onStatus?("N-am recunoscut desenul")
        }
    }

    // Închidere doar după confirmare: al doilea pumn sau „yes”.
    func confirmQuit() {
        guard let asked = quitAsked, Date().timeIntervalSince(asked.date) < 5 else { return }
        quitAsked = nil
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == asked.app else { return }
        system.quitFrontmostApp()
    }

    private func askOrQuit() {
        if let asked = quitAsked, Date().timeIntervalSince(asked.date) < 5 {
            confirmQuit()
        } else if let app = NSWorkspace.shared.frontmostApplication {
            quitAsked = (Date(), app.processIdentifier)
            onStatus?("Închid \(app.localizedName ?? "aplicația")? Deschide palma și fă iar pumn, sau spune „yes”.")
        }
    }

    private var usingTwoHands = false
    private var twoFrames = 0
    private var singleFrames = 0
    private var resizeFrames = 0
    private var resizeBreaks = 0
    private var startSpread: CGFloat = 1
    private var command = Gesture.none
    private var commandFrames = 0
    private var clickArmed = true

    private var calibrationEnd: Date?
    private var calibrationPoints: [CGPoint] = []
    // Zona din imagine care acoperă toate monitoarele.
    private var area: CGRect = {
        let saved = UserDefaults.standard.array(forKey: "handArea") as? [Double] ?? []
        guard saved.count == 4 else { return CGRect(x: 0.18, y: 0.18, width: 0.64, height: 0.64) }
        return CGRect(x: saved[0], y: saved[1], width: saved[2], height: saved[3])
    }()

    func calibrate() {
        reset()
        corners = []
        UserDefaults.standard.removeObject(forKey: "corners")
        calibrationPoints = []
        calibrationEnd = Date().addingTimeInterval(8)
        onStatus?("Calibrare: mișcă mâna în toate colțurile zonei comode (8 secunde)")
    }

    func endSession() {
        paused = false
        drawEnd = nil
        cornerStart = nil
        reset()
    }

    func reset() {
        SystemController.precision = false
        triggerArmed = false
        pressedSince = nil
        scrolling = false
        candidate = .none
        current = .none
        frames = 0
        misses = 0
        lost = 0
        filterX = OneEuroFilter(minCutoff: 0.9, beta: 14)
        filterY = OneEuroFilter(minCutoff: 0.9, beta: 14)
        lastPointer = .zero
        usingTwoHands = false
        singleFrames = 0
        resizeFrames = 0
        resizeBreaks = 0
        command = .none
        commandFrames = 0
        clickArmed = true
        system.stopPointer()
    }

    func handle(_ hands: [HandPose]) {
        if let cornerStart {
            collectCorner(hands, since: cornerStart)
            return
        }
        if let drawEnd {
            if let hand = hands.first, hand.gesture == .point {
                stroke.append(smooth(hand.position))
                lastStroke = Date()
            }
            let done = stroke.count > 20 && Date().timeIntervalSince(lastStroke) > 0.6
            if done || Date() > drawEnd { finishDrawing() }
            return
        }
        if let end = calibrationEnd {
            if let hand = hands.first { calibrationPoints.append(hand.position) }
            if Date() > end { finishCalibration() }
            return
        }
        var hands = hands
        if hands.count >= 2 {
            twoFrames += 1
            if usingTwoHands || twoFrames > 6 {
                if !paused { handleTwo(left: hands[0], right: hands[1]) }
                return
            }
            hands = [hands[1]] // până atunci, doar mâna dreaptă
        } else {
            twoFrames = 0
        }
        if usingTwoHands, !hands.isEmpty {
            singleFrames += 1
            if singleFrames < 8 { return }
            reset()
        }
        guard let pose = hands.first else {
            lost += 1
            if lost > 6 { reset() }
            return
        }
        lost = 0

        if pose.gesture == candidate {
            frames += 1
            misses = 0
        } else {
            misses += 1
            if misses > 1 {
                candidate = pose.gesture
                frames = 1
                misses = 0
            }
        }

        let position = smooth(pose.position)

        let needed = candidate == .pinky ? 25 : (candidate == .fist ? 10 : 3)
        if candidate != current, frames >= needed {
            if current == .pinch { system.pinchEnded() }
            current = candidate
            reference = position
            swiped = false
            scrolling = false

            if current == .pinky {
                paused.toggle()
                system.stopPointer()
                onStatus?(paused ? "Pauză (ține degetul mic ca să continui)" : "Gesturi reluate")
            } else if !paused {
                if current == .pinch { system.pinchBegan(at: screenPoint(position)) }
                if current == .fist, Date().timeIntervalSince(lastClose) > 0.8 {
                    lastClose = Date()
                    askOrQuit()
                }
            }
        }

        if !paused { updateTrigger(pose) }
        guard !paused, pose.gesture == current else { return }
        // Cât timp degetul mare e lipit, cursorul stă pe țintă.
        if pressedSince != nil { return }

        switch current {
        case .point, .palm, .victory:
            let next = screenPoint(position)
            // Tremurul de câțiva pixeli nu mișcă cursorul.
            if hypot(next.x - lastPointer.x, next.y - lastPointer.y) > 4 {
                lastPointer = next
                system.moveCursor(to: next)
            }
        case .pinch:
            system.pinchMoved(to: screenPoint(position))
        case .rock:
            let moved = reference.y - position.y // pozitiv = mâna urcă
            if abs(moved) > 0.04 {
                system.changeVolume(up: moved > 0)
                reference = position
            }
        case .three:
            // Lateral = taburi; sus sau jos = derulare.
            let dx = position.x - reference.x
            let dy = reference.y - position.y
            if scrolling {
                if abs(dy) > 0.006 {
                    system.scroll(Int32(dy * 1800))
                    reference = position
                }
            } else if !swiped {
                if abs(dx) > 0.14, abs(dx) > abs(dy) {
                    system.swipe(forward: dx > 0)
                    swiped = true
                } else if abs(dy) > 0.04, abs(dy) > abs(dx) * 1.5 {
                    scrolling = true
                    reference = position
                }
            }
        case .fist, .pinky, .none:
            break
        }
    }

    private func updateTrigger(_ pose: HandPose) {
        guard pose.gesture == .point || pose.gesture == .victory else {
            // Un singur cadru greșit nu anulează apăsarea.
            otherFrames += 1
            if otherFrames > 1 {
                triggerArmed = false
                pressedSince = nil
            }
            return
        }
        otherFrames = 0
        // Ținut mai mult de 0,8 s nu mai e click, iar cursorul se mișcă din nou.
        if let since = pressedSince, Date().timeIntervalSince(since) > 0.8 { pressedSince = nil }
        guard let thumb = pose.thumb else { return }
        if thumb > 0.68 {
            if let since = pressedSince, Date().timeIntervalSince(since) < 1 {
                system.click(right: pressedRight)
                onStatus?(pressedRight ? "Click dreapta" : "Click")
            }
            pressedSince = nil
            triggerArmed = true
        } else if thumb < 0.48, triggerArmed {
            triggerArmed = false
            pressedSince = Date()
            pressedRight = pose.gesture == .victory
        }
    }

    private func handleTwo(left: HandPose, right: HandPose) {
        if !usingTwoHands {
            reset()
            usingTwoHands = true
        }
        singleFrames = 0
        lost = 0

        let spread = hypot((right.position.x - left.position.x) * 1.33,
                           right.position.y - left.position.y)

        if left.gesture == .pinch && right.gesture == .pinch {
            resizeBreaks = 0
            resizeFrames += 1
            if resizeFrames == 3 {
                startSpread = max(spread, 0.05)
                system.resizeBegan()
                onStatus?("Redimensionare")
            } else if resizeFrames > 3 {
                system.resize(by: spread / startSpread)
            }
            return
        }
        if resizeFrames > 0 {
            resizeBreaks += 1
            if resizeBreaks < 3 { return }
            resizeFrames = 0
            system.stopPointer()
        }

        // Pumnul mâinii stângi ținut = mod de precizie.
        SystemController.precision = left.gesture == .fist

        if left.gesture == command {
            commandFrames += 1
        } else {
            command = left.gesture
            commandFrames = 1
        }
        let pointing = right.gesture == .palm || right.gesture == .point

        if command == .point || command == .victory {
            if clickArmed, commandFrames >= 4, pointing {
                system.click(right: command == .victory)
                onStatus?(command == .victory ? "Click dreapta" : "Click")
                clickArmed = false
            }
        } else {
            if commandFrames >= 2 { clickArmed = true }
            if pointing { system.moveCursor(to: screenPoint(smooth(right.position))) }
        }
    }

    private func finishCalibration() {
        calibrationEnd = nil
        let xs = calibrationPoints.map(\.x).sorted()
        let ys = calibrationPoints.map(\.y).sorted()
        guard xs.count > 30, xs[xs.count * 95 / 100] - xs[xs.count * 5 / 100] > 0.2,
              ys[ys.count * 95 / 100] - ys[ys.count * 5 / 100] > 0.15 else {
            onStatus?("Calibrare nereușită: mișcă mâna pe o zonă mai mare")
            return
        }
        let measured = CGRect(x: xs[xs.count * 5 / 100], y: ys[ys.count * 5 / 100],
                              width: xs[xs.count * 95 / 100] - xs[xs.count * 5 / 100],
                              height: ys[ys.count * 95 / 100] - ys[ys.count * 5 / 100])
        // Media cu calibrarea anterioară, dacă există.
        if UserDefaults.standard.array(forKey: "handArea") != nil {
            area = CGRect(x: (area.minX + measured.minX) / 2, y: (area.minY + measured.minY) / 2,
                          width: (area.width + measured.width) / 2,
                          height: (area.height + measured.height) / 2)
        } else {
            area = measured
        }
        UserDefaults.standard.set([area.minX, area.minY, area.width, area.height].map { Double($0) },
                                  forKey: "handArea")
        onStatus?("Calibrare salvată")
    }

    private func smooth(_ point: CGPoint) -> CGPoint {
        CGPoint(x: filterX.filter(Double(point.x)), y: filterY.filter(Double(point.y)))
    }

    private func screenPoint(_ hand: CGPoint) -> CGPoint {
        func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &count)
        let screens = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        guard let first = screens.first else { return .zero }
        let all = screens.dropFirst().reduce(first) { $0.union($1) }

        let target = CGPoint(x: all.minX + clamp(unit(hand).x) * all.width,
                             y: all.minY + clamp(unit(hand).y) * all.height)

        let candidates = screens.map { screen in
            CGPoint(x: min(max(target.x, screen.minX), screen.maxX - 1),
                    y: min(max(target.y, screen.minY), screen.maxY - 1))
        }
        return candidates.min {
            hypot($0.x - target.x, $0.y - target.y) < hypot($1.x - target.x, $1.y - target.y)
        } ?? target
    }
}
