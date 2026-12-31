import SwiftUI
import AppKit

// Numerotarea monitoarelor: 1 este cel principal, restul de la stânga la dreapta.
@MainActor
enum Displays {
    static func id(_ screen: NSScreen) -> CGDirectDisplayID {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }

    // Se citește de fiecare dată, deci vede monitoarele conectate chiar acum.
    static func ordered() -> [NSScreen] {
        let chosen = UInt32(UserDefaults.standard.integer(forKey: "mainDisplay"))
        let screens = NSScreen.screens
        let main = screens.first { id($0) == chosen } ?? screens.first
        let others = screens.filter { $0 != main }.sorted {
            ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY)
        }
        return (main.map { [$0] } ?? []) + others
    }

    static func setMain(_ number: Int) -> Bool {
        let screens = ordered()
        guard screens.indices.contains(number - 1) else { return false }
        UserDefaults.standard.set(Int(id(screens[number - 1])), forKey: "mainDisplay")
        return true
    }

    static func number(of rect: CGRect) -> Int? {
        let areas = ordered().map { screen -> CGFloat in
            let common = screen.frame.intersection(rect)
            return common.isNull ? 0 : common.width * common.height
        }
        guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else { return nil }
        return best + 1
    }

    private static var labels: [NSPanel] = []

    // Afișează un număr mare pe fiecare monitor.
    static func identify() {
        labels.forEach { $0.orderOut(nil) }
        labels = ordered().enumerated().map { index, screen -> NSPanel in
            let frame = NSRect(x: screen.frame.midX - 130, y: screen.frame.midY - 110, width: 260, height: 220)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            let view = VStack {
                Text("\(index + 1)").font(.system(size: 120, weight: .bold))
                Text(index == 0 ? "principal" : screen.localizedName).font(.title3)
            }
            .foregroundStyle(.white)
            .frame(width: 260, height: 220)
            .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 24))
            panel.contentView = NSHostingView(rootView: view)
            panel.orderFrontRegardless()
            return panel
        }
        let shown = labels
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            shown.forEach { $0.orderOut(nil) }
        }
    }

    // Numerele de monitor dintr-o frază: „from display one to display two”.
    static func numbers(in words: [String]) -> [Int] {
        let values = ["1": 1, "one": 1, "first": 1, "main": 1, "primary": 1,
                      "2": 2, "two": 2, "second": 2, "to": 2, "too": 2,
                      "3": 3, "three": 3, "third": 3, "4": 4, "four": 4, "for": 4, "fourth": 4]
        let screens = ["display", "monitor", "screen", "displays"]
        return words.indices.compactMap { index -> Int? in
            guard screens.contains(words[index]) else { return nil }
            if index + 1 < words.count, let after = values[words[index + 1]],
               !(words[index + 1] == "to" && index + 2 < words.count && screens.contains(words[index + 2])) {
                return after
            }
            // „second monitor”, „main display”
            if index > 0, words[index - 1] != "to" { return values[words[index - 1]] }
            return nil
        }
    }

    // Aceeași poziție relativă pe monitorul de destinație; mărimea se păstrează dacă încape.
    static func destination(for rect: CGRect, on number: Int) -> CGRect? {
        let screens = ordered()
        guard screens.indices.contains(number - 1) else { return nil }
        let target = screens[number - 1].visibleFrame
        let source = self.number(of: rect).map { screens[$0 - 1].visibleFrame } ?? target
        let width = min(rect.width, target.width), height = min(rect.height, target.height)
        let relativeX = source.width > rect.width ? (rect.minX - source.minX) / (source.width - rect.width) : 0.5
        let relativeY = source.height > rect.height ? (rect.minY - source.minY) / (source.height - rect.height) : 0.5
        return CGRect(x: target.minX + (target.width - width) * min(max(relativeX, 0), 1),
                      y: target.minY + (target.height - height) * min(max(relativeY, 0), 1),
                      width: width, height: height)
    }
}
