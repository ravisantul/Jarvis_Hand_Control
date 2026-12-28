import Foundation
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Vision

struct GazeSample: Sendable {
    /// Imaginea normalizată a ambilor ochi plus poziția și orientarea capului.
    let features: [Double]
    let openness: Double
    /// Nasul, în pixeli raportați la o imagine lată de 1280.
    let nose: CGPoint
}

final class EyeCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    var onSample: (@Sendable (GazeSample) -> Void)?
    var onFace: (@Sendable (FaceInfo) -> Void)?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Jarvis.EyeQueue")
    private var isConfigured = false

    func start() {
        queue.async {
            if !self.isConfigured { self.configure() }
            if self.isConfigured, !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // Planul 0 este luminanța, pe care o citim direct pentru ochi.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                    kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: queue)

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(output) else { return }
        session.addInput(input)
        session.addOutput(output)
        isConfigured = true
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        let handler = VNImageRequestHandler(cvPixelBuffer: image, orientation: .up)

        let faces = VNDetectFaceRectanglesRequest()
        faces.revision = VNDetectFaceRectanglesRequestRevision3
        try? handler.perform([faces])
        let biggest = faces.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width })
        onFace?(FaceInfo(count: faces.results?.count ?? 0, yaw: biggest?.yaw?.doubleValue ?? 0,
                         width: Double(biggest?.boundingBox.width ?? 0)))
        guard let face = biggest else { return }

        let details = VNDetectFaceLandmarksRequest()
        details.inputFaceObservations = [face]
        try? handler.perform([details])
        guard let marks = details.results?.first?.landmarks,
              let leftEye = marks.leftEye, let rightEye = marks.rightEye,
              let leftPupil = marks.leftPupil, let rightPupil = marks.rightPupil else { return }

        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)

        // Luminanța într-un punct (coordonate Vision: y crește în sus).
        func value(_ x: Double, _ y: Double) -> Double {
            let px = min(max(x, 0), Double(width - 2))
            let py = min(max(Double(height - 1) - y, 0), Double(height - 2))
            let ix = Int(px), iy = Int(py)
            let fx = px - Double(ix), fy = py - Double(iy)
            let top = Double(luma[iy * stride + ix]) * (1 - fx) + Double(luma[iy * stride + ix + 1]) * fx
            let low = Double(luma[(iy + 1) * stride + ix]) * (1 - fx) + Double(luma[(iy + 1) * stride + ix + 1]) * fx
            return top * (1 - fy) + low * fy
        }

        let box = face.boundingBox
        func pixels(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (box.minX + point.x * box.width) * CGFloat(width),
                    y: (box.minY + point.y * box.height) * CGFloat(height))
        }

        func measure(_ eye: VNFaceLandmarkRegion2D, _ pupil: VNFaceLandmarkRegion2D)
            -> (patch: [Double], x: Double, y: Double, open: Double)? {
            let outline = eye.normalizedPoints.map(pixels)
            guard let center = pupil.normalizedPoints.first.map(pixels),
                  let a = outline.min(by: { $0.x < $1.x }),
                  let b = outline.max(by: { $0.x < $1.x }) else { return nil }
            let length = Double(hypot(b.x - a.x, b.y - a.y))
            guard length > 12 else { return nil }
            let ux = Double(b.x - a.x) / length, uy = Double(b.y - a.y) / length
            let midX = Double(a.x + b.x) / 2, midY = Double(a.y + b.y) / 2

            // Decupaj 12 x 8 aliniat cu ochiul; fiecare celulă este media a 9 puncte.
            var patch: [Double] = []
            for row in 0..<8 {
                for column in 0..<12 {
                    var sum = 0.0
                    for i in 0..<3 {
                        for j in 0..<3 {
                            let along = ((Double(column) + (Double(i) + 0.5) / 3) / 12 - 0.5) * length * 1.15
                            let across = ((Double(row) + (Double(j) + 0.5) / 3) / 8 - 0.5) * length * 0.7
                            sum += value(midX + along * ux - across * uy, midY + along * uy + across * ux)
                        }
                    }
                    patch.append(sum / 9)
                }
            }
            // Contrast normalizat, ca lumina să conteze mai puțin.
            let mean = patch.reduce(0, +) / Double(patch.count)
            let deviation = max(sqrt(patch.reduce(0) { $0 + pow($1 - mean, 2) } / Double(patch.count)), 1)

            func across(_ p: CGPoint) -> Double { (Double(p.y) - midY) * ux - (Double(p.x) - midX) * uy }
            let heights = outline.map(across)
            let along = (Double(center.x) - midX) * ux + (Double(center.y) - midY) * uy
            return (patch.map { ($0 - mean) / deviation }, along / length, across(center) / length,
                    ((heights.max() ?? 0) - (heights.min() ?? 0)) / length)
        }
        guard let left = measure(leftEye, leftPupil), let right = measure(rightEye, rightPupil) else { return }

        let yaw = face.yaw?.doubleValue ?? 0
        let pitch = face.pitch?.doubleValue ?? 0
        let head = [yaw, pitch, face.roll?.doubleValue ?? 0,
                    Double(box.midX), Double(box.midY), Double(box.width),
                    (left.x + right.x) / 2, (left.y + right.y) / 2,
                    (left.open + right.open) / 2, yaw * yaw, pitch * pitch]
        let nosePoints = ((marks.nose?.normalizedPoints ?? []) + (marks.noseCrest?.normalizedPoints ?? []))
            .map(pixels)
        guard !nosePoints.isEmpty else { return }
        let toCommon = 1280 / CGFloat(width)
        let nose = CGPoint(x: nosePoints.map(\.x).reduce(0, +) / CGFloat(nosePoints.count) * toCommon,
                           y: nosePoints.map(\.y).reduce(0, +) / CGFloat(nosePoints.count) * toCommon)
        onSample?(GazeSample(features: left.patch + right.patch + head,
                             openness: (left.open + right.open) / 2, nose: nose))
    }
}

