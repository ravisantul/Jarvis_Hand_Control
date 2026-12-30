import Foundation
import SwiftUI
import AppKit
import Combine
import FoundationModels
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

            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    draw(&context, size, at: timeline.date)
                }
            }
            .frame(width: 260, height: 220)
            .opacity(model.away ? 0 : 1)
            .animation(.easeInOut(duration: 0.2), value: model.away)
            .scaleEffect(hover ? 1.08 : 1)
            .animation(.spring(duration: 0.3), value: hover)
            .onHover { hover = $0 }
            .onTapGesture(perform: tapped)
        }
        .frame(width: 280)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, at date: Date) {
        let time = date.timeIntervalSinceReferenceDate
        let pulse = model.state == .speaking ? exp(-date.timeIntervalSince(model.lastWord) * 5) : 0
        let voice = model.state == .listening ? model.level : 0
        let energy = max(pulse, voice)
        let speed = model.state == .thinking ? 2.4 : (model.state == .speaking ? 1.3 : 0.6)
        let scale = size.width * 0.34 * CGFloat(1 + sin(time * 1.8) * 0.012 + energy * 0.07)
        let turn = sin(time * 0.6) * 0.45 // legănare ușoară, ca un obiect 3D

        let color: Color
        if model.failed {
            color = .red
        } else if model.state == .thinking {
            color = .purple
        } else if model.state == .speaking {
            color = .blue
        } else {
            color = .cyan
        }

        let points = BrainShape.nodes.map { node -> CGPoint in
            let x = node.x * cos(turn) + node.z * sin(turn)
            return CGPoint(x: size.width / 2 + CGFloat(x) * scale,
                           y: size.height / 2 + CGFloat(node.y) * scale)
        }

        context.blendMode = .plusLighter
        if let symbol = model.symbol {
            let angle = time * 1.4
            let spot = CGPoint(x: size.width / 2 + CGFloat(cos(angle)) * scale * 0.95,
                               y: size.height / 2 + CGFloat(sin(angle)) * scale * 0.7)
            var icon = context.resolve(Image(systemName: symbol))
            icon.shading = .color(.white)
            context.draw(icon, in: CGRect(x: spot.x - 15, y: spot.y - 15, width: 30, height: 30))
        }
        var glow = context
        glow.addFilter(.blur(radius: 26))
        glow.fill(Path(ellipseIn: CGRect(x: size.width / 2 - scale * 0.8, y: size.height / 2 - scale * 0.6,
                                         width: scale * 1.6, height: scale * 1.1)),
                  with: .color(color.opacity(0.22 + energy * 0.4)))

        // Brațe scurte care se unduiesc mereu în jurul creierului.
        for arm in 0..<8 {
            let base = Double(arm) / 8 * 2 * .pi + 0.3
            var previous = CGPoint(x: size.width / 2 + CGFloat(cos(base)) * scale * 0.7,
                                   y: size.height / 2 + CGFloat(sin(base)) * scale * 0.5)
            for step in 1...14 {
                let part = Double(step) / 14
                let angle = base + sin(time * 2 * speed + part * 4 + Double(arm)) * 0.35 * part
                let reach = Double(scale) * (0.75 + part * (0.55 + energy * 0.3))
                let next = CGPoint(x: size.width / 2 + CGFloat(cos(angle) * reach),
                                   y: size.height / 2 + CGFloat(sin(angle) * reach * 0.8))
                var piece = Path()
                piece.move(to: previous)
                piece.addLine(to: next)
                context.stroke(piece, with: .color(color.opacity(0.75 - part * 0.45)),
                               style: StrokeStyle(lineWidth: CGFloat(6 * (1 - part) + 1), lineCap: .round))
                previous = next
            }
        }

        var links = Path()
        for edge in BrainShape.edges {
            links.move(to: points[edge.0])
            links.addLine(to: points[edge.1])
        }
        context.stroke(links, with: .color(color.opacity(0.38 + energy * 0.35)), lineWidth: 0.8)

        // Impulsuri care circulă prin conexiuni; mai multe când vorbește.
        let active = model.state == .thinking ? 3 : (energy > 0.1 ? 2 : 6)
        for (index, edge) in BrainShape.edges.enumerated() where index % active == 0 {
            let progress = (time * speed + Double(index) * 0.137).truncatingRemainder(dividingBy: 1)
            let a = points[edge.0], b = points[edge.1]
            let p = CGPoint(x: a.x + (b.x - a.x) * CGFloat(progress), y: a.y + (b.y - a.y) * CGFloat(progress))
            context.fill(Path(ellipseIn: CGRect(x: p.x - 1.6, y: p.y - 1.6, width: 3.2, height: 3.2)),
                         with: .color(.white.opacity(0.9)))
        }

        for (index, p) in points.enumerated() {
            let flicker = 0.5 + 0.5 * sin(time * 3 * speed + Double(index))
            let radius = CGFloat(1.1 + flicker * 0.9 + energy * 2)
            context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius,
                                                width: radius * 2, height: radius * 2)),
                         with: .color(color.opacity(0.65 + flicker * 0.35)))
        }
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

    // Particulele aduc aplicația: îi apucă fereastra și o trag pe ecran.
    func bring(_ name: String) async {
        guard let found = await puller.prepare(name) else {
            travel(to: await AppLocator.point(for: name))
            return
        }
        hideTask?.cancel()
        if !isVisible { show(.thinking) }
        // Apucăm din partea de jos a ecranului pe care stă fereastra.
        let screen = NSScreen.screens.first { $0.frame.intersects(found.rect) }?.visibleFrame ?? found.rect
        let grab = CGPoint(x: screen.midX, y: screen.minY + min(220, screen.height * 0.25))
        let effect = Effect(kind: .travel, origin: center, target: grab, color: .cyan, window: found.rect)
        effects.play(effect)
        puller.pull(found.window, rect: found.rect, from: grab, start: effect.start)
    }

    var isVisible: Bool { panel?.isVisible == true }

    // Centrul creierului pe ecran.
    private var center: CGPoint {
        guard let frame = panel?.frame else { return .zero }
        return CGPoint(x: frame.midX, y: frame.minY + 110)
    }

    // Creierul se desface, zboară la punct și se întoarce.
    func travel(to point: CGPoint, color: Color = .cyan) {
        hideTask?.cancel()
        if !isVisible { show(.thinking) } // altfel păstrăm starea curentă
        effects.play(Effect(kind: .travel, origin: center, target: point, color: color))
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
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 380),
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
