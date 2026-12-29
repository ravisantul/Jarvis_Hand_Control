import Foundation
import SwiftUI
import AppKit
import Combine
import FoundationModels

// MARK: - Corpul asistentului (design propriu: o picătură fluidă)

@MainActor
final class OrbModel: ObservableObject {
    enum State { case listening, thinking, speaking }
    @Published var state = State.listening
    @Published var caption = ""
    @Published var lastWord = Date.distantPast
}

struct OrbView: View {
    @ObservedObject var model: OrbModel
    let tapped: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(spacing: 8) {
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    draw(&context, size, at: timeline.date)
                }
            }
            .frame(width: 180, height: 180)
            .scaleEffect(hover ? 1.08 : 1)
            .animation(.spring(duration: 0.3), value: hover)
            .onHover { hover = $0 }
            .onTapGesture(perform: tapped)

            if !model.caption.isEmpty {
                Text(model.caption)
                    .font(.callout)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(8)
                    .padding(10)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .frame(width: 280)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, at date: Date) {
        let time = date.timeIntervalSinceReferenceDate
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        // Un impuls la fiecare cuvânt rostit, care se stinge lin.
        let pulse = model.state == .speaking ? exp(-date.timeIntervalSince(model.lastWord) * 6) : 0
        let breathe = sin(time * (model.state == .thinking ? 6 : 2)) * 0.03
        let radius = size.width * 0.3 * (1 + breathe + pulse * 0.22)

        for layer in 0..<3 {
            var path = Path()
            let phase = time * (1.1 + Double(layer) * 0.5) + Double(layer) * 2.1
            let wobble = 0.05 + pulse * 0.12 + (model.state == .thinking ? 0.05 : 0)
            for step in 0...90 {
                let angle = Double(step) / 90 * 2 * .pi
                let r = radius * (1 + wobble * sin(3 * angle + phase) + wobble * 0.6 * sin(5 * angle - phase))
                let point = CGPoint(x: center.x + CGFloat(cos(angle) * r), y: center.y + CGFloat(sin(angle) * r))
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            let colors: [Color] = [.teal, .purple, .cyan]
            context.fill(path, with: .radialGradient(
                Gradient(colors: [.white.opacity(0.7), colors[layer].opacity(0.55), colors[layer].opacity(0.15)]),
                center: center, startRadius: 2, endRadius: radius * 1.2))
        }
    }
}

@MainActor
final class Orb {
    let model = OrbModel()
    var onTap: (() -> Void)?
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(_ state: OrbModel.State, caption: String = "") {
        hideTask?.cancel()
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
    private let claude = ClaudeClient()
    private lazy var session = LanguageModelSession(
        instructions: "You are Jarvis, a concise voice assistant on a Mac. Answer in at most two short sentences. Say when you do not know.")

    func answer(_ question: String) async -> String {
        let q = question.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
        if needsCity {
            needsCity = false
            return await weather(in: q)
        }
        if q.contains("weather") {
            if let range = q.range(of: " in ", options: .backwards) {
                return await weather(in: String(q[range.upperBound...]))
            }
            if let city = UserDefaults.standard.string(forKey: "city") {
                return await weather(in: city)
            }
            needsCity = true
            return "Which city?"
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
        let city = name.replacingOccurrences(of: "today", with: "").trimmingCharacters(in: .whitespaces)
        var search = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        search.queryItems = [URLQueryItem(name: "name", value: city), URLQueryItem(name: "count", value: "1")]
        do {
            let places = try JSONDecoder().decode(Places.self, from: await URLSession.shared.data(from: search.url!).0)
            guard let place = places.results?.first else { return "I couldn't find that city." }
            let address = "https://api.open-meteo.com/v1/forecast?latitude=\(place.latitude)&longitude=\(place.longitude)&current=temperature_2m,weather_code"
            let forecast = try JSONDecoder().decode(Forecast.self,
                                                    from: await URLSession.shared.data(from: URL(string: address)!).0)
            UserDefaults.standard.set(city, forKey: "city")
            let sky: String
            switch forecast.current.weather_code {
            case 0: sky = "clear"
            case 1...3: sky = "partly cloudy"
            case 45, 48: sky = "foggy"
            case 51...67, 80...82: sky = "rainy"
            case 71...77, 85, 86: sky = "snowy"
            default: sky = "stormy"
            }
            return "In \(place.name) it is \(Int(forecast.current.temperature_2m.rounded())) degrees and \(sky)."
        } catch {
            return "I couldn't reach the weather service."
        }
    }
}