// Regresie „ridge”: păstrăm doar sumele, deci un click nou se adaugă instant.
private struct GazeModel: Codable, Sendable {
    var mean: [Double]
    var scale: [Double]
    var xtx: [[Double]]
    var xtX: [Double]
    var xtY: [Double]
    var wx: [Double] = []
    var wy: [Double] = []
    var lambda = 30.0
    var openness = 0.3
    var error = 120.0
    var layout = ""
    var bias: [[Double]] = [] // corecții locale: x, y, dx, dy

    init(training: [(features: [Double], point: CGPoint)]) {
        let n = Double(training.count)
        let count = training[0].features.count
        var mean = [Double](repeating: 0, count: count)
        for item in training { for i in 0..<count { mean[i] += item.features[i] / n } }
        var scale = [Double](repeating: 0, count: count)
        for item in training { for i in 0..<count { scale[i] += pow(item.features[i] - mean[i], 2) / n } }
        self.mean = mean
        self.scale = scale.map { max(sqrt($0), 0.001) }
        xtx = [[Double]](repeating: [Double](repeating: 0, count: count + 1), count: count + 1)
        xtX = [Double](repeating: 0, count: count + 1)
        xtY = xtX
        for item in training { add(item.features, item.point) }
    }

    func row(_ features: [Double]) -> [Double] {
        var result = [1.0]
        for i in features.indices { result.append((features[i] - mean[i]) / scale[i]) }
        return result
    }

    mutating func add(_ features: [Double], _ point: CGPoint, weight: Double = 1) {
        let r = row(features)
        for i in r.indices {
            let value = r[i] * weight
            xtX[i] += value * Double(point.x)
            xtY[i] += value * Double(point.y)
            for j in i..<r.count { xtx[i][j] += value * r[j] }
        }
    }

