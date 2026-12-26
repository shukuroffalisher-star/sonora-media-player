import Accelerate
import Foundation

let bandFrequencies: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
let rate = 48000.0

let presets: [(name: String, bands: [Double])] = [
    (L("Ровный"), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    (L("Рок"), [5, 4, 3, 1, -1, -1, 1, 3, 4, 5]),
    (L("Поп"), [-1, 0, 2, 3, 4, 3, 1, 0, -1, -1]),
    (L("Джаз"), [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
    (L("Классика"), [4, 3, 2, 1, 0, 0, 0, 2, 3, 4]),
    (L("Электроника"), [5, 5, 2, 0, -2, 1, 0, 2, 4, 5]),
    (L("Хип-хоп"), [6, 5, 2, 3, -1, -1, 1, 0, 2, 3]),
    (L("Голос"), [-4, -3, -1, 1, 3, 4, 4, 3, 1, -1]),
    (L("Больше баса"), [7, 6, 5, 3, 1, 0, 0, 0, 0, 0]),
    (L("Больше верхов"), [0, 0, 0, 0, 0, 1, 3, 5, 6, 7]),
]

/// Что сделать со звуком по пути к колонкам.
struct Tone: Equatable {
    var equalizer = Equalizer()
    /// Выравнивание и усиление, дБ.
    var level = 0.0
    var balance = 0.0
    var mono = false

    /// Общий уровень и полосы одним списком; выключенный эквалайзер ровный.
    var gains: [Float] {
        let e = equalizer
        return [Float((e.on ? e.pre : 0) + level)] + e.bands.map { e.on ? Float($0) : 0 }
    }
}

/// Десятиполосный эквалайзер. Ползунки доезжают плавно, чтобы не было щелчков.
final class Filter {
    private struct Biquad {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

        /// Колокол из «Audio EQ Cookbook».
        init(_ frequency: Float, _ gain: Float) {
            let amp = pow(10, gain / 40), w = 2 * Float.pi * frequency / Float(rate)
            let alpha = sin(w) / (2 * 1.41), a0 = 1 + alpha / amp
            (b0, b1, b2) = ((1 + alpha * amp) / a0, -2 * cos(w) / a0, (1 - alpha * amp) / a0)
            (a1, a2) = (-2 * cos(w) / a0, (1 - alpha / amp) / a0)
        }
    }

    private var now: [Float]?
    private var filters: [Biquad] = []
    private var memory = [SIMD4<Float>](repeating: .zero, count: 10) // два канала по две ячейки

    func reset() { memory = memory.map { _ in .zero } }

    /// Стерео вперемежку, на месте.
    func run(_ x: UnsafeMutablePointer<Float>, frames: Int, tone: Tone) {
        let target = tone.gains
        if now == nil { now = target; update() }
        let left = Float(min(1 - tone.balance, 1)), right = Float(min(1 + tone.balance, 1))
        var from = 0
        while from < frames {
            let to = min(from + 64, frames)
            if now! != target {
                for i in 0..<11 {
                    now![i] += (target[i] - now![i]) * 0.12
                    if abs(target[i] - now![i]) < 0.02 { now![i] = target[i] }
                }
                update()
            }
            block(x, from, to, left, right, tone.mono)
            from = to
        }
    }

    private func update() { filters = zip(bandFrequencies, now![1...]).map { Biquad($0, $1) } }

    private func block(_ x: UnsafeMutablePointer<Float>, _ from: Int, _ to: Int, _ left: Float, _ right: Float, _ mono: Bool) {
        if mono {
            for i in from..<to {
                let m = (x[2 * i] + x[2 * i + 1]) / 2
                (x[2 * i], x[2 * i + 1]) = (m, m)
            }
        }
        let gains = now!
        // ровный эквалайзер звук не трогает
        if gains.contains(where: { $0 != 0 }) {
            let volume = pow(10, gains[0] / 20)
            for i in 2 * from..<2 * to { x[i] *= volume }
            for band in 0..<10 where gains[band + 1] != 0 {
                let f = filters[band]
                var z = memory[band]
                for i in from..<to {
                    let l = x[2 * i], r = x[2 * i + 1]
                    let yl = f.b0 * l + z[0], yr = f.b0 * r + z[1]
                    z = SIMD4(f.b1 * l - f.a1 * yl + z[2], f.b1 * r - f.a1 * yr + z[3], f.b2 * l - f.a2 * yl, f.b2 * r - f.a2 * yr)
                    (x[2 * i], x[2 * i + 1]) = (yl, yr)
                }
                memory[band] = z
            }
            // громкие места мягко прижимаем, чтобы не хрипело
            let knee: Float = 0.85
            for i in 2 * from..<2 * to where abs(x[i]) > knee {
                let over = (abs(x[i]) - knee) / (1 - knee)
                x[i] = (x[i] < 0 ? -1 : 1) * (knee + (1 - knee) * tanh(over))
            }
        }
        if left != 1 || right != 1 {
            for i in from..<to {
                x[2 * i] *= left
                x[2 * i + 1] *= right
            }
        }
    }
}

let bandCount = 19

/// Помнит отданный звук вместе с его временем: спектр показывает то, что
/// слышно сейчас, а не то, что только приготовлено.
final class Tap {
    private let size = 1 << 17
    private var ring: [Float]
    private var head = 0
    /// Время сэмпла `head`.
    private var time = 0.0
    private let lock = NSLock()

    init() { ring = [Float](repeating: 0, count: size) }

    func push(_ x: UnsafePointer<Float>, frames: Int, at start: Double) {
        lock.lock()
        defer { lock.unlock() }
        for i in 0..<frames { ring[(head + i) & (size - 1)] = (x[2 * i] + x[2 * i + 1]) / 2 }
        head += frames
        time = start + Double(frames) / rate
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        head = 0
        for i in 0..<size { ring[i] = 0 }
    }

    func samples(at now: Double, count: Int = 2048) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let end = head - Int(max(0, min((time - now) * rate, 1e6)))
        return (0..<count).map { i in
            let k = end - count + i
            return k >= 0 && k < head && k > head - size ? ring[k & (size - 1)] : 0
        }
    }
}

private let fourier = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)!
private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 2048, isHalfWindow: false)

