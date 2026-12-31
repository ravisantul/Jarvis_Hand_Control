import Foundation
import SwiftUI
import AppKit
import Combine
import FoundationModels
import ApplicationServices
import CoreLocation

// MARK: - Corpul asistentului (design propriu: creier digital)

@MainActor
final class OrbModel: ObservableObject {
    enum State { case listening, thinking, speaking }
    @Published var state = State.listening
    @Published var caption = ""
    @Published var lastWord = Date.distantPast
    @Published var level = 0.0 // vocea ta
    @Published var failed = false
    @Published var symbol: String? // iconița care orbitează creierul (vreme, sunet etc.)
    @Published var away = false    // particulele sunt plecate
}

struct OrbView: View {
    @ObservedObject var model: OrbModel
    let tapped: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(spacing: 8) {
            if !model.caption.isEmpty {
                Text(model.caption)
                    .font(.callout)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(8)
                    .padding(10)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
            }

            ZStack {
                // Fundal întunecat moale, ca particulele să se vadă și pe ecrane deschise.
                RadialGradient(colors: [Color.black.opacity(0.82), Color.black.opacity(0.55), .clear],
                               center: .center, startRadius: 20, endRadius: 135)
                ParticleBrainView(model: model)
                if let symbol = model.symbol {
                    TimelineView(.animation) { timeline in
                        let angle = timeline.date.timeIntervalSinceReferenceDate * 1.4
                        Image(systemName: symbol)
                            .font(.system(size: 28))
                            .foregroundStyle(.white)
                            .shadow(color: .blue, radius: 8)
                            .offset(x: cos(angle) * 110, y: sin(angle) * 85)
                    }
                }
            }
            .frame(width: 280, height: 260)
            .contentShape(Circle())
            .scaleEffect(hover ? 1.08 : 1)
            .animation(.spring(duration: 0.3), value: hover)
            .onHover { hover = $0 }
            .onTapGesture(perform: tapped)
        }
        .frame(width: 280)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

}

// Forma creierului (vedere din lateral): puncte fixe, calculate o singură dată.
enum BrainShape {
    static let nodes: [(x: Double, y: Double, z: Double)] = {
        var seed: UInt64 = 7
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(UInt64(1) << 53)
        }
        func inside(_ x: Double, _ y: Double) -> Bool {
            func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Bool {
                pow((x - cx) / rx, 2) + pow((y - cy) / ry, 2) <= 1
            }
            return ellipse(-0.05, -0.12, 0.92, 0.62)   // emisfera
                || ellipse(-0.48, 0.18, 0.45, 0.33)    // lobul temporal
                || ellipse(0.52, 0.42, 0.34, 0.22)     // cerebelul
                || ellipse(0.2, 0.62, 0.1, 0.24)       // trunchiul
        }
        var result: [(x: Double, y: Double, z: Double)] = []
        var attempts = 0
        while result.count < 230, attempts < 20000 {
            attempts += 1
            let x = random() * 2 - 1, y = random() * 1.7 - 0.8
            guard inside(x, y), !result.contains(where: { hypot($0.x - x, $0.y - y) < 0.082 }) else { continue }
            let depth = 0.45 * sqrt(max(0, 1 - x * x * 0.8 - y * y))
            result.append((x, y, (random() * 2 - 1) * depth))
        }
        return result
    }()

    static let edges: [(Int, Int)] = {
        var result: [(Int, Int)] = []
        for i in nodes.indices {
            let near = nodes.indices.filter { $0 > i }
                .map { (index: $0, distance: hypot(nodes[$0].x - nodes[i].x, nodes[$0].y - nodes[i].y)) }
                .filter { $0.distance < 0.2 }
                .sorted { $0.distance < $1.distance }
            result += near.prefix(3).map { (i, $0.index) }
        }
        return result
    }()
}

@MainActor
final class Orb {
    let model = OrbModel()
    var onTap: (() -> Void)?
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private let effects = EffectPlayer()
    private let puller = WindowPuller()

    var isVisible: Bool { panel?.isVisible == true }

    // Centrul creierului pe ecran.
    private var center: CGPoint {
        guard let frame = panel?.frame else { return .zero }
        return CGPoint(x: frame.midX, y: frame.minY + 130)
    }

    // Particulele aduc aplicația: îi apucă fereastra și o trag pe ecran.
    func bring(_ name: String) async {
        guard let found = await puller.prepare(name) else {
            travel(to: await AppLocator.point(for: name))
            return
        }
        // Pornim din partea de jos a monitorului pe care stă fereastra.
        let screen = NSScreen.screens.first { $0.frame.intersects(found.rect) }?.visibleFrame ?? found.rect
        let source = CGRect(x: screen.midX - found.rect.width / 2,
                            y: screen.minY - found.rect.height * 0.6,
                            width: found.rect.width, height: found.rect.height)
        carry(found.window, from: source, to: found.rect)
    }

    // Aceeași animație pentru deschidere și pentru mutarea între monitoare.
    func carry(_ window: AXUIElement, from source: CGRect, to destination: CGRect) {
        hideTask?.cancel()
        if !isVisible { show(.thinking) }
        let effect = Effect(kind: .travel, origin: center, target: CGPoint(x: source.midX, y: source.midY),
                            color: Color(red: 0.35, green: 0.65, blue: 1), window: destination, source: source)
        effects.play(effect)
        scatter()
        puller.move(window, from: source, to: destination, start: effect.start)
    }

    // Creierul se desface, zboară la punct și se întoarce.
    func travel(to point: CGPoint, color: Color = Color(red: 0.35, green: 0.65, blue: 1)) {
        hideTask?.cancel()
        if !isVisible { show(.thinking) } // altfel păstrăm starea curentă
        effects.play(Effect(kind: .travel, origin: center, target: point, color: color))
        scatter()
    }

