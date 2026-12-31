import SwiftUI
import MetalKit

// Mii de particule desenate pe placa grafică; formele se amestecă lin între ele.
struct ParticleBrainView: NSViewRepresentable {
    let model: OrbModel

    func makeCoordinator() -> ParticleRenderer { ParticleRenderer(model: model) }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.preferredFramesPerSecond = 60
        view.layer?.isOpaque = false // fundal transparent
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}
}

private struct Particle {
    var brain: SIMD4<Float> // a patra valoare: număr aleator propriu
    var helix: SIMD4<Float>
    var galaxy: SIMD4<Float>
}

private struct Uniforms {
    var color: SIMD4<Float>
    var time: Float
    var energy: Float
    var turn: Float
    var brain: Float
    var helix: Float
    var galaxy: Float
    var pointScale: Float
    var aspect: Float
}

@MainActor
final class ParticleRenderer: NSObject, @preconcurrency MTKViewDelegate {
    let device = MTLCreateSystemDefaultDevice()
    private let model: OrbModel
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var buffer: MTLBuffer?
    private let count = 24000
    private let started = Date()
    private var last = Date()
    private var weights = SIMD3<Float>(1, 0, 0)
    private var color = SIMD4<Float>(0.3, 0.62, 1, 1)
    private var energy: Float = 0

    init(model: OrbModel) {
        self.model = model
        super.init()
        guard let device else { return }
        queue = device.makeCommandQueue()
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "particleVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "particleFragment")
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = .bgra8Unorm
            // Lumina se adună, ca particulele suprapuse să strălucească.
            target.isBlendingEnabled = true
            target.sourceRGBBlendFactor = .one
            target.destinationRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("Metal: \(error)")
        }
        let particles = Self.makeParticles(count)
        buffer = device.makeBuffer(bytes: particles, length: MemoryLayout<Particle>.stride * particles.count,
                                   options: .storageModeShared)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Fereastră ascunsă: nu consumăm nimic.
        guard view.window?.isVisible == true, let pipeline, let buffer,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = queue?.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        let now = Date()
        let dt = Float(min(now.timeIntervalSince(last), 0.05))
        last = now

        // Ținta depinde de stare; apropierea este treptată, deci fără salturi.
        var goal = SIMD3<Float>(1, 0, 0)
        var tint = SIMD4<Float>(0.3, 0.62, 1, 1)
        if model.failed {
            tint = SIMD4(1, 0.3, 0.35, 1)
        } else if model.away {
            goal = SIMD3(0, 0, 1)
        } else if model.state == .thinking {
            goal = SIMD3(0, 1, 0)
            tint = SIMD4(0.55, 0.55, 1, 1)
        } else if model.state == .listening {
            tint = SIMD4(0.3, 0.75, 1, 1)
        }
        let pulse = model.state == .speaking ? Float(exp(-now.timeIntervalSince(model.lastWord) * 5)) : 0
        let voice = model.state == .listening ? Float(model.level) : 0
        energy += (max(pulse, voice) - energy) * (1 - exp(-dt * 14))
        weights += (goal - weights) * (1 - exp(-dt * 3.2))
        color += (tint - color) * (1 - exp(-dt * 5))