/// Уровни полос от 0 до 1, от низких частот к высоким.
func analyze(_ samples: [Float]) -> [Float] {
    let n = 2048
    let x = vDSP.multiply(samples, window)
    var re = [Float](repeating: 0, count: n / 2), im = re, power = re
    re.withUnsafeMutableBufferPointer { re in
        im.withUnsafeMutableBufferPointer { im in
            var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
            x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2)) }
            fourier.forward(input: split, output: &split)
            vDSP.absolute(split, result: &power)
        }
    }
    let low: Float = 50, high: Float = 16000
    let edge = { (b: Int) in Int(low * pow(high / low, Float(b) / Float(bandCount)) * Float(n) / Float(rate)) }
    return (0..<bandCount).map { b in
        let from = max(edge(b), 1), to = min(max(edge(b + 1), from + 1), n / 2)
        // vDSP отдаёт вдвое больше обычного
        let peak = power[from..<to].max()! / 2 * 4 / Float(n)
        // высокие частоты в музыке тише, поэтому немного поднимаем их
        let db = 20 * log10(max(peak, 1e-6)) + Float(b) * 0.9
        return min(max((db + 58) / 55, 0), 1)
    }
}

/// Столбики на экране: взлетают сразу, опадают плавно, пики держатся дольше.
struct Meter {
    var bars = [Float](repeating: 0, count: bandCount)
    var peaks = [Float](repeating: 0, count: bandCount)
    private var speed = [Float](repeating: 0, count: bandCount)

    mutating func update(_ levels: [Float]?, _ dt: Float) {
        for i in 0..<bandCount {
            bars[i] = max(levels?[i] ?? 0, bars[i] - 1.9 * dt)
            if bars[i] >= peaks[i] {
                (peaks[i], speed[i]) = (bars[i], 0)
            } else {
                speed[i] += 1.1 * dt
                peaks[i] = max(peaks[i] - speed[i] * dt, bars[i])
            }
        }
    }

    var still: Bool { peaks.allSatisfy { $0 <= 0 } }
    var energy: Float { bars.reduce(0, +) / Float(bandCount) }
}

/// Сводит уровни к `n` столбикам, в каждом остаётся максимум.
func resample(_ levels: [Float], _ n: Int) -> [Float] {
    if levels.isEmpty || n <= 0 { return [Float](repeating: 0, count: max(n, 0)) }
    return (0..<n).map { i in
        let from = i * levels.count / n, to = max((i + 1) * levels.count / n, from + 1)
        return levels[from..<to].max()!
    }
}

/// Средняя громкость звучащих мест, дБ.
func loudness(_ levels: [Float]) -> Double {
    let heard = levels.filter { $0 > 0.003 }
    return heard.isEmpty ? -16 : Double(10 * log10(heard.reduce(0) { $0 + $1 * $1 } / Float(heard.count)))
}

/// Поправка, с которой треки звучат одинаково громко.
func leveling(_ loudness: Double) -> Double { min(max(-16 - loudness, -12), 6) }