    mutating func solve() {
        let n = xtX.count
        var a = xtx
        for i in 0..<n {
            for j in 0..<i { a[i][j] = a[j][i] }
        }
        for i in 0..<n {
            if i > 0 { a[i][i] += lambda }
            a[i].append(xtX[i])
            a[i].append(xtY[i])
        }
        // Matricea este pozitiv definită, deci nu e nevoie de pivotare.
        for column in 0..<n {
            let pivot = a[column]
            guard abs(pivot[column]) > 1e-9 else { continue }
            for row in (column + 1)..<max(column + 1, n) {
                let factor = a[row][column] / pivot[column]
                for k in column..<(n + 2) { a[row][k] -= factor * pivot[k] }
            }
        }
        wx = [Double](repeating: 0, count: n)
        wy = wx
        for i in (0..<n).reversed() {
            var x = a[i][n], y = a[i][n + 1]
            for k in (i + 1)..<max(i + 1, n) {
                x -= a[i][k] * wx[k]
                y -= a[i][k] * wy[k]
            }
            wx[i] = x / a[i][i]
            wy[i] = y / a[i][i]
        }
    }

    func raw(_ features: [Double]) -> CGPoint {
        let r = row(features)
        var x = 0.0, y = 0.0
        for i in r.indices {
            x += r[i] * wx[i]
            y += r[i] * wy[i]
        }
        return CGPoint(x: x, y: y)
    }

    // Predicția plus corecția învățată din clickurile din aceeași zonă.
    func predict(_ features: [Double]) -> CGPoint {
        let base = raw(features)
        var sum = 1.0, dx = 0.0, dy = 0.0
        for item in bias {
            let distance = hypot(Double(base.x) - item[0], Double(base.y) - item[1])
            let weight = exp(-pow(distance / 300, 2))
            sum += weight
            dx += weight * item[2]
            dy += weight * item[3]
        }
        return CGPoint(x: Double(base.x) + dx / sum, y: Double(base.y) + dy / sum)
    }

    static func url(_ name: String, layout: String) -> URL {
        // Un identificator stabil între porniri (hashValue se schimbă la fiecare rulare).
        let id = layout.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
        return folder.appendingPathComponent("\(name)-\(id).json")
    }

    static var folder: URL { VoiceCommand.fileURL.deletingLastPathComponent() }

    static func load(layout: String) -> GazeModel? {
        for file in [url("eye", layout: layout), folder.appendingPathComponent("eye2.json")] {
            if let data = try? Data(contentsOf: file),
               let model = try? JSONDecoder().decode(GazeModel.self, from: data),
               model.layout == layout {
                return model
            }
        }
        return nil
    }

    // Eroarea pe punctele de verificare de azi.
    func score(_ tests: [(features: [Double], point: CGPoint, id: Int)]) -> Double {
        let errors = Dictionary(grouping: tests, by: \.id).values.map { group -> Double in
            let guesses = group.map { predict($0.features) }
            let n = CGFloat(guesses.count)
            let x = guesses.map(\.x).reduce(0, +) / n
            let y = guesses.map(\.y).reduce(0, +) / n
            return Double(hypot(x - group[0].point.x, y - group[0].point.y))
        }.sorted()
        return errors.isEmpty ? .infinity : errors[errors.count / 2]
    }
}

// Toate exemplele din calibrările anterioare, păstrate pe disc.
private struct GazeExample: Codable, Sendable {
    var f: [Double]
    var x: Double
    var y: Double

    static func load(layout: String) -> [GazeExample] {
        guard let data = try? Data(contentsOf: GazeModel.url("eye-data", layout: layout)) else { return [] }
        return (try? JSONDecoder().decode([GazeExample].self, from: data)) ?? []
    }

    static func save(_ items: [GazeExample], layout: String) {
        // Păstrăm cele mai noi 4000, ca fișierul să nu crească la nesfârșit.
        try? JSONEncoder().encode(Array(items.suffix(4000)))
            .write(to: GazeModel.url("eye-data", layout: layout), options: .atomic)
    }
}

@MainActor
final class EyeController {
    var onStatus: ((String) -> Void)?
    var useLoupe = true

    private let system = SystemController()
    private let loupe = Loupe()
    private var loupeBusy = false
    private var model: GazeModel?
    private var monitor: Any?
    private var latest: (sample: GazeSample, date: Date)?

