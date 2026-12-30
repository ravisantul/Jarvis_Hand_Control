import Foundation
import SwiftUI
import AppKit
import ScreenCaptureKit
import ApplicationServices

// Conversie între coordonatele CoreGraphics (sus) și AppKit (jos).
@MainActor
func appKitRect(_ rect: CGRect) -> NSRect {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return NSRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
}

@MainActor
private func floatingPanel() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.level = .screenSaver
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    return panel
}

// Cursor magnetic: centrul celui mai apropiat buton, link etc.
enum Magnet {
    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXDockItem",
        "AXTextField", "AXComboBox", "AXSlider", "AXDisclosureTriangle", "AXIncrementor"
    ]

    static func point(near p: CGPoint, radius: CGFloat = 22) -> CGPoint {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.03)
        let half = radius / 2
        let offsets: [(CGFloat, CGFloat)] = [(0, 0), (half, 0), (-half, 0), (0, half), (0, -half),
                                             (radius, 0), (-radius, 0), (0, radius), (0, -radius)]
        var best = p
        var bestDistance = radius // distanța maximă până la marginea butonului
        for (dx, dy) in offsets {
            var element: AXUIElement?
            AXUIElementCopyElementAtPosition(system, Float(p.x + dx), Float(p.y + dy), &element)
            guard let element else { continue }
            var role: CFTypeRef?
            var position: CFTypeRef?
            var size: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            guard let name = role as? String, roles.contains(name) else { continue }
            AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position)
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size)
            guard let position, let size else { continue }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            guard extent.width < 320, extent.height < 100 else { continue }
            let center = CGPoint(x: origin.x + extent.width / 2, y: origin.y + extent.height / 2)
            let distance = hypot(max(origin.x - p.x, 0, p.x - origin.x - extent.width),
                                 max(origin.y - p.y, 0, p.y - origin.y - extent.height))
            if distance < bestDistance {
                best = center
                bestDistance = distance
            }
        }
        return best
    }
}

// Lupă: mărește zona din jurul privirii.
@MainActor
final class Loupe {
    private var panel: NSPanel?
    private var source = CGRect.zero
    private var target = CGRect.zero
    private(set) var isVisible = false
    private let zoom: CGFloat = 3

    func show(at point: CGPoint) async -> Bool {
        var id = CGMainDisplayID()
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(point, 1, &id, &count)
        let screen = CGDisplayBounds(id)
        func inside(_ size: CGSize) -> CGRect {
            CGRect(x: min(max(point.x - size.width / 2, screen.minX), screen.maxX - size.width),
                   y: min(max(point.y - size.height / 2, screen.minY), screen.maxY - size.height),
                   width: size.width, height: size.height)
        }
        source = inside(CGSize(width: 260, height: 180))
        target = inside(CGSize(width: 260 * zoom, height: 180 * zoom))
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == id }) else { return false }
            let config = SCStreamConfiguration()
            config.sourceRect = source.offsetBy(dx: -screen.minX, dy: -screen.minY)
            config.width = Int(target.width * 2)
            config.height = Int(target.height * 2)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: display, excludingWindows: []),
                configuration: config)
            if panel == nil { panel = floatingPanel() }
            panel?.level = .statusBar
            let view = NSImageView()
            view.image = NSImage(cgImage: image, size: target.size)
            view.imageScaling = .scaleAxesIndependently
            panel?.contentView = view
            panel?.setFrame(appKitRect(target), display: true)
            panel?.orderFrontRegardless()
            isVisible = true
            return true
        } catch {
            print("Lupa are nevoie de permisiunea Screen Recording: \(error)")
            return false
        }
    }

    // Punctul real corespunzător celui privit în lupă.
    func realPoint(for point: CGPoint) -> CGPoint? {
        guard target.contains(point) else { return nil }
        return CGPoint(x: source.minX + (point.x - target.minX) / zoom,
                       y: source.minY + (point.y - target.minY) / zoom)
    }

    func hide() {
        isVisible = false
        panel?.orderOut(nil)
    }
}

// Comenzi vocale proprii, citite din commands.json.
struct VoiceCommand: Codable {
    struct App: Codable {
        var name: String
        var screen: Int      // 1 = monitorul principal
        var position: String // left, right, full
    }
    var phrase: String
    var apps: [App]

    static var fileURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jarvis_Hand_Control", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("commands.json")
    }

    static func load() -> [VoiceCommand] {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            let example = [VoiceCommand(phrase: "work mode", apps: [
                App(name: "Safari", screen: 1, position: "left"),
                App(name: "Notes", screen: 1, position: "right")
            ])]
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            try? encoder.encode(example).write(to: fileURL)
        }
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([VoiceCommand].self, from: data)) ?? []
    }
}
