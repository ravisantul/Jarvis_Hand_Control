import Foundation
import AppKit
import CoreLocation

// Setările de calibrare vechi pot strica gesturile; le punem deoparte o singură dată.
enum CalibrationReset {
    static func runOnce() {
        guard UserDefaults.standard.integer(forKey: "calibrationVersion") < 14 else { return }
        run()
        UserDefaults.standard.set(14, forKey: "calibrationVersion")
    }

    static func run() {
        for key in ["gestureSamples", "pinchLimit", "curlLimit", "corners", "handArea"] {
            if let old = UserDefaults.standard.object(forKey: key) {
                UserDefaults.standard.set(old, forKey: "backup." + key)
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}

// Găsește și închide aplicații, chiar dacă numele e auzit puțin greșit.
enum AppFinder {
    private static let aliases = [
        "chrome": "googlechrome", "vscode": "visualstudiocode", "code": "visualstudiocode",
        "settings": "systemsettings", "preferences": "systemsettings", "word": "microsoftword",
        "excel": "microsoftexcel", "teams": "microsoftteams", "mail": "mail", "browser": "safari"
    ]

    static func key(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func all() -> [(name: String, url: URL)] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                       "/System/Applications/Utilities", "/System/Library/CoreServices",
                       "/System/Cryptexes/App/System/Applications", home + "/Applications"]
        // Unele programe stau într-un subfolder.
        let nested = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        folders += nested.filter { !$0.contains(".") }.map { "/Applications/" + $0 }

        return folders.flatMap { folder -> [(name: String, url: URL)] in
            let items = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            return items.filter { $0.hasSuffix(".app") }.map {
                (key(String($0.dropLast(4))), URL(fileURLWithPath: folder).appendingPathComponent($0))
            }
        }
    }

    static func find(_ spoken: String) -> URL? {
        var wanted = key(spoken)
        wanted = aliases[wanted] ?? wanted
        guard wanted.count > 1 else { return nil }
        let apps = all()
        if let exact = apps.first(where: { $0.name == wanted }) { return exact.url }
        if wanted.count > 3, let partial = apps.first(where: { $0.name.contains(wanted) }) { return partial.url }
        let closest = apps.map { (distance($0.name, wanted), $0.url) }.min { $0.0 < $1.0 }
        if let closest, wanted.count > 4, closest.0 <= 2 { return closest.1 }
        return nil
    }

    // Distanța Levenshtein: câte litere diferă.
    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }

    static func quit(_ spoken: String) -> String? {
        var wanted = key(spoken)
        wanted = aliases[wanted] ?? wanted
        guard wanted.count > 2 else { return nil }
        let app = NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && key($0.localizedName ?? "").contains(wanted)
        }
        guard let app, app.bundleIdentifier != "com.apple.finder" else { return nil }
        app.terminate()
        return app.localizedName
    }
}

// Poziția ta, pentru vreme.
@MainActor
final class LocationFinder: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocationCoordinate2D?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func current() async -> CLLocationCoordinate2D? {
        if let known = manager.location, abs(known.timestamp.timeIntervalSinceNow) < 3600 {
            return known.coordinate
        }
        finish(nil)
        return await withCheckedContinuation { continuation in
            waiting = continuation
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
            Task {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                finish(nil)
            }
        }
    }

    private func finish(_ coordinate: CLLocationCoordinate2D?) {
        waiting?.resume(returning: coordinate)
        waiting = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.waiting != nil else { return }
            if status == .denied || status == .restricted {
                self.finish(nil)
            } else if status != .notDetermined {
                self.manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let coordinate = locations.last?.coordinate
        Task { @MainActor in self.finish(coordinate) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("Locație: \(error.localizedDescription)")
        Task { @MainActor in self.finish(nil) }
    }
}