    private struct Segment {
        var screen: CGDirectDisplayID
        var from: CGPoint // 0...1 pe ecran
        var to: CGPoint
        var duration: Double
        var settle: Double
        var test: Int? // numărul punctului de verificare
    }
    private var segments: [Segment] = []
    private var segmentStart = Date()
    private var training: [(features: [Double], point: CGPoint)] = []
    private var tests: [(features: [Double], point: CGPoint, id: Int)] = []
    private var openness: [Double] = []
    private var dot: NSPanel?

    private var recent: [CGPoint] = []
    private var history: [[Double]] = []
    private var round = 0
    private var fixation: CGPoint?
    private var fixationCount = 0.0
    private var outside: [CGPoint] = []
    private var shown: CGPoint?
    private var baseline = 0.3
    private var closedSince: Date?
    private var settle = 0
    private var quick = false
    private var profileFrames = 0
    private var learning = false
    private var previous: GazeModel?
    private var clicks: [GazeExample] = []
    private var clicksLayout = ""

    func saveProfile() {
        guard let model, let data = try? JSONEncoder().encode(model) else {
            onStatus?("Calibrează întâi ochii")
            return
        }
        let folder = GazeModel.folder
        try? data.write(to: folder.appendingPathComponent("profile-\(Int(Date().timeIntervalSince1970)).json"))
        onStatus?("Profil salvat pentru poziția actuală")
    }

    // Alege modelul calibrat într-o poziție cât mai apropiată de cea de acum.
    private func chooseProfile(_ features: [Double]) {
        let folder = GazeModel.folder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let profiles = files.filter { $0.lastPathComponent.hasPrefix("profile-") }.compactMap {
            try? JSONDecoder().decode(GazeModel.self, from: Data(contentsOf: $0))
        }
        let n = features.count
        func distance(_ item: GazeModel) -> Double {
            (n - 8..<n - 5).reduce(0) { $0 + abs(item.mean[$1] - features[$1]) }
        }
        guard let current = model,
              let best = profiles.filter({ $0.layout == layout && $0.mean.count == n })
                .min(by: { distance($0) < distance($1) }),
              distance(best) < distance(current) * 0.7 else { return }
        model = best
        baseline = best.openness
        onStatus?("Am ales profilul potrivit poziției")
    }

    // 5 puncte pe ecranul principal, pentru corectarea decalajului.
    func quickCheck() {
        guard model != nil else { return }
        let points: [(CGFloat, CGFloat)] = [(0.5, 0.5), (0.1, 0.1), (0.9, 0.1), (0.9, 0.9), (0.1, 0.9)]
        segments = points.enumerated().map { index, p in
            let point = CGPoint(x: p.0, y: p.1)
            return Segment(screen: CGMainDisplayID(), from: point, to: point,
                           duration: 2.5, settle: 1, test: index)
        }
        quick = true
        tests = []
        loupe.hide()
        segmentStart = Date()
        onStatus?("Verificare rapidă: privește punctele")
        showDot(at: segments[0].from, on: segments[0].screen)
    }

    private func finishQuick() {
        dot?.orderOut(nil)
        quick = false
        guard var model else { return }
        model.bias = Dictionary(grouping: tests, by: \.id).values.map { group in
            let guesses = group.map { model.raw($0.features) }
            let n = CGFloat(guesses.count)
            let x = guesses.map(\.x).reduce(0, +) / n
            let y = guesses.map(\.y).reduce(0, +) / n
            return [Double(x), Double(y), Double(group[0].point.x - x), Double(group[0].point.y - y)]
        }
        self.model = model
        save()
        onStatus?("Decalaj corectat")
    }

    private var screens: [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    private var layout: String { screens.map { "\(CGDisplayBounds($0))" }.joined() }

    func start() {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.learn(from: event)
        }
        if let saved = GazeModel.load(layout: layout) {
            model = saved
            baseline = saved.openness
            onStatus?("Eye tracking activ")
        } else {
            calibrate()
        }
    }

