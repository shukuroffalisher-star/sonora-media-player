import AppKit
import MetalKit

let visualNames = [L("Спектр"), L("Осциллограф"), L("Кольцо"), L("Тоннель"), L("Звёзды"), L("Сияние"), L("Искры"), L("Горы")]

/// Цвет с прозрачностью, уже умноженный.
typealias Ink = SIMD4<Float>
typealias Spot = SIMD2<Float>

private func hue(_ h: Float, _ alpha: Float = 1) -> Ink {
    let s: Float = 0.92, h = (h - h.rounded(.down)) * 6
    let f = { (n: Float) -> Float in
        let k = (n + h).truncatingRemainder(dividingBy: 6)
        return 1 - s * max(0, min(k, 4 - k, 1))
    }
    return Ink(f(5), f(3), f(1), 1) * alpha
}
private let white = Ink(1, 1, 1, 1)
private let clear = Ink(0, 0, 0, 0)

/// Рисует треугольниками на видеочипе: на весь экран и плавно.
private final class Brush {
    struct Vertex { var at: Spot; var ink: Ink }
    var list: [Vertex] = []

    func triangle(_ a: Spot, _ b: Spot, _ c: Spot, _ x: Ink, _ y: Ink, _ z: Ink) {
        list.append(Vertex(at: a, ink: x))
        list.append(Vertex(at: b, ink: y))
        list.append(Vertex(at: c, ink: z))
    }
    /// Четыре угла по кругу.
    func quad(_ p: [Spot], _ i: [Ink]) {
        triangle(p[0], p[1], p[2], i[0], i[1], i[2])
        triangle(p[0], p[2], p[3], i[0], i[2], i[3])
    }
    func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ near: Ink, _ far: Ink? = nil) {
        quad([Spot(x, y), Spot(x + w, y), Spot(x + w, y + h), Spot(x, y + h)], [near, near, far ?? near, far ?? near])
    }
    func line(_ a: Spot, _ b: Spot, _ w: Float, _ ink: Ink) {
        let d = b - a, long = max(sqrt(d.x * d.x + d.y * d.y), 0.001)
        let n = Spot(-d.y, d.x) / long * w / 2
        quad([a + n, b + n, b - n, a - n], [ink, ink, ink, ink])
    }
    /// Ломаная одной лентой: стыки не темнеют.
    func path(_ p: [Spot], _ w: Float, _ ink: Ink, closed: Bool = false) {
        guard p.count > 1 else { return }
        var left: [Spot] = [], right: [Spot] = []
        for i in p.indices {
            let a = i > 0 ? p[i - 1] : closed ? p[p.count - 2] : p[i]
            let b = i < p.count - 1 ? p[i + 1] : closed ? p[1] : p[i]
            let d = b - a, long = max(sqrt(d.x * d.x + d.y * d.y), 0.001)
            let n = Spot(-d.y, d.x) / long * w / 2
            left.append(p[i] + n)
            right.append(p[i] - n)
        }
        for i in 1..<p.count { quad([left[i - 1], left[i], right[i], right[i - 1]], [ink, ink, ink, ink]) }
    }
    func dot(_ c: Spot, _ r: Float, _ ink: Ink, edge: Ink? = nil, sides: Int = 40) {
        var last = c + Spot(r, 0)
        for k in 1...sides {
            let a = Float(k) / Float(sides) * 2 * .pi
            let next = c + Spot(cos(a), sin(a)) * r
            triangle(c, last, next, ink, edge ?? ink, edge ?? ink)
            last = next
        }
    }
    func glow(_ c: Spot, _ r: Float, _ ink: Ink, _ strength: Float) { dot(c, r, ink * min(strength * 2, 1), edge: clear) }
}

/// Плавное значение между полосами спектра, `t` от 0 до 1.
func level(_ bars: [Float], _ t: Float) -> Float {
    let x = min(max(t, 0), 1) * Float(bars.count - 1), i = min(Int(x), bars.count - 2)
    var f = x - Float(i)
    f = f * f * (3 - 2 * f)
    return bars[i] * (1 - f) + bars[i + 1] * f
}
private func smooth(_ bars: [Float], _ t: Float) -> Float {
    [-0.08, -0.04, 0, 0.04, 0.08].reduce(0) { $0 + level(bars, t + $1) } / 5
}

/// Восемь картинок, которые рисует сама музыка.
final class VisualView: MTKView, MTKViewDelegate {
    var kind = 0
    var source: (() -> (Meter, [Float]))?
    private let brush = Brush()
    private var commands: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var buffers: [MTLBuffer?] = [nil, nil, nil]
    private var turn = 0
    private let slots = DispatchSemaphore(value: 3)
    private var last = now()

