import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import Vision

enum Gesture: String, Sendable, CaseIterable {
    case none, point, palm, victory, pinch, rock, three, fist, pinky

    var title: String {
        switch self {
        case .none: return "—"
        case .point: return "Arătător"
        case .palm: return "Palmă"
        case .victory: return "V"
        case .pinch: return "Pinch"
        case .rock: return "Rock"
        case .three: return "Trei degete"
        case .fist: return "Pumn"
        case .pinky: return "Degetul mic"
        }
    }
}

struct HandPose: Sendable {
    let gesture: Gesture
    /// Poziția mâinii: 0...1, oglindită, cu (0,0) în stânga sus.
    let position: CGPoint
    /// Punctele detectate, în aceleași coordonate (pentru diagnostic).
    let joints: [CGPoint]
    /// Distanța degetului mare față de baza arătătorului (pentru „trăgaci”).
    let thumb: Double?
}

// Camera, analiza imaginii și antrenarea personală rulează pe o coadă separată.
final class HandCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    var onPose: (@Sendable ([HandPose]) -> Void)?
    var onTrainingDone: (@Sendable (Bool) -> Void)?
    var onPresence: (@Sendable () -> Void)?
    var onFace: (@Sendable (FaceInfo) -> Void)?
    var onMessage: (@Sendable (String) -> Void)?
    var onShush: (@Sendable () -> Void)?

    private var pinchLimit = UserDefaults.standard.object(forKey: "pinchLimit") as? Double ?? 0.28
    private var curlLimit = UserDefaults.standard.object(forKey: "curlLimit") as? Double ?? 1.35
    private var thresholdStart: Date?
    private var pinchRatios: [[Double]] = [[], [], []]
    private var reachRatios: [[Double]] = [[], [], []]
    private var mouth: CGRect? // în coordonatele imaginii, 0...1
    private var shushFrames = 0
    private let faceQueue = DispatchQueue(label: "Jarvis.Faces", qos: .utility)
    private var faceBusy = false

    // Măsoară mâna ta: 4 s palmă, 4 s pinch, 4 s pumn.
    func calibrateThresholds() {
        queue.async {
            self.pinchRatios = [[], [], []]
            self.reachRatios = [[], [], []]
            self.thresholdStart = Date()
            self.onMessage?("Ține palma deschisă")
        }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Jarvis.CameraQueue")
    private var isConfigured = false
    private var wasPinching = [false, false] // stânga, dreapta
    private var emptyFrames = 0
    private var frameNumber = 0

    private let storeKey = "gestureSamples"
    private var samples: [String: [[Double]]] =
        UserDefaults.standard.dictionary(forKey: "gestureSamples") as? [String: [[Double]]] ?? [:]
    private var training: Gesture?
    private var recorded: [[Double]] = []
    private var trainingDeadline = Date()

    private static let jointNames: [VNHumanHandPoseObservation.JointName] = [
        .wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip
    ]

    func start() {
        queue.async {
            if !self.isConfigured { self.configure() }
            if self.isConfigured, !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.wasPinching = [false, false]
            self.training = nil
        }
    }

    func train(_ gesture: Gesture) {
        queue.async {
            self.training = gesture
            self.recorded = []
            self.trainingDeadline = Date().addingTimeInterval(12)
        }
    }

    func clearTraining() {
        queue.async {
            self.samples = [:]
            UserDefaults.standard.removeObject(forKey: self.storeKey)
        }
    }

    private func configure() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(output) else {
            print("Camera nu a putut fi configurată")
            return
        }
        session.addInput(input)
        session.addOutput(output)

        // 60 de cadre pe secundă, dacă această cameră poate.
        if let format = device.formats.first(where: { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return size.width == 640 && size.height == 480
                && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 60 }
        }), (try? device.lockForConfiguration()) != nil {
            device.activeFormat = format
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
            device.unlockForConfiguration()
        }
        isConfigured = true
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // Fără mână în cadru analizăm doar un cadru din 6, ca să economisim bateria.
        frameNumber += 1
        // Din când în când verificăm dacă mai e cineva în fața calculatorului.
        if frameNumber % 8 == 0, !faceBusy, let picture = CMSampleBufferGetImageBuffer(sampleBuffer) {
            faceBusy = true
            nonisolated(unsafe) let image = picture
            faceQueue.async { self.detectFaces(image) }
        }
        if emptyFrames > 45, frameNumber % 6 != 0 { return }

        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let aspect = CGFloat(CVPixelBufferGetWidth(image)) / CGFloat(CVPixelBufferGetHeight(image))

        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        let handler = VNImageRequestHandler(cvPixelBuffer: image, orientation: .up)
        try? handler.perform([request])

        // Ordonate de la stânga la dreapta, ca în oglindă (mâinile nu trebuie încrucișate).
        let hands = (request.results ?? []).sorted {
            let first = (try? $0.recognizedPoint(.indexMCP).location.x) ?? 0
            let second = (try? $1.recognizedPoint(.indexMCP).location.x) ?? 0
            return first > second
        }
        emptyFrames = hands.isEmpty ? emptyFrames + 1 : 0

        if let gesture = training, Date() > trainingDeadline {
            training = nil
            print("Antrenare oprită pentru \(gesture.title): mâna nu s-a văzut suficient")
            onTrainingDone?(false)
        }

        // Degetul arătător la buze, ținut puțin, pornește modul liniște.
        if let mouth, let tip = hands.first.flatMap({ try? $0.recognizedPoint(.indexTip) }),
           tip.confidence > 0.4, mouth.insetBy(dx: -0.02, dy: -0.04).contains(tip.location) {
            shushFrames += 1
            if shushFrames == 20 { onShush?() }
        } else {
            shushFrames = 0
        }
        updateThresholds()

        onPose?(hands.enumerated().compactMap { offset, hand in
            pose(from: hand, aspect: aspect, slot: hands.count == 1 ? 1 : min(offset, 1))
        })
    }

    private func pose(from hand: VNHumanHandPoseObservation, aspect: CGFloat, slot: Int) -> HandPose? {
        guard let points = try? hand.recognizedPoints(.all) else { return nil }

        func p(_ name: VNHumanHandPoseObservation.JointName, min: Float = 0.3) -> CGPoint? {
            guard let point = points[name], point.confidence > min else { return nil }
            return CGPoint(x: point.location.x * aspect, y: point.location.y)
        }
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        func mirrored(_ a: CGPoint) -> CGPoint { CGPoint(x: 1 - a.x / aspect, y: 1 - a.y) }

        guard let wrist = p(.wrist), let palm = p(.middleMCP), let anchor = p(.indexMCP) else { return nil }
        let size = distance(wrist, palm)
        guard size > 0.03 else { return nil }

        // Forma mâinii, independentă de poziție și distanță (99 = punct nevăzut).
        let features: [Double] = Self.jointNames.flatMap { name -> [Double] in
            guard let point = p(name, min: 0.15) else { return [99, 99] }
            return [Double((point.x - wrist.x) / size), Double((point.y - wrist.y) / size)]
        }

        if let start = thresholdStart, let thumb = p(.thumbTip), let tip = p(.indexTip),
           let middle = p(.middleTip, min: 0.15) {
            let time = Date().timeIntervalSince(start)
            let phase = Int(time / 4)
            // Prima secundă din fiecare fază e timp de reacție.
            if phase < 3, time - Double(phase) * 4 > 1 {
                pinchRatios[phase].append(Double(distance(thumb, tip) / size))
                reachRatios[phase].append(Double(distance(middle, wrist) / size))
            }
        }

        var curled = 0
        func finger(_ tipName: VNHumanHandPoseObservation.JointName,
                    _ pipName: VNHumanHandPoseObservation.JointName) -> Bool {
            guard let tip = p(tipName, min: 0.15) else { return false }
            let reach = distance(tip, wrist)
            if reach < size * curlLimit {
                curled += 1
                return false
            }
            guard let pip = p(pipName, min: 0.15) else { return false }
            return reach > distance(pip, wrist) * 1.15
        }
        let index = finger(.indexTip, .indexPIP)
        let middle = finger(.middleTip, .middlePIP)
        let ring = finger(.ringTip, .ringPIP)
        let little = finger(.littleTip, .littlePIP)
        let fist = curled >= 3 && !index && !middle && !ring && !little

        var pinching = false
        if !fist, let thumb = p(.thumbTip), let indexTip = p(.indexTip) {
            pinching = distance(thumb, indexTip) < size * (wasPinching[slot] ? pinchLimit + 0.17 : pinchLimit)
        }
        wasPinching[slot] = pinching

        var gesture: Gesture
        if fist {
            gesture = .fist
        } else if pinching {
            gesture = .pinch
        } else if index && !middle && !ring && little {
            gesture = .rock
        } else if !index && !middle && !ring && little {
            gesture = .pinky
        } else if index && middle && ring && little {
            gesture = .palm
        } else if index && middle && ring {
            gesture = .three
        } else if index && middle && !little {
            gesture = .victory
        } else if index && !middle && !ring && !little {
            gesture = .point
        } else {
            gesture = .none
        }

        record(features)
        if let learned = classify(features) { gesture = learned }

        return HandPose(gesture: gesture,
                        // Mijlocul palmei tremură mai puțin decât un singur punct.
                        position: mirrored(CGPoint(x: (anchor.x + palm.x) / 2, y: (anchor.y + palm.y) / 2)),
                        joints: Self.jointNames.compactMap { p($0).map(mirrored) },
                        thumb: p(.thumbTip, min: 0.15).map { Double(distance($0, anchor) / size) })
    }

    private func detectFaces(_ picture: CVPixelBuffer) {
        let faces = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cvPixelBuffer: picture, orientation: .up).perform([faces])
        let found = faces.results ?? []
        let main = found.max { $0.boundingBox.width < $1.boundingBox.width }
        if main != nil { onPresence?() }
        onFace?(FaceInfo(count: found.count, yaw: main?.yaw?.doubleValue ?? 0,
                         width: Double(main?.boundingBox.width ?? 0)))
        var lipsBox: CGRect?
        if let main, let lips = main.landmarks?.outerLips?.normalizedPoints, !lips.isEmpty {
            let box = main.boundingBox
            let xs = lips.map { box.minX + $0.x * box.width }
            let ys = lips.map { box.minY + $0.y * box.height }
            lipsBox = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0,
                             width: (xs.max() ?? 0) - (xs.min() ?? 0),
                             height: (ys.max() ?? 0) - (ys.min() ?? 0))
        }
        let result = lipsBox
        queue.async {
            self.mouth = result
            self.faceBusy = false
        }
    }

    private func updateThresholds() {
        guard let start = thresholdStart else { return }
        let time = Date().timeIntervalSince(start)
        if time >= 4, time < 4.1 { onMessage?("Acum ține pinch") }
        if time >= 8, time < 8.1 { onMessage?("Acum strânge pumnul") }
        guard time >= 12 else { return }
        thresholdStart = nil
        func median(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.sorted()[values.count / 2]
        }
        guard let open = median(pinchRatios[0]), let pinch = median(pinchRatios[1]),
              let straight = median(reachRatios[0]), let fist = median(reachRatios[2]),
              open > pinch + 0.2, straight > fist + 0.3 else {
            onMessage?("Calibrare nereușită. Încearcă din nou.")
            return
        }
        let newPinch = min(max(pinch + (open - pinch) * 0.25, 0.18), 0.42)
        let newCurl = min(max((straight + fist) / 2, 1.15), 1.6)
        // Media cu valoarea anterioară: o singură calibrare ratată nu strică totul.
        let calibrated = UserDefaults.standard.object(forKey: "pinchLimit") != nil
        pinchLimit = calibrated ? (pinchLimit + newPinch) / 2 : newPinch
        curlLimit = calibrated ? (curlLimit + newCurl) / 2 : newCurl
        UserDefaults.standard.set(pinchLimit, forKey: "pinchLimit")
        UserDefaults.standard.set(curlLimit, forKey: "curlLimit")
        onMessage?("Gesturi calibrate pe mâna ta")
    }

    private func record(_ features: [Double]) {
        guard let gesture = training else { return }
        recorded.append(features)
        if recorded.count >= 45 {
            // Exemplele noi se adună peste cele vechi (cele mai recente 180).
            samples[gesture.rawValue] = Array(((samples[gesture.rawValue] ?? []) + recorded).suffix(180))
            UserDefaults.standard.set(samples, forKey: storeKey)
            training = nil
            onTrainingDone?(true)
        }
    }

    // Cel mai apropiat exemplu învățat, doar dacă seamănă destul.
    private func classify(_ features: [Double]) -> Gesture? {
        var best: (gesture: Gesture, distance: Double)?
        for (name, list) in samples {
            guard let gesture = Gesture(rawValue: name) else { continue }
            for sample in list where sample.count == features.count {
                var sum = 0.0
                var count = 0
                for i in stride(from: 0, to: features.count, by: 2)
                where features[i] != 99 && sample[i] != 99 {
                    sum += hypot(features[i] - sample[i], features[i + 1] - sample[i + 1])
                    count += 1
                }
                guard count >= 14 else { continue }
                let distance = sum / Double(count)
                if distance < (best?.distance ?? 0.18) { best = (gesture, distance) }
            }
        }
        return best?.gesture
    }
}