    func calibrate() {
        previous = model ?? GazeModel.load(layout: layout)
        flushClicks()
        quick = false
        let grid: [CGFloat] = [0.05, 0.5, 0.95]
        let checks: [(CGFloat, CGFloat)] = [(0.5, 0.5), (0.25, 0.25), (0.75, 0.75), (0.75, 0.25), (0.25, 0.75)]
        segments = []
        for screen in screens {
            for v in grid {
                for u in grid {
                    let p = CGPoint(x: u, y: v)
                    segments.append(Segment(screen: screen, from: p, to: p, duration: 2.2, settle: 1))
                }
            }
            // Punct în mișcare: sute de exemple între punctele fixe.
            for (index, v) in [0.08, 0.36, 0.64, 0.92].enumerated() {
                let ends: [CGFloat] = index % 2 == 0 ? [0.04, 0.96] : [0.96, 0.04]
                segments.append(Segment(screen: screen, from: CGPoint(x: ends[0], y: v),
                                        to: CGPoint(x: ends[1], y: v), duration: 5.5, settle: 0.8))
            }
        }
        var id = 0
        for screen in screens {
            for (u, v) in checks {
                let p = CGPoint(x: u, y: v)
                segments.append(Segment(screen: screen, from: p, to: p, duration: 2.4, settle: 1, test: id))
                id += 1
            }
        }
        training = []
        tests = []
        openness = []
        model = nil
        loupe.hide()
        segmentStart = Date().addingTimeInterval(2)
        onStatus?("Calibrare: urmărește punctul roșu cu privirea, natural")
        showDot(at: segments[0].from, on: segments[0].screen)
    }

    func stop() {
        flushClicks()
        segments = []
        quick = false
        profileFrames = 0
        dot?.orderOut(nil)
        loupe.hide()
        recent = []
        history = []
        round += 1
        outside = []
        fixation = nil
        shown = nil
        closedSince = nil
        latest = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        system.stopPointer()
    }

    func handle(_ sample: GazeSample) {
        if !segments.isEmpty {
            collect(sample)
            return
        }
        profileFrames += 1
        if profileFrames == 20 { chooseProfile(sample.features) }
        guard let model else { return }
        let ratio = sample.openness / max(baseline, 0.01)
        if ratio < 0.6 {
            if closedSince == nil { closedSince = Date() }
            return
        }
        if let since = closedSince {
            closedSince = nil
            settle = 3
            if (0.3...1.2).contains(Date().timeIntervalSince(since)) { blinked() }
            return
        }
        guard ratio > 0.82 else { return }
        baseline += 0.02 * (sample.openness - baseline)
        if settle > 0 {
            settle -= 1
            return
        }
        latest = (sample, Date())

        // Media ultimelor 3 imagini reduce zgomotul înainte de predicție.
        history.append(sample.features)
        if history.count > 2 { history.removeFirst() }
        let averaged = sample.features.indices.map { i in
            history.reduce(0) { $0 + $1[i] } / Double(history.count)
        }
        recent.append(model.predict(averaged))
        if recent.count > 3 { recent.removeFirst() }
        guard recent.count == 3 else { return }
        let gaze = CGPoint(x: recent.map(\.x).sorted()[1], y: recent.map(\.y).sorted()[1])

        // Fixație: media privirii în același loc. O privire în altă parte, 3 cadre la rând, sare acolo.
        let radius = CGFloat(min(max(model.error * (loupe.isVisible ? 0.8 : 1.4), 80), 260))
        if let center = fixation, hypot(gaze.x - center.x, gaze.y - center.y) < radius {
            outside = []
            fixationCount = min(fixationCount + 1, 45)
            let weight = CGFloat(1 / fixationCount)
            fixation = CGPoint(x: center.x + (gaze.x - center.x) * weight,
                               y: center.y + (gaze.y - center.y) * weight)
        } else {
            outside.append(gaze)
            guard outside.count >= 2 || fixation == nil else { return }
            let n = CGFloat(outside.count)
            fixation = CGPoint(x: outside.map(\.x).reduce(0, +) / n, y: outside.map(\.y).reduce(0, +) / n)
            fixationCount = Double(outside.count)
            outside = []
            shown = nil
        }

        // Cursorul stă complet nemișcat cât fixația nu se deplasează clar.
        guard let fixation else { return }
        let target = onScreen(fixation)
        if let shown, hypot(target.x - shown.x, target.y - shown.y) < 22 { return }
        shown = target
        system.smoothing = 0.07
        system.magnetRadius = 75
        system.moveCursor(to: target)
    }

