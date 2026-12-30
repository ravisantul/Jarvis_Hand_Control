import Foundation
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Vision
import Accelerate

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
            -> (patch: [Double], x: Double, y: Double, open: Double, irisX: Double, irisY: Double)? {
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

            // Irisul: centrul de greutate al pixelilor întunecați din interiorul ochiului.
            let polygon = outline.map { p -> (x: Double, y: Double) in
                ((Double(p.x) - midX) * ux + (Double(p.y) - midY) * uy, across(p))
            }
            func isInside(_ x: Double, _ y: Double) -> Bool {
                var result = false
                var j = polygon.count - 1
                for i in polygon.indices {
                    let a = polygon[i], b = polygon[j]
                    if (a.y > y) != (b.y > y), x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x {
                        result.toggle()
                    }
                    j = i
                }
                return result
            }
            var pixelsInside: [(x: Double, y: Double, v: Double)] = []
            for row in 0..<28 {
                for column in 0..<48 {
                    let x = (Double(column) / 47 - 0.5) * length
                    let y = (Double(row) / 27 - 0.5) * length * 0.55
                    if isInside(x, y) {
                        pixelsInside.append((x, y, value(midX + x * ux - y * uy, midY + x * uy + y * ux)))
                    }
                }
            }
            var irisX = along, irisY = across(center)
            if pixelsInside.count > 40 {
                let threshold = pixelsInside.map(\.v).sorted()[pixelsInside.count * 3 / 10]
                var sum = 0.0, sx = 0.0, sy = 0.0
                for pixel in pixelsInside where pixel.v < threshold {
                    let weight = (threshold - pixel.v) * (threshold - pixel.v)
                    sum += weight
                    sx += weight * pixel.x
                    sy += weight * pixel.y
                }
                if sum > 0 {
                    irisX = sx / sum
                    irisY = sy / sum
                }
            }
            return (patch.map { ($0 - mean) / deviation }, along / length, across(center) / length,
                    ((heights.max() ?? 0) - (heights.min() ?? 0)) / length,
                    irisX / length, irisY / length)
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
        onSample?(GazeSample(features: left.patch + right.patch + head + [left.irisX, left.irisY, right.irisX, right.irisY],
                             openness: (left.open + right.open) / 2, nose: nose))
    }
}

// Regresie „ridge”: păstrăm doar sumele, deci un click nou se adaugă instant.
private struct LinearModel: Codable, Sendable {
    var mean: [Double]
    var scale: [Double]
    var xtx: [[Double]]
    var xtX: [Double]
    var xtY: [Double]
    var wx: [Double] = []
    var wy: [Double] = []
    var lambda = 30.0

    init(inputs: [[Double]], points: [CGPoint]) {
        let n = inputs.count
        let count = inputs[0].count
        let m = count + 1
        var mean = [Double](repeating: 0, count: count)
        for row in inputs { for i in 0..<count { mean[i] += row[i] / Double(n) } }
        var scale = [Double](repeating: 0, count: count)
        for row in inputs { for i in 0..<count { scale[i] += (row[i] - mean[i]) * (row[i] - mean[i]) / Double(n) } }
        scale = scale.map { max(sqrt($0), 0.001) }
        self.mean = mean
        self.scale = scale

        // Matricele se înmulțesc cu Accelerate: de zeci de ori mai rapid decât în bucle.
        var x = [Double](repeating: 1, count: n * m)
        var y = [Double](repeating: 0, count: n * 2)
        for (r, row) in inputs.enumerated() {
            for i in 0..<count { x[r * m + i + 1] = (row[i] - mean[i]) / scale[i] }
            y[r * 2] = Double(points[r].x)
            y[r * 2 + 1] = Double(points[r].y)
        }
        var transposed = [Double](repeating: 0, count: n * m)
        vDSP_mtransD(x, 1, &transposed, 1, vDSP_Length(m), vDSP_Length(n))
        var product = [Double](repeating: 0, count: m * m)
        vDSP_mmulD(transposed, 1, x, 1, &product, 1, vDSP_Length(m), vDSP_Length(m), vDSP_Length(n))
        var targets = [Double](repeating: 0, count: m * 2)
        vDSP_mmulD(transposed, 1, y, 1, &targets, 1, vDSP_Length(m), 2, vDSP_Length(n))
        xtx = (0..<m).map { i in Array(product[(i * m)..<((i + 1) * m)]) }
        xtX = (0..<m).map { targets[$0 * 2] }
        xtY = (0..<m).map { targets[$0 * 2 + 1] }
    }

