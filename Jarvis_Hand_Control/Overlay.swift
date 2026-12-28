import SwiftUI
import AppKit
import AVFoundation
import Combine
import ApplicationServices

// Indicator mic în partea de sus a ecranului; nu primește clickuri.
@MainActor
final class HUD {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    private var mode: String?

    // Numele modului rămâne pe ecran; acțiunile apar lângă el.
    func setMode(_ name: String?) {
        mode = name
        hideTask?.cancel()
        if let name { present(name) } else { panel?.orderOut(nil) }
    }

    func show(_ text: String) {
        present(mode.map { "\($0)  ·  \(text)" } ?? text)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            if let mode = self.mode { self.present(mode) } else { self.panel?.orderOut(nil) }
        }
    }

    private func present(_ text: String) {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let label = Text(text)
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.75), in: Capsule())
            .fixedSize()
        let view = NSHostingView(rootView: label)
        panel.contentView = view
        let size = view.fittingSize
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 12,
                                  width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}

@MainActor
final class DiagnosticsModel: ObservableObject {
    @Published var hands: [HandPose] = []
    @Published var fps = 0
    @Published var allowed = false

    private var count = 0
    private var since = Date()

    func update(_ hands: [HandPose]) {
        self.hands = hands
        count += 1
        if Date().timeIntervalSince(since) >= 1 {
            fps = count
            count = 0
            since = Date()
            allowed = CGPreflightPostEventAccess()
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let refresh: Int // forțează actualizarea după pornirea camerei

    func makeNSView(context: Context) -> NSView {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        let view = NSView()
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Imaginea în oglindă, ca punctele desenate să se suprapună.
        guard let layer = nsView.layer as? AVCaptureVideoPreviewLayer,
              let connection = layer.connection, connection.isVideoMirroringSupported,
              !connection.isVideoMirrored else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
    }
}

struct DiagnosticsView: View {
    @ObservedObject var model: DiagnosticsModel
    let session: AVCaptureSession

    var body: some View {
        VStack(alignment: .leading) {
            CameraPreview(session: session, refresh: model.fps)
                .overlay {
                    Canvas { context, size in
                        for hand in model.hands {
                            for point in hand.joints {
                                let rect = CGRect(x: point.x * size.width - 4,
                                                  y: point.y * size.height - 4, width: 8, height: 8)
                                context.fill(Path(ellipseIn: rect), with: .color(.green))
                            }
                        }
                    }
                }
                .frame(width: 640, height: 480)
            Text("Cadre/s: \(model.fps)   Mâini: \(model.hands.count)")
            Text("Gesturi: " + model.hands.map(\.gesture.title).joined(separator: " | "))
            Text(model.allowed ? "Permisiune de control: DA" : "Permisiune de control: NU")
        }
        .padding()
    }
}