    private func blinked() {
        guard !loupeBusy else { return }
        let point = CGEvent(source: nil)?.location ?? .zero
        if loupe.isVisible {
            let real = loupe.realPoint(for: point)
            loupe.hide()
            if let real { system.click(at: Magnet.point(near: real)) }
        } else if useLoupe {
            loupeBusy = true
            Task {
                let visible = await loupe.show(at: point)
                loupeBusy = false
                if !visible { system.click(right: false) }
            }
        } else {
            system.click(right: false)
        }
    }

    // Fiecare click real cu mouse-ul corectează modelul.
    private func learn(from event: NSEvent) {
        guard segments.isEmpty, !learning, let model, let latest,
              Date().timeIntervalSince(latest.date) < 0.3,
              let cg = event.cgEvent,
              cg.getIntegerValueField(.eventSourceUserData) != 0x4A52 else { return }
        learning = true
        let features = latest.sample.features
        let location = cg.location
        clicks.append(GazeExample(f: features, x: Double(location.x), y: Double(location.y)))
        clicksLayout = layout
        let current = round
        Task {
            // Rezolvarea modelului nu mai întrerupe mișcarea cursorului.
            let updated = await Task.detached { Self.improve(model, features, location) }.value
            learning = false
            guard current == round else { return }
            self.model = updated
            save()
        }
    }

    nonisolated private static func improve(_ old: GazeModel, _ features: [Double],
                                            _ point: CGPoint) -> GazeModel {
        var model = old
        model.add(features, point, weight: 4)
        model.solve()
        let guess = model.raw(features)
        model.bias.append([Double(guess.x), Double(guess.y),
                           Double(point.x - guess.x), Double(point.y - guess.y)])
        if model.bias.count > 40 { model.bias.removeFirst() }
        return model
    }

    // Clickurile de azi intră și ele în istoricul de calibrare.
    private func flushClicks() {
        guard !clicks.isEmpty else { return }
        GazeExample.save(GazeExample.load(layout: clicksLayout) + clicks, layout: clicksLayout)
        clicks = []
    }

    private func save() {
        guard let model else { return }
        let url = GazeModel.url("eye", layout: model.layout)
        DispatchQueue.global(qos: .utility).async {
            try? JSONEncoder().encode(model).write(to: url)
        }
    }

    private func collect(_ sample: GazeSample) {
        let segment = segments[0]
        let elapsed = Date().timeIntervalSince(segmentStart)

        // Ochiul urmărește punctul cu o mică întârziere (0,1 s).
        func position(_ time: Double) -> CGPoint {
            let progress = CGFloat(min(max((time - segment.settle) / (segment.duration - segment.settle), 0), 1))
            return CGPoint(x: segment.from.x + (segment.to.x - segment.from.x) * progress,
                           y: segment.from.y + (segment.to.y - segment.from.y) * progress)
        }
        showDot(at: position(elapsed), on: segment.screen)

        let typical = openness.isEmpty ? 0 : openness.reduce(0, +) / Double(openness.count)
        if elapsed > segment.settle, sample.openness > typical * 0.7 {
            let relative = position(elapsed - 0.1)
            let area = CGDisplayBounds(segment.screen)
            let point = CGPoint(x: area.minX + relative.x * area.width, y: area.minY + relative.y * area.height)
            if let id = segment.test {
                tests.append((sample.features, point, id))
            } else {
                training.append((sample.features, point))
                openness.append(sample.openness)
            }
        }

        guard elapsed > segment.duration else { return }
        segments.removeFirst()
        segmentStart = Date()
        if segments.isEmpty {
            if quick { finishQuick() } else { finish() }
        }
    }