    private func row(_ input: [Double]) -> [Double] {
        var result = [1.0]
        for i in input.indices { result.append((input[i] - mean[i]) / scale[i]) }
        return result
    }

    mutating func add(_ input: [Double], _ point: CGPoint, weight: Double) {
        let r = row(input)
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

    func predict(_ input: [Double]) -> CGPoint {
        let r = row(input)
        var x = 0.0, y = 0.0
        for i in r.indices {
            x += r[i] * wx[i]
            y += r[i] * wy[i]
        }
        return CGPoint(x: x, y: y)
    }
}

// Două modele combinate: unul pe imaginea ochilor, unul pe iris și poziția capului.
private struct GazeModel: Codable, Sendable {
    static let imageCount = 203 // primele valori: imaginea ochilor și capul
    static let fullCount = 207  // plus poziția irisului

    var image: LinearModel
    var geometry: LinearModel?
    var blend = 0.0 // cât contează modelul geometric
    var count: Int
    var openness = 0.3
    var error = 120.0
    var layout = ""
    var bias: [[Double]] = [] // corecții locale: x, y, dx, dy

    static func imageInput(_ f: [Double]) -> [Double] { Array(f.prefix(imageCount)) }

    // Iris, orientarea și poziția capului, plus câteva produse între ele.
    static func geometryInput(_ f: [Double]) -> [Double] {
        let iris = Array(f[imageCount..<fullCount])
        let head = Array(f[192..<200])
        let x = (iris[0] + iris[2]) / 2, y = (iris[1] + iris[3]) / 2
        let yaw = head[0], pitch = head[1]
        return iris + head + [f[200], x * x, y * y, x * y, x * yaw, y * pitch, yaw * yaw, pitch * pitch]
    }

    init(training: [(features: [Double], point: CGPoint)]) {
        image = LinearModel(inputs: training.map { Self.imageInput($0.features) },
                            points: training.map(\.point))
        // Exemplele vechi nu au irisul, deci al doilea model le folosește doar pe cele noi.
        let detailed = training.filter { $0.features.count == Self.fullCount }
        if detailed.count > 60 {
            var model = LinearModel(inputs: detailed.map { Self.geometryInput($0.features) },
                                    points: detailed.map(\.point))
            model.lambda = 3
            geometry = model
        }
        count = training.last?.features.count ?? Self.fullCount
    }

    mutating func add(_ features: [Double], _ point: CGPoint, weight: Double = 1) {
        image.add(Self.imageInput(features), point, weight: weight)
        if features.count == Self.fullCount {
            geometry?.add(Self.geometryInput(features), point, weight: weight)
        }
    }

    mutating func solve() {
        image.solve()
        geometry?.solve()
    }

    func raw(_ features: [Double]) -> CGPoint {
        let a = image.predict(Self.imageInput(features))
        guard blend > 0, let geometry, features.count == Self.fullCount else { return a }
        let b = geometry.predict(Self.geometryInput(features))
        let w = CGFloat(blend)
        return CGPoint(x: a.x + (b.x - a.x) * w, y: a.y + (b.y - a.y) * w)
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
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        func read(_ file: URL) -> GazeModel? {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? decoder.decode(GazeModel.self, from: data)
        }
        if let exact = read(url("eye-v2", layout: layout)) { return exact }
        // Alt aranjament raportat de sistem: folosim cea mai nouă calibrare existentă.
        return files("eye-v2-").lazy.compactMap(read).first
    }