    private func scatter() {
        model.away = true
        Task {
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            model.away = false
        }
    }

    func ripple(_ color: Color = .cyan) {
        effects.play(Effect(kind: .ripple, origin: center, target: center, color: color))
    }

    func flash() {
        effects.play(Effect(kind: .flash, origin: center, target: center, color: .white))
    }

    func setLevel(_ value: Float) {
        guard panel?.isVisible == true else { return }
        model.level = model.level * 0.6 + Double(value) * 0.4
    }

    func show(_ state: OrbModel.State, caption: String = "") {
        hideTask?.cancel()
        model.failed = false
        model.symbol = nil
        model.state = state
        model.caption = caption
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 430),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true // îl poți muta cu mouse-ul
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: OrbView(model: model) { [weak self] in
                self?.onTap?()
            })
            if let frame = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: frame.maxX - 300, y: frame.minY + 20))
            }
            self.panel = panel
        }
        panel?.orderFrontRegardless()
    }

    func hide(after seconds: Double = 0) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.panel?.orderOut(nil)
        }
    }
}

// MARK: - Răspunsuri

private struct Places: Decodable {
    struct Place: Decodable { let name: String; let latitude: Double; let longitude: Double }
    let results: [Place]?
}

private struct Forecast: Decodable {
    struct Current: Decodable { let temperature_2m: Double; let weather_code: Int }
    let current: Current
}

@MainActor
final class Brain {
    private(set) var needsCity = false
    private let location = LocationFinder()
    private let claude = ClaudeClient()
    private lazy var session = LanguageModelSession(
        instructions: "You are Jarvis, a concise voice assistant on a Mac. Answer in at most two short sentences. Say when you do not know.")

    func answer(_ question: String) async -> String {
        let q = question.lowercased()
            .filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
        if needsCity {
            needsCity = false
            return await weather(in: q)
        }
        if q.contains("weather") || q.contains("temperature") {
            var city = ""
            if let range = q.range(of: " in ", options: .backwards) {
                city = String(q[range.upperBound...])
            }
            for word in ["right now", "today", "tonight", "please", "the moment"] {
                city = city.replacingOccurrences(of: word, with: "")
            }
            city = city.trimmingCharacters(in: .whitespaces)
            if !city.isEmpty { return await weather(in: city) }
            if let here = await location.current() {
                return await forecast(here.latitude, here.longitude, place: "your area")
            }
            if let saved = UserDefaults.standard.string(forKey: "city") { return await weather(in: saved) }
            needsCity = true
            return "I can't get your location. Which city?"
        }
        if q.contains("what time") {
            return "It is \(Date().formatted(date: .omitted, time: .shortened))."
        }
        if q.contains("what day") || q.contains("date today") || q.contains("todays date") {
            return "Today is \(Date().formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "en_GB"))))."
        }
        if q.contains("timer"), let minutes = q.split(separator: " ").compactMap({ Int($0) }).first,
           (1...600).contains(minutes) {
            Task {
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
                NSSound(named: "Glass")?.play()
            }
            return "Timer set for \(minutes) minutes."
        }
        // Cu o cheie salvată întrebăm Claude; altfel, sau dacă eșuează, modelul de pe Mac.
        var problem = ""
        if let key = APIKey.value {
            do {
                return try await claude.ask(question, key: key)
            } catch let error as ClaudeError {
                problem = error.spoken + " "
            } catch {
                problem = "I couldn't get online. "
            }
        }
        guard SystemLanguageModel.default.isAvailable else {
            return problem + "I can't answer that here. Add an API key or turn on Apple Intelligence."
        }
        do {
            let local = try await session.respond(to: question).content
            return problem + local
        } catch {
            return problem + "Sorry, I couldn't answer that."
        }
    }

    private func weather(in name: String) async -> String {
        let city = name.trimmingCharacters(in: .whitespaces)
        // „Cluj Napoca” se caută și ca „Cluj-Napoca” sau doar „Cluj”.
        let variants = [city, city.replacingOccurrences(of: " ", with: "-"),
                        String(city.split(separator: " ").first ?? "")]
        do {
            for variant in variants where variant.count > 1 {
                var search = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
                search.queryItems = [URLQueryItem(name: "name", value: variant),
                                     URLQueryItem(name: "count", value: "1")]
                let places = try JSONDecoder().decode(Places.self,
                                                      from: await URLSession.shared.data(from: search.url!).0)
                if let place = places.results?.first {
                    UserDefaults.standard.set(place.name, forKey: "city")
                    return await forecast(place.latitude, place.longitude, place: place.name)
                }
            }
            return "I couldn't find that city."
        } catch {
            return "I couldn't reach the weather service."
        }
    }

    private func forecast(_ latitude: Double, _ longitude: Double, place: String) async -> String {
        do {
            let address = "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(longitude)&current=temperature_2m,weather_code"
            let forecast = try JSONDecoder().decode(Forecast.self,
                                                    from: await URLSession.shared.data(from: URL(string: address)!).0)
            let sky: String
            switch forecast.current.weather_code {
            case 0: sky = "clear"
            case 1...3: sky = "partly cloudy"
            case 45, 48: sky = "foggy"
            case 51...67, 80...82: sky = "rainy"
            case 71...77, 85, 86: sky = "snowy"
            default: sky = "stormy"
            }
            return "In \(place) it is \(Int(forecast.current.temperature_2m.rounded())) degrees and \(sky)."
        } catch {
            return "I couldn't reach the weather service."
        }
    }
}