    private func finish() {
        dot?.orderOut(nil)
        guard training.count > 200, !tests.isEmpty else {
            onStatus?("Prea puține date. Verifică lumina și spune „Calibrate” din nou.")
            return
        }
        onStatus?("Calculez modelul…")
        // Calculul rulează în fundal, ca aplicația să nu se blocheze.
        let data = training, checks = tests
        let open = openness.reduce(0, +) / Double(openness.count)
        let screenLayout = layout
        let current = round
        let old = previous
        Task {
            let outcome = await Task.detached {
                Self.improveOnHistory(data, checks, old, screenLayout)
            }.value
            guard current == round else { return }
            var result = outcome.model
            result.openness = open
            result.layout = screenLayout
            model = result
            baseline = open
            save()
            let before = outcome.before.map { " (înainte: \(Int($0)))" } ?? ""
            onStatus?("Calibrare salvată. Eroare: \(Int(result.error)) puncte\(before)")
        }
    }

    // Comparăm trei variante pe punctele de azi și o păstrăm pe cea mai bună.
    nonisolated private static func improveOnHistory(
        _ today: [(features: [Double], point: CGPoint)],
        _ tests: [(features: [Double], point: CGPoint, id: Int)],
        _ old: GazeModel?,
        _ layout: String
    ) -> (model: GazeModel, before: Double?) {
        let count = today[0].features.count
        let history = GazeExample.load(layout: layout).filter { $0.f.count == count }
        var best = build(today, tests)
        if !history.isEmpty {
            // Datele de azi contează dublu.
            let past = history.map { (features: $0.f, point: CGPoint(x: $0.x, y: $0.y)) }
            let combined = build(past + today + today, tests)
            if combined.error < best.error { best = combined }
        }
        var before: Double?
        if var old, old.mean.count == count {
            let error = old.score(tests)
            before = error
            if error < best.error {
                old.error = error
                best = old
            }
        }
        let added = today.map { GazeExample(f: $0.features, x: Double($0.point.x), y: Double($0.point.y)) }
            + tests.map { GazeExample(f: $0.features, x: Double($0.point.x), y: Double($0.point.y)) }
        GazeExample.save(history + added, layout: layout)
        return (best, before)
    }

    nonisolated private static func build(
        _ training: [(features: [Double], point: CGPoint)],
        _ tests: [(features: [Double], point: CGPoint, id: Int)]
    ) -> GazeModel {
        var result = GazeModel(training: training)
        var best = (error: Double.infinity, lambda: 100.0)
        for lambda in [10.0, 30, 100, 300, 1000] {
            result.lambda = lambda
            result.solve()
            var errors: [Double] = []
            for group in Dictionary(grouping: tests, by: \.id).values {
                let guesses = group.map { result.raw($0.features) }
                let n = CGFloat(guesses.count)
                let x = guesses.map(\.x).reduce(0, +) / n
                let y = guesses.map(\.y).reduce(0, +) / n
                errors.append(Double(hypot(x - group[0].point.x, y - group[0].point.y)))
            }
            let median = errors.sorted()[errors.count / 2]
            if median < best.error { best = (median, lambda) }
        }
        for test in tests { result.add(test.features, test.point) }
        result.lambda = best.lambda
        result.solve()
        result.error = best.error
        return result
    }

    private func onScreen(_ point: CGPoint) -> CGPoint {
        screens.map { id in
            let area = CGDisplayBounds(id)
            return CGPoint(x: min(max(point.x, area.minX), area.maxX - 1),
                           y: min(max(point.y, area.minY), area.maxY - 1))
        }.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) } ?? point
    }

    private func showDot(at position: CGPoint, on screen: CGDirectDisplayID) {
        if dot == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            let view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.systemRed.cgColor
            view.layer?.cornerRadius = 12
            view.layer?.borderColor = NSColor.white.cgColor
            view.layer?.borderWidth = 8
            panel.contentView = view
            dot = panel
        }
        let area = CGDisplayBounds(screen)
        dot?.setFrame(appKitRect(CGRect(x: area.minX + position.x * area.width - 12,
                                        y: area.minY + position.y * area.height - 12,
                                        width: 24, height: 24)), display: true)
        dot?.orderFrontRegardless()
    }
}