    // Fișierele cu un anumit prefix, cele mai noi primele.
    static func files(_ prefix: String) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return all.filter { $0.lastPathComponent.hasPrefix(prefix) }.sorted { date($0) > date($1) }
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
        try? JSONEncoder().encode(Array(items.suffix(6000)))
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
        var note: String? = nil // instrucțiune afișată la început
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
            (195..<198).reduce(0) { $0 + abs(item.image.mean[$1] - features[$1]) }
        }
        guard let current = model,
              let best = profiles.filter({ $0.layout == layout && $0.count == n })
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
        if let saved = GazeModel.load(layout: layout) ?? rebuild() {
            model = saved
            baseline = saved.openness
            onStatus?("Calibrare salvată încărcată")
        } else {
            calibrate()
        }
    }

    // Dacă modelul lipsește, îl refacem din exemplele păstrate pe disc.
    private func rebuild() -> GazeModel? {
        for file in GazeModel.files("eye-data-") {
            guard let data = try? Data(contentsOf: file),
                  let items = try? JSONDecoder().decode([GazeExample].self, from: data) else { continue }
            let usable = items.filter { $0.f.count >= GazeModel.imageCount }
            guard usable.count > 200 else { continue }
            var result = GazeModel(training: usable.map { (features: $0.f, point: CGPoint(x: $0.x, y: $0.y)) })
            result.image.lambda = 100
            result.solve()
            result.layout = layout
            return result
        }
        return nil
    }

    func calibrate() {
        previous = model ?? GazeModel.load(layout: layout)
        flushClicks()
        quick = false
        segments = []
        for screen in screens {
            func point(_ u: CGFloat, _ v: CGFloat) -> Segment {
                let p = CGPoint(x: u, y: v)
                return Segment(screen: screen, from: p, to: p, duration: 1.5, settle: 0.7)
            }
            func sweep(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) -> Segment {
                Segment(screen: screen, from: CGPoint(x: a.0, y: a.1), to: CGPoint(x: b.0, y: b.1),
                        duration: 3.6, settle: 0.4)
            }
            // 13 puncte în ordine aleatorie, apoi un traseu continuu în toate direcțiile.
            let edge: [CGFloat] = [0.05, 0.5, 0.95]
            var points = edge.flatMap { v in edge.map { u in point(u, v) } }
            points += [point(0.27, 0.27), point(0.73, 0.27), point(0.27, 0.73), point(0.73, 0.73)]
            points.shuffle()
            points[0].note = "Privește punctul roșu"
            points[0].duration += 1.5
            points[0].settle += 1.5
            segments += points
            segments += [sweep((0.04, 0.04), (0.96, 0.27)), sweep((0.96, 0.27), (0.04, 0.73)),
                         sweep((0.04, 0.73), (0.96, 0.96)), sweep((0.96, 0.96), (0.73, 0.04)),
                         sweep((0.73, 0.04), (0.27, 0.96)), sweep((0.27, 0.96), (0.04, 0.04))]
        }

        // Verificare: centru și cele patru colțuri.
        let checks: [(CGFloat, CGFloat)] = [(0.5, 0.5), (0.15, 0.15), (0.85, 0.15), (0.85, 0.85), (0.15, 0.85)]
        var id = 0
        for screen in screens {
            for (u, v) in checks {
                let p = CGPoint(x: u, y: v)
                segments.append(Segment(screen: screen, from: p, to: p, duration: 1.5, settle: 0.7, test: id))
                id += 1
            }
        }
        training = []
        tests = []
        openness = []
        model = nil
        loupe.hide()
        segmentStart = Date().addingTimeInterval(1)
        onStatus?("Calibrare: urmărește punctul, mișcând natural și capul")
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
        system.magnetRadius = 45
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
        if clicks.count >= 5 { flushClicks() }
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
        do {
            let encoder = JSONEncoder()
            encoder.nonConformingFloatEncodingStrategy = .convertToString(
                positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
            // Scriere imediată: rămâne salvat chiar dacă oprești aplicația din Xcode.
            try encoder.encode(model).write(to: GazeModel.url("eye-v2", layout: model.layout), options: .atomic)
        } catch {
            print("Calibrare nesalvată: \(error)")
            onStatus?("Nu am putut salva calibrarea: \(error.localizedDescription)")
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
        if let note = segment.note {
            onStatus?(note)
            segments[0].note = nil
        }
        // Punctele fixe se micșorează, ca privirea să rămână pe centru.
        var size: CGFloat = 24
        if segment.from == segment.to {
            let progress = max(0, min(1, (elapsed - segment.settle + 1) / (segment.duration - segment.settle + 1)))
            size = 44 - 32 * CGFloat(progress)
        }
        showDot(at: position(elapsed), on: segment.screen, size: size)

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
        guard training.count > 120, !tests.isEmpty else {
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
            let edges = outcome.edges.isFinite ? ", margini: \(Int(outcome.edges))" : ""
            onStatus?("Calibrare salvată. Eroare: \(Int(result.error))\(edges)\(before)")
        }
    }

    // Punctele de verificare aflate departe de centrul întregului set de pe monitorul lor.
    nonisolated private static func outerTests(
        _ tests: [(features: [Double], point: CGPoint, id: Int)]
    ) -> [(features: [Double], point: CGPoint, id: Int)] {
        // Fiecare monitor are 5 puncte, cu id-uri consecutive.
        let screens = Dictionary(grouping: tests, by: { $0.id / 5 })
        return screens.values.flatMap { group -> [(features: [Double], point: CGPoint, id: Int)] in
            let xs = group.map(\.point.x), ys = group.map(\.point.y)
            let width = xs.max()! - xs.min()!, height = ys.max()! - ys.min()!
            let midX = (xs.max()! + xs.min()!) / 2, midY = (ys.max()! + ys.min()!) / 2
            return group.filter {
                abs($0.point.x - midX) > width * 0.35 || abs($0.point.y - midY) > height * 0.35
            }
        }
    }

    // Comparăm trei variante pe punctele de azi și o păstrăm pe cea mai bună.
    nonisolated private static func improveOnHistory(
        _ today: [(features: [Double], point: CGPoint)],
        _ tests: [(features: [Double], point: CGPoint, id: Int)],
        _ old: GazeModel?,
        _ layout: String
    ) -> (model: GazeModel, before: Double?, edges: Double) {
        let count = today[0].features.count
        let history = GazeExample.load(layout: layout).filter { $0.f.count >= GazeModel.imageCount }
        var best = build(today, tests)
        if !history.isEmpty {
            // Datele de azi contează dublu.
            let past = history.map { (features: $0.f, point: CGPoint(x: $0.x, y: $0.y)) }
            let combined = build(past + today + today, tests)
            if combined.error < best.error { best = combined }
        }
        var before: Double?
        var keptOld = false
        if var old, old.count == count {
            let error = old.score(tests)
            before = error
            if error < best.error {
                old.error = error
                best = old
                keptOld = true
            }
        }
        let added = today.map { GazeExample(f: $0.features, x: Double($0.point.x), y: Double($0.point.y)) }
            + tests.map { GazeExample(f: $0.features, x: Double($0.point.x), y: Double($0.point.y)) }
        GazeExample.save(history + added, layout: layout)
        // Marginile și colțurile, măsurate înainte ca punctele de verificare să fie învățate.
        let outer = outerTests(tests)
        let edges = best.score(outer)
        if !keptOld {
            for test in tests { best.add(test.features, test.point) }
            best.solve()
        }
        return (best, before, edges)
    }

    nonisolated private static func build(
        _ training: [(features: [Double], point: CGPoint)],
        _ tests: [(features: [Double], point: CGPoint, id: Int)]
    ) -> GazeModel {
        var result = GazeModel(training: training)
        // Alegem netezimea fiecărui model și cât contează fiecare, după punctele de verificare.
        var best = (error: Double.infinity, lambda: 100.0)
        for lambda in [10.0, 30, 100, 300, 1000] {
            result.image.lambda = lambda
            result.image.solve()
            let error = result.score(tests)
            if error < best.error { best = (error, lambda) }
        }
        result.image.lambda = best.lambda
        result.image.solve()

        var mix = (error: best.error, lambda: 3.0, blend: 0.0)
        if result.geometry != nil {
            for lambda in [0.3, 1.0, 3, 10, 30] {
                result.geometry?.lambda = lambda
                result.geometry?.solve()
                for blend in [0.25, 0.5, 0.75, 1.0] {
                    result.blend = blend
                    let error = result.score(tests)
                    if error < mix.error { mix = (error, lambda, blend) }
                }
            }
        }
        result.geometry?.lambda = mix.lambda
        result.geometry?.solve()
        result.blend = mix.blend
        result.error = mix.error
        return result
    }

    private func onScreen(_ point: CGPoint) -> CGPoint {
        screens.map { id in
            let area = CGDisplayBounds(id)
            return CGPoint(x: min(max(point.x, area.minX), area.maxX - 1),
                           y: min(max(point.y, area.minY), area.maxY - 1))
        }.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) } ?? point
    }

    private func showDot(at position: CGPoint, on screen: CGDirectDisplayID, size: CGFloat = 24) {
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
            view.layer?.borderColor = NSColor.white.cgColor
            panel.contentView = view
            dot = panel
        }
        let area = CGDisplayBounds(screen)
        dot?.contentView?.layer?.cornerRadius = size / 2
        dot?.contentView?.layer?.borderWidth = size / 4
        dot?.setFrame(appKitRect(CGRect(x: area.minX + position.x * area.width - size / 2,
                                        y: area.minY + position.y * area.height - size / 2,
                                        width: size, height: size)), display: true)
        dot?.orderFrontRegardless()
    }
}