    private var time: Float = 0
    /// Скорость растёт с басом, поэтому движение накапливаем отдельно.
    private var run: Float = 0
    private var bass: Float = 0
    /// Прошлые спектры, новые в начале.
    private var past: [[Float]] = []
    private var since: Float = 0
    private static let beat: Float = 0.05
    /// Спектр `age` шагов назад. Между шагами переходит плавно, поэтому картинка движется каждый кадр.
    private func history(_ age: Float) -> [Float] {
        guard let first = past.first else { return [Float](repeating: 0, count: bandCount) }
        let x = max(age - since / Self.beat, 0), i = Int(x), f = x - Float(i)
        guard i + 1 < past.count else { return i < past.count ? past[i] : first.map { _ in 0 } }
        return zip(past[i], past[i + 1]).map { $0 + ($1 - $0) * f }
    }
    private struct Spark { var at: Spot; var speed: Spot; var life: Float; var hue: Float }
    private var sparks: [Spark] = []

    init() {
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        clearColor = MTLClearColor(red: 5 / 255, green: 6 / 255, blue: 12 / 255, alpha: 1)
        colorPixelFormat = .bgra8Unorm
        sampleCount = 4
        delegate = self
        isPaused = true
        guard let device else { return }
        commands = device.makeCommandQueue()
        let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float2 at; float4 ink; };
        struct F { float4 at [[position]]; float4 ink; };
        vertex F v(uint i [[vertex_id]], const device V *list [[buffer(0)]], constant float2 &size [[buffer(1)]]) {
            F o; o.at = float4(list[i].at.x / size.x * 2 - 1, 1 - list[i].at.y / size.y * 2, 0, 1); o.ink = list[i].ink; return o;
        }
        fragment float4 f(F in [[stage_in]]) { return in.ink; }
        """
        guard let library = try? device.makeLibrary(source: shader, options: nil) else { return }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "v")
        d.fragmentFunction = library.makeFunction(name: "f")
        d.rasterSampleCount = 4
        let c = d.colorAttachments[0]!
        c.pixelFormat = .bgra8Unorm
        c.isBlendingEnabled = true
        c.sourceRGBBlendFactor = .one
        c.sourceAlphaBlendFactor = .one
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha
        c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try? device.makeRenderPipelineState(descriptor: d)
    }
    required init(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let dt = Float(min(now() - last, 0.1))
        last = now()
        guard let pipeline, let commands, let device, bounds.width > 10, let (meter, wave) = source?() else { return }
        brush.list.removeAll(keepingCapacity: true)
        scene(Float(bounds.width), Float(bounds.height), meter, wave, dt)
        guard !brush.list.isEmpty, slots.wait(timeout: .now() + 0.1) == .success else { return }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable, let order = commands.makeCommandBuffer(), let e = order.makeRenderCommandEncoder(descriptor: pass) else {
            slots.signal()
            return
        }
        order.addCompletedHandler { [slots] _ in slots.signal() }
        let need = brush.list.count * MemoryLayout<Brush.Vertex>.stride
        turn = (turn + 1) % 3
        if (buffers[turn]?.length ?? 0) < need { buffers[turn] = device.makeBuffer(length: need * 3 / 2, options: .storageModeShared) }
        if let b = buffers[turn] {
            brush.list.withUnsafeBytes { b.contents().copyMemory(from: $0.baseAddress!, byteCount: need) }
            var size = Spot(Float(bounds.width), Float(bounds.height))
            e.setRenderPipelineState(pipeline)
            e.setVertexBuffer(b, offset: 0, index: 0)
            e.setVertexBytes(&size, length: 8, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: brush.list.count)
        }
        e.endEncoding()
        order.present(drawable)
        order.commit()
    }

    private func scene(_ w: Float, _ h: Float, _ m: Meter, _ wave: [Float], _ dt: Float) {
        let low = m.bars[..<4].reduce(0, +) / 4
        bass += (low - bass) * min(dt * 9, 1)
        time += dt
        run += dt * (0.15 + bass * 1.4)
        since += dt
        while since >= Self.beat {
            since -= Self.beat
            past.insert(m.bars, at: 0)
            if past.count > 48 { past.removeLast() }
        }
        switch kind {
        case 0: spectrum(w, h, m)
        case 1: scope(w, h, wave)
        case 2: ring(w, h, m)
        case 3: tunnel(w, h)
        case 4: stars(w, h)
        case 5: aurora(w, h, m)
        case 6: fountain(w, h, m, dt)
        default: mountains(w, h)
        }
    }

    private func spectrum(_ w: Float, _ h: Float, _ m: Meter) {
        let n = 64, step = w / Float(n), floor = h * 0.74
        for i in 0..<n {
            let t = Float(i) / Float(n - 1), x = Float(i) * step
            let high = pow(level(m.bars, t), 1.2) * h * 0.66 + 2
            let ink = hue(0.55 + t * 0.4 + time * 0.02)
            brush.rect(x, floor, step - 2, -high, ink, ink * 0.35)
            // отражение
            brush.rect(x, floor + 3, step - 2, high * 0.35, ink * 0.28, clear)
            brush.rect(x, floor - pow(level(m.peaks, t), 1.2) * h * 0.66 - 5, step - 2, 2, white)
        }
    }

    private func scope(_ w: Float, _ h: Float, _ wave: [Float]) {
        guard wave.count >= 1100 else { return }
        // начинаем с перехода через ноль, чтобы волна не прыгала
        let start = (1..<wave.count - 1024).first { wave[$0 - 1] <= 0 && wave[$0] > 0 } ?? 0
        let points = (0..<512).map { i -> Spot in
            let x = Float(i) / 511, fade = pow(max(sin(x * .pi), 0), 0.4)
            return Spot(x * w, h / 2 - min(max(wave[start + i * 2] * fade * h * 0.46, -h * 0.48), h * 0.48))
        }
        let tint = 0.48 + time * 0.02
        brush.glow(Spot(w, h) / 2, w * 0.45, hue(tint), 0.03 + bass * 0.12)
        for (width, alpha) in [(14, 0.05), (7, 0.12), (3, 0.5)] as [(Float, Float)] { brush.path(points, width, hue(tint, alpha)) }
        brush.path(points, 1.4, white)
    }

    private func ring(_ w: Float, _ h: Float, _ m: Meter) {
        let c = Spot(w, h) / 2, base = min(w, h) * (0.19 + bass * 0.05)
        brush.glow(c, base * 2.6, hue(0.62 + time * 0.03), 0.06 + bass * 0.2)
        // эхо прошлых мгновений расходится наружу
        for k in stride(from: 5, to: min(past.count, 40), by: 5) {
            let f = Float(k), grow = base * (1 + f * 0.045), bars = history(f)
            brush.path((0...96).map { i in
                let a = Float(i) / 96 * 2 * .pi, t = 1 - abs(Float(i) / 48 - 1)
                return c + Spot(sin(a), cos(a)) * (grow + level(bars, t) * base * 0.55)
            }, 1.4, hue(0.62 + f * 0.012 + time * 0.03, 0.32 * (1 - f / 40)), closed: true)
        }
        for i in 0..<160 {
            let a = Float(i) / 160 * 2 * .pi + time * 0.08, t = 1 - abs(Float(i) / 80 - 1)
            let d = Spot(sin(a), cos(a)), long = 3 + pow(level(m.bars, t), 1.3) * base * 1.25
            brush.line(c + d * base, c + d * (base + long), 2.6, hue(0.5 + t * 0.4 + time * 0.03))
        }
        brush.path((0...96).map { c + Spot(cos(Float($0) / 48 * .pi), sin(Float($0) / 48 * .pi)) * (base - 4) }, 1.5, white * 0.47, closed: true)
    }

    private func tunnel(_ w: Float, _ h: Float) {
        let far = sqrt(w * w + h * h) * 0.6, c = Spot(w, h) / 2
        let sway = Spot(sin(time * 0.5), cos(time * 0.37)) * h * 0.10
        for k in stride(from: 25, through: 0, by: -1) {
            let z = (Float(k) + 1 - (run * 1.6).truncatingRemainder(dividingBy: 1)) / 26
            let size = far * pow(1 - z, 3) + 4, near = 1 - z
            let bars = history(z * 26)
            let turn = time * 0.2 + z * 2.4
            brush.path((0...60).map { i in
                let a = Float(i) / 60 * 2 * .pi, t = 1 - abs(Float(i) / 30 - 1)
                return c + sway * z + Spot(cos(a + turn), sin(a + turn)) * size * (1 + smooth(bars, t) * 0.32)
            }, 0.8 + near * 3.4, hue(0.72 + z * 0.55 + time * 0.04, (0.15 + near * 0.85) * min(z, 0.2) * 5), closed: true)
        }
        brush.glow(c + sway, h * 0.22, white, 0.05 + bass * 0.3)
    }

    private func stars(_ w: Float, _ h: Float) {
        let c = Spot(w, h) / 2, far = max(w, h) * 0.75
        brush.glow(c, far * 0.5, hue(0.66 + time * 0.015), 0.04 + bass * 0.14)
        for i in 0..<420 {
            // место звезды постоянно и следует из её номера
            let f = { (k: Int) in Float(i * k % 1013) / 1013 }
            let a = f(397) * 2 * .pi + time * 0.03
            var z = (f(211) - run * (0.12 + f(577) * 0.12)).truncatingRemainder(dividingBy: 1)
            if z < 0 { z += 1 }
            let at = { (z: Float) in c + Spot(cos(a), sin(a)) * far * (0.03 + f(733) * 0.25) / (z + 0.05) }
            let near = (1 - z) * (1 - z)
            let ink = hue(0.55 + f(131) * 0.25) * 0.35 + white * 0.65
            brush.line(at(z + 0.012 + bass * 0.05), at(z), 0.8 + near * 2.4, ink * near)
        }
    }

    private func aurora(_ w: Float, _ h: Float, _ m: Meter) {
        for n in 0..<5 {
            let band = m.bars[n * 3 + 1] * 0.6 + m.bars[n * 3 + 2] * 0.4, k = Float(n)
            let ink = hue(0.36 + k * 0.10 + sin(time * 0.05) * 0.05, 0.18 + band * 0.42)
            var before: (Spot, Spot, Spot)?
            for i in 0...120 {
                let x = Float(i) / 120, slow = (time * 0.6 + run) * (0.22 + k * 0.05)
                let bend = sin(x * (3 + k) + slow) * 0.09 + sin(x * 7 - slow * 1.4 + k) * 0.05
                let y = h * (0.66 - k * 0.07 + bend * (0.6 + band))
                let high = h * (0.10 + band * 0.42) * (0.75 + 0.25 * sin(x * 23 + time))
                let row = (Spot(x * w, y - high), Spot(x * w, y), Spot(x * w, y + high * 0.22 + 6))
                if let b = before {
                    brush.quad([b.0, row.0, row.1, b.1], [clear, clear, ink, ink])
                    brush.quad([b.1, row.1, row.2, b.2], [ink, ink, clear, clear])
                }
                before = row
            }
        }
    }

    private func fountain(_ w: Float, _ h: Float, _ m: Meter, _ dt: Float) {
        let any = { Float.random(in: 0..<1) }
        for band in 0..<bandCount {
            let want = max(m.bars[band] - 0.35, 0) * dt * 90
            let count = Int(want) + (any() < want.truncatingRemainder(dividingBy: 1) ? 1 : 0)
            for _ in 0..<count where sparks.count <= 1400 {
                let t = (Float(band) + any()) / Float(bandCount)
                sparks.append(Spark(at: Spot(t, 0), speed: Spot((any() - 0.5) * 0.10, (0.55 + m.bars[band] * 0.75) * (0.7 + any() * 0.4)), life: 1, hue: 0.95 + t * 0.6))
            }
        }
        for i in sparks.indices {
            sparks[i].at += sparks[i].speed * dt
            sparks[i].speed.y -= 0.75 * dt
            sparks[i].life -= dt * 0.45
        }
        sparks.removeAll { $0.life <= 0 || $0.at.y < -0.02 }
        for s in sparks {
            let at = Spot(s.at.x * w, h - s.at.y * h)
            let tail = at + Spot(-s.speed.x * w, s.speed.y * h) * 0.035
            brush.line(tail, at, 2.2, hue(s.hue + time * 0.02, s.life))
            brush.dot(at, 1.8, white * s.life, sides: 10)
        }
    }

    private func mountains(_ w: Float, _ h: Float) {
        let rows = 34, ground = Ink(5 / 255, 6 / 255, 12 / 255, 1)
        for k in stride(from: rows - 1, through: 0, by: -1) {
            // гряды плывут вдаль, новая вырастает впереди, последняя тает
            let age = Float(k) + since / Self.beat, near = max(1 - age / Float(rows), 0), rise = min(age, 1)
            let bars = k < past.count ? past[k] : [Float](repeating: 0, count: bandCount)
            let y = h * (0.24 + 0.70 * pow(near, 1.6)), half = w * (0.22 + 0.34 * near)
            let high = h * 0.30 * (0.35 + near * 0.65)
            let points = (0...80).map { i -> Spot in
                let x = Float(i) / 40 - 1
                let v = level(bars, abs(x)) * (1 - pow(abs(x), 3))
                return Spot(w / 2 + x * half, y - pow(max(v, 0), 1.4) * high * rise)
            }
            // передняя гряда закрывает заднюю
            for i in 1..<points.count {
                let (a, b) = (points[i - 1], points[i]), low = y + h * 0.05
                brush.quad([a, b, Spot(b.x, low), Spot(a.x, low)], [ground, ground, ground, ground])
            }
            brush.path(points, 1 + near, hue(0.52 + (1 - near) * 0.35 + time * 0.02, (0.25 + near * 0.75) * min(rise, Float(rows) - age)))
        }
    }
}

/// Наибольшая высота кадра, с которой справится этот Mac.
let bestHeight: Int = {
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var name = [CChar](repeating: 0, count: size + 1)
    sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
    return heightFor(String(cString: name))
}()

func heightFor(_ chip: String) -> Int {
    guard chip.hasPrefix("Apple M") else { return 1080 }
    // первый M1 без приставки
    return chip.dropFirst(7) == "1" ? 1440 : 2160
}
func heightName(_ h: Int) -> String { h == 2160 ? "4K" : "\(h)p" }