        let time = Float(now.timeIntervalSince(started))
        var uniforms = Uniforms(color: color, time: time, energy: energy, turn: sin(time * 0.35) * 0.75,
                                brain: weights.x, helix: weights.y, galaxy: weights.z,
                                pointScale: Float(view.drawableSize.width) / 560,
                                aspect: Float(view.drawableSize.width / max(view.drawableSize.height, 1)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private static func makeParticles(_ count: Int) -> [Particle] {
        func random(_ low: Float = 0, _ high: Float = 1) -> Float { Float.random(in: low...high) }
        func sphere() -> SIMD3<Float> {
            let y = random(-1, 1), angle = random(0, 2 * .pi)
            let r = sqrt(max(0, 1 - y * y))
            return SIMD3(r * cos(angle), y, r * sin(angle))
        }

        // Creier: două emisfere cu circumvoluțiuni, cerebel și trunchi.
        func brainPoint(_ i: Int) -> SIMD3<Float> {
            let part = i % 100
            if part < 80 {
                let side: Float = i % 2 == 0 ? 1 : -1
                var p = SIMD3<Float>(0, 0, 0)
                var d = sphere()
                for _ in 0..<6 {
                    d = sphere()
                    let fold = sin(d.x * 11 + 3 * sin(d.y * 6)) * sin(d.y * 9 + 3 * sin(d.z * 7 + d.x * 4))
                    let swell = 1 + 0.085 * fold
                    p = SIMD3(d.x * 0.93 * swell, d.y * 0.64 * swell + 0.12, d.z * 0.34 * swell + side * 0.29)
                    if abs(fold) > 0.16 { break } // șanțurile rămân mai rare
                }
                if p.y < -0.2 { p.y = -0.2 + (p.y + 0.2) * 0.45 }
                return i % 9 == 0 ? p * random(0.55, 0.95) : p
            } else if part < 93 {
                let d = sphere()
                let stripe = 1 + 0.07 * sin(d.y * 26)
                return SIMD3(0.56 + d.x * 0.33 * stripe, -0.42 + d.y * 0.2 * stripe, d.z * 0.42 * stripe)
            }
            let t = random(), angle = random(0, 2 * .pi)
            return SIMD3(0.24 + t * 0.12 + 0.09 * cos(angle), -0.3 - t * 0.55, 0.09 * sin(angle))
        }

        func helixPoint(_ i: Int) -> SIMD3<Float> {
            let y = random(-1, 1), strand: Float = i % 2 == 0 ? 0 : .pi
            let angle = y * 5 + strand
            let radius: Float = i % 5 == 0 ? random(-0.4, 0.4) : 0.4 + random(-0.035, 0.035)
            let rung = i % 5 == 0 ? (y * 11).rounded() / 11 : y
            let turn = i % 5 == 0 ? rung * 5 : angle
            return SIMD3(radius * cos(turn), rung * 0.95, radius * sin(turn))
        }

        func galaxyPoint(_ i: Int) -> SIMD3<Float> {
            let r = pow(random(), 0.6) * 1.05
            let angle = r * 4.2 + Float(i % 3) * 2 * .pi / 3 + random(-0.35, 0.35) * (1.1 - r)
            return SIMD3(r * cos(angle), random(-0.04, 0.04) * (1.2 - r), r * sin(angle))
        }

        return (0..<count).map { i in
            Particle(brain: SIMD4(brainPoint(i), random()), helix: SIMD4(helixPoint(i), 0),
                     galaxy: SIMD4(galaxyPoint(i), 0))
        }
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Particle { float4 brain; float4 helix; float4 galaxy; };
    struct Uniforms {
        float4 color;
        float time, energy, turn, brain, helix, galaxy, pointScale, aspect;
    };
    struct Out {
        float4 position [[position]];
        float size [[point_size]];
        float4 color;
    };

    vertex Out particleVertex(uint id [[vertex_id]],
                              const device Particle *particles [[buffer(0)]],
                              constant Uniforms &u [[buffer(1)]]) {
        Particle item = particles[id];
        float seed = item.brain.w;
        float spin = u.time * 0.45;
        float3 g = item.galaxy.xyz;
        g = float3(g.x * cos(spin) - g.z * sin(spin), g.y, g.x * sin(spin) + g.z * cos(spin));
        g.y += g.z * 0.45;
        float h = u.time * 0.9;
        float3 d = item.helix.xyz;
        d = float3(d.x * cos(h) - d.z * sin(h), d.y, d.x * sin(h) + d.z * cos(h));

        float3 p = item.brain.xyz * u.brain + d * u.helix + g * u.galaxy;
        p += 0.012 * sin(u.time * 1.6 + seed * 40.0 + p.yzx * 7.0);
        p *= 1.0 + u.energy * (0.05 + 0.09 * seed);

        float c = cos(u.turn), s = sin(u.turn);
        p = float3(p.x * c + p.z * s, p.y, p.z * c - p.x * s);
        float depth = 1.0 / (1.0 - p.z * 0.22);

        Out out;
        out.position = float4(p.x * 0.8 * depth, p.y * 0.8 * depth * u.aspect, 0.0, 1.0);
        bool spark = id % 61 == 0;
        float wave = 0.5 + 0.5 * sin(length(item.brain.xyz) * 16.0 - u.time * 5.0);
        float light = (0.16 + 0.22 * saturate(p.z + 0.6)) * (1.0 + u.energy * wave * 2.2);
        if (spark) {
            light = 0.55 + 0.45 * sin(u.time * 3.0 + seed * 30.0);
        }
        out.size = max(1.0, (spark ? 8.0 : 2.2 + seed * 1.8) * depth * u.pointScale);
        float3 tone = mix(u.color.rgb, float3(1.0), spark ? 0.7 : saturate(seed - 0.72));
        out.color = float4(tone * light, light);
        return out;
    }

    fragment float4 particleFragment(Out in [[stage_in]], float2 point [[point_coord]]) {
        float d = length(point - 0.5) * 2.0;
        float soft = exp(-d * d * 3.5) * saturate(1.0 - d);
        return in.color * soft * 1.5;
    }
    """
}
