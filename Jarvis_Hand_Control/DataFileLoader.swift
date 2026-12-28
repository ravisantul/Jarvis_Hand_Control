import Foundation
import Combine

enum DataFileLoader {
    static func resolveURL(named name: String, ext: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: name, withExtension: ext) {
            return bundled
        }
        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let fallback = supportDir?
            .appendingPathComponent("Jarvis_Hand_Control", isDirectory: true)
            .appendingPathComponent("\(name).\(ext)")
        if let fallback, FileManager.default.fileExists(atPath: fallback.path) {
            return fallback
        }
        return nil
    }
}
