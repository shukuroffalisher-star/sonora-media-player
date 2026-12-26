import AVFoundation
import CoreImage
import CSonora

/// Замок, который можно брать и в звуковом потоке.
final class Lock: @unchecked Sendable {
    private let raw = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    init() { raw.initialize(to: os_unfair_lock()) }
    deinit { raw.deallocate() }
    func callAsFunction<T>(_ body: () throws -> T) rethrows -> T {
        os_unfair_lock_lock(raw)
        defer { os_unfair_lock_unlock(raw) }
        return try body()
    }
}

/// Пакеты одной дорожки между чтением файла и декодером.
private final class Packets {
    struct Item {
        var packet: OpaquePointer?
        /// Номер перемотки: старые пакеты после неё не нужны.
        var serial: Int
        var time: Double
    }
    private var items: [Item] = []
    private var head = 0
    private(set) var bytes = 0

    var count: Int { items.count - head }
    /// Сколько секунд накоплено.
    var length: Double {
        guard count > 1 else { return 0 }
        let a = items[head].time, b = items[items.count - 1].time
        return a.isNaN || b.isNaN ? Double(count) * 0.02 : b - a
    }
    func push(_ i: Item) {
        items.append(i)
        if let p = i.packet { bytes += Int(sn_packet_size(p)) }
    }
    func pop() -> Item? {
        guard head < items.count else { return nil }
        let i = items[head]
        head += 1
        if let p = i.packet { bytes -= Int(sn_packet_size(p)) }
        if head > 256 {
            items.removeFirst(head)
            head = 0
        }
        return i
    }
    func clear() { while let i = pop() { sn_packet_free(i.packet) } }
    deinit { clear() }
}

struct Frame {
    var picture: CVPixelBuffer
    var time: Double
    var duration: Double
}


/// Один открытый файл: читает, декодирует и держит готовое наперёд.
///
/// Работают три потока: чтение, звук и видео. Звук забирает звуковая карта,
/// по ней идут часы; кадры отдаются системе заранее, и она показывает их вовремя.
final class Deck: @unchecked Sendable {
    let media: Media
    private let wake = NSCondition()
    // под `wake`
    private var audioIn = Packets(), videoIn = Packets()
    private var serial = 0
    private var wanted: Double?
    private var stopped = false
    private var readEnd = false
    private var hidden = false
    private var fresh = false // слой новый, кадры нужно показать заново

    // под `lock`, его берёт и звуковой поток
    private let lock = Lock()
    private var ring = [Float](repeating: 0, count: 2 * Deck.size)
    private static let size = 1 << 15 // 0,68 с
    private var readAt = 0, writeAt = 0
    private var ringSerial = 0
    private var base = 0.0
    private var audioEnd = false
    private var videoEnd = false
    private var lastFrame = 0.0
    private var pictureReady = false
    private var primed = false
    private var primeSince = 0.0
    private var broken = false
    private var song = ""

    let hasAudio: Bool
    let hasVideo: Bool
    private let looped: Bool
    private let remote: Bool

    /// Часы, по которым показывать кадры: время, скорость, идут ли.
    var clock: (() -> (time: Double, rate: Double))?
    private weak var layer: AVSampleBufferDisplayLayer?
    private var shown: [Frame] = []
    private(set) var dropped = 0

    /// Файл уже открыт. `looped`: крутить видео по кругу без звука.
    init(_ media: Media, sound: Int = 0, at: Double = 0, looped: Bool = false) throws {
        self.media = media
        self.looped = looped
        remote = isLink(media.path)
        var audio = false, video = false
        if !looped && !media.sounds.isEmpty {
            audio = sn_select(media.raw, SN_AUDIO, Int32(min(sound, media.sounds.count - 1))) >= 0
        }
        if media.shape != nil { video = sn_select(media.raw, SN_VIDEO, Int32(media.videoTrack)) >= 0 }
        if !audio && !video { throw Trouble(text: L("этот формат не поддерживается")) }
        (hasAudio, hasVideo) = (audio, video)
        audioEnd = !audio
        videoEnd = !video
        base = at
        primeSince = now()
        if at > 0 { wanted = at }
        for (name, work) in [("read", read), ("sound", sound_), ("video", video_)] {
            if name == "sound" && !audio || name == "video" && !video { continue }
            // поток держит деку, пока её не остановят
            let t = Thread { work() }
            t.name = "sonora.\(name)"
            t.qualityOfService = name == "read" ? .userInitiated : .userInteractive
            t.start()
        }
    }

    private func sound_() { soundLoop() }
    private func video_() { videoLoop() }

    func stop() {
        media.cancel()
        wake.lock()
        stopped = true
        wake.broadcast()
        wake.unlock()
    }

    // MARK: управление

    func seek(_ to: Double) {
        wake.lock()
        serial += 1
        wanted = max(to, 0)
        audioIn.clear()
        videoIn.clear()
        readEnd = false
        lock {
            ringSerial = serial
            (readAt, writeAt) = (0, 0)
            base = max(to, 0)
            audioEnd = !hasAudio
            videoEnd = !hasVideo
            pictureReady = false
            primed = false
            primeSince = now()
        }
        wake.broadcast()
        wake.unlock()
    }

    func show(on layer: AVSampleBufferDisplayLayer?) {
        wake.lock()
        self.layer = layer
        fresh = true
        wake.broadcast()
        wake.unlock()
    }

    /// Окно не видно: кадры не готовим, но пакеты храним с последнего опорного.
    func hide(_ on: Bool) {
        wake.lock()
        hidden = on
        wake.broadcast()
        wake.unlock()
    }

    /// Время последнего кадра, отданного экрану. Стоит на месте, значит картинка застряла.
    var latest: Double { wake.lock(); defer { wake.unlock() }; return shown.last?.time ?? -1 }

    /// Кадр, который сейчас на экране.
    func picture(at time: Double) -> CVPixelBuffer? {
        wake.lock()
        defer { wake.unlock() }
        return (shown.last { $0.time <= time + 0.005 } ?? shown.first)?.picture
    }

    var position: Double { lock { base + Double(readAt) / rate } }
    var finished: Bool { lock { done } }
    var waiting: Bool { lock { !primed && !done } }
    /// Связь оборвалась раньше конца.
    var failed: Bool { lock { broken && done } }
    /// Что сейчас передаёт радио.
    var radio: String { lock { song } }

    private var done: Bool {
        audioEnd && readAt == writeAt && videoEnd && (!hasVideo || base + Double(readAt) / rate >= lastFrame - 0.001)
    }

    /// Забирает звук. Возвращает, сколько кадров отдано и с какого времени.
    /// Меньше просьбы значит: ждём диск или сеть, или файл кончился.
    func pull(_ out: UnsafeMutablePointer<Float>, _ frames: Int) -> (count: Int, time: Double) {
        lock {
            let time = base + Double(readAt) / rate
            let have = writeAt - readAt
            if !primed {
                let enough = audioEnd || have >= (remote ? 24000 : 4800)
                let patience = now() - primeSince > 2
                guard enough && (pictureReady || !hasVideo || videoEnd || patience) else { return (0, time) }
                primed = true
            }
            var n = min(have, frames)
            for i in 0..<n {
                let k = ((readAt + i) & (Self.size - 1)) * 2
                out[2 * i] = ring[k]
                out[2 * i + 1] = ring[k + 1]
            }
            readAt += n
            if n < frames {
                if audioEnd {
                    // звук короче картинки или его нет: часы идут по тишине
                    if hasVideo && !done {
                        for i in 2 * n..<2 * frames { out[i] = 0 }
                        base += Double(frames - n) / rate
                        n = frames
                    }
                } else {
                    primed = false
                    primeSince = now()
                }
            }
            return (n, time)
        }
    }

    // MARK: чтение

    private func read() {
        var asked = 0.0
        while true {
            wake.lock()
            while !stopped && wanted == nil && (readEnd || full) { wake.wait() }
            if stopped { return wake.unlock() }
            let serial = self.serial
            let target = wanted
            wanted = nil
            wake.unlock()

            if let target { sn_seek(media.raw, target) }
            var p: OpaquePointer?
            var kind = sn_read(media.raw, &p)
            if kind == SN_END && looped {
                // по кругу: дальше то же видео, время продолжает расти в декодере
                sn_seek(media.raw, 0)
                kind = SN_END
            }
            if remote && now() - asked > 1 {
                asked = now()
                let title = media.tag("StreamTitle")
                lock { song = title }
            }
            let time = p.map { sn_packet_time(media.raw, $0) } ?? .nan

            wake.lock()
            if serial != self.serial || stopped {
                sn_packet_free(p)
            } else if kind == Int32(SN_AUDIO.rawValue) {
                audioIn.push(.init(packet: p, serial: serial, time: time))
            } else if kind == Int32(SN_VIDEO.rawValue) {
                videoIn.push(.init(packet: p, serial: serial, time: time))
            } else {
                if kind == SN_FAIL { lock { broken = true } }
                // пустой пакет говорит декодеру отдать остаток
                if hasAudio { audioIn.push(.init(packet: nil, serial: serial, time: .nan)) }
                if hasVideo { videoIn.push(.init(packet: nil, serial: serial, time: .nan)) }
                if !looped { readEnd = true }
            }
            wake.broadcast()
            wake.unlock()
        }
    }

    private var full: Bool {
        if audioIn.bytes + videoIn.bytes > 96 << 20 { return true }
        let ahead = remote ? 8.0 : 1.5
        // круг короче запаса: хватит и по числу пакетов
        return (!hasAudio || audioIn.length > ahead || audioIn.count > 4000) && (!hasVideo || videoIn.length > ahead || videoIn.count > 240)
    }

    // MARK: звук

    private func soundLoop() {
        var buffer = [Float](repeating: 0, count: 2 * 8192)
        var serial = 0
        var target = lock { base }
        var expect = Double.nan // время следующего сэмпла
        while true {
            wake.lock()
            while !stopped && audioIn.count == 0 { wake.wait() }
            if stopped { return wake.unlock() }
            let item = audioIn.pop()!
            wake.broadcast()
            wake.unlock()
            if item.serial != serial {
                serial = item.serial
                sn_flush(media.raw, SN_AUDIO)
                expect = .nan
                target = lock { base }
            }
            var sent = sn_send(media.raw, SN_AUDIO, item.packet)
            while true {
                var time = 0.0
                let n = Int(sn_audio(media.raw, &buffer, 8192, &time))
                if n <= 0 {
                    if n == 0 { continue }
                    if sent == SN_MORE && n == SN_MORE { sent = sn_send(media.raw, SN_AUDIO, item.packet); continue }
                    break
                }
                var from = 0
                if expect.isNaN {
                    // первый звук после перемотки: лишнее до нужного места отбрасываем
                    let start = time.isNaN ? target : time
                    if start < target - 0.0005 && target > 0 {
                        from = min(n, Int(((target - start) * rate).rounded()))
                        if from == n { continue }
                    } else if start > target + 0.02 {
                        if hasVideo && start - target < 30 {
                            silence(Int((start - target) * rate), serial)
                        } else {
                            lock { if ringSerial == serial { base = start } }
                        }
                    }
                    expect = start + Double(from) / rate
                } else if hasVideo && !time.isNaN && abs(time - expect) > 0.06 {
                    // дыра или нахлёст в записи: иначе губы разойдутся со звуком
                    let gap = time - expect
                    if gap > 0 && gap < 30 {
                        silence(Int(gap * rate), serial)
                        expect = time
                    } else if gap < 0 && gap > -2 {
                        from = min(n, Int(-gap * rate))
                    } else {
                        expect = time
                    }
                }
                expect += Double(n - from) / rate
                _ = buffer.withUnsafeBufferPointer { write($0.baseAddress! + 2 * from, n - from, serial) }
            }
            if item.packet == nil { lock { if ringSerial == serial { audioEnd = true } } }
            sn_packet_free(item.packet)
        }
    }

    private func silence(_ frames: Int, _ serial: Int) {
        let quiet = [Float](repeating: 0, count: 2 * 4096)
        var left = frames
        while left > 0 && write(quiet, min(left, 4096), serial) { left -= 4096 }
    }

    @discardableResult
    private func write(_ x: UnsafePointer<Float>, _ frames: Int, _ serial: Int) -> Bool {
        var done = 0
        while done < frames {
            let n = lock { () -> Int in
                if ringSerial != serial { return -1 }
                let n = min(frames - done, Self.size - (writeAt - readAt))
                for i in 0..<n {
                    let k = ((writeAt + i) & (Self.size - 1)) * 2
                    ring[k] = x[2 * (done + i)]
                    ring[k + 1] = x[2 * (done + i) + 1]
                }
                writeAt += n
                return n
            }
            if n < 0 { return false }
            done += n
            if done < frames {
                wake.lock()
                let quit = stopped
                wake.unlock()
                if quit { return false }
                usleep(8000)
            }
        }
        return true
    }

    // MARK: видео

    private func videoLoop() {
        var serial = -1
        var target = 0.0
        var kept: [Packets.Item] = [] // пока окно не видно
        var keptBytes = 0
        var pending: [Packets.Item] = []
        var wasHidden = false
        var queue: [Frame] = []
        var first = true
        var loop = 0.0, last = 0.0 // сдвиг времени на новом круге
        var ended = false
        var lastShown = -1.0
        var painter = Paint()
        var beat = Beat()
        var bound: AVSampleBufferDisplayLayer?

        while true {
            wake.lock()
            if stopped {
                wake.unlock()
                break
            }
            let layer = self.layer
            if fresh {
                fresh = false
                if bound !== layer { first = true }
            }
            if self.serial != serial {
                serial = self.serial
                pending.removeAll()
                kept.forEach { sn_packet_free($0.packet) }
                (kept, keptBytes, queue, shown) = ([], 0, [], [])
                (ended, loop, last, lastShown) = (false, 0, 0, -1)
                target = lock { base }
                first = true
                wake.unlock()
                sn_flush(media.raw, SN_VIDEO)
                sn_hurry(media.raw, false)
                layer?.flush()
                beat.reset()
                continue
            }
            if hidden != wasHidden {
                wasHidden = hidden
                if !hidden {
                    // вернулись: быстро догоняем с последнего опорного кадра
                    pending = kept
                    (kept, keptBytes) = ([], 0)
                    queue = []
                    first = true
                    wake.unlock()
                    sn_flush(media.raw, SN_VIDEO)
                    layer?.flush()
                    continue
                }
            }
            let hidden = self.hidden
            wake.unlock()

            let (time, speed) = clock?() ?? (0, 0)
            if let layer {
                if bound !== layer {
                    bound = layer
                    beat = Beat()
                    // в очереди слоя могли остаться кадры прежнего файла: новые встали бы за ними
                    layer.flush()
                    layer.controlTimebase = beat.timebase
                }
                beat.follow(time, speed)
            }

            // готовые кадры отдаём системе немного заранее
            if let layer, !hidden {
                if layer.status == .failed { layer.flush() }
                while let f = queue.first, layer.isReadyForMoreMediaData, first || f.time < time + 0.35 * max(speed, 1) {
                    queue.removeFirst()
                    // при ускорении экран не успеет показать все кадры
                    if !first && speed > 1.2 && f.time > lastShown && (f.time - lastShown) / speed < 0.012 { continue }
                    if let sample = sample(f, now: first) {
                        // слой уже могли отдать другому файлу
                        wake.lock()
                        let mine = self.layer === layer && !stopped
                        if mine { layer.enqueue(sample) }
                        wake.unlock()
                        if !mine { break }
                        lastShown = f.time
                    }
                    wake.lock()
                    shown.append(f)
                    let old = shown.lastIndex { $0.time <= time } ?? 0
                    if old > 0 { shown.removeFirst(old) }
                    wake.unlock()
                    if first {
                        first = false
                        lock { if ringSerial == serial { pictureReady = true } }
                    }
                }
            } else if layer == nil {
                lock { if ringSerial == serial { pictureReady = true } }
            }

            let room = queue.count < (media.shape!.size.width > 2000 ? 5 : 8)
            if !room && !hidden {
                usleep(3000)
                continue
            }
            var item = pending.isEmpty ? nil : pending.removeFirst()
            if item == nil {
                wake.lock()
                if videoIn.count == 0 {
                    // короткий сон, чтобы часы слоя не отставали от звука
                    wake.wait(until: Date(timeIntervalSinceNow: hidden || ended ? 0.05 : 0.004))
                }
                if self.serial == serial { item = videoIn.pop() }
                if item != nil { wake.broadcast() }
                wake.unlock()
            }
            guard let item else { continue }

            if hidden {
                if let p = item.packet {
                    if sn_packet_key(p) || keptBytes > 200 << 20 {
                        kept.forEach { sn_packet_free($0.packet) }
                        (kept, keptBytes) = ([], 0)
                    }
                    keptBytes += Int(sn_packet_size(p))
                } else if !looped {
                    lock { if ringSerial == serial { (videoEnd, lastFrame) = (true, media.duration) } }
                }
                kept.append(item)
                // не забегать далеко вперёд звука
                while true {
                    let ahead = item.time.isNaN ? 0 : item.time + loop - (clock?().time ?? 0)
                    wake.lock()
                    let go = stopped || !self.hidden || self.serial != serial || ahead < 1
                    if !go { wake.wait(until: Date(timeIntervalSinceNow: 0.1)) }
                    wake.unlock()
                    if go { break }
                }
                continue
            }

            var sent = sn_send(media.raw, SN_VIDEO, item.packet)
            decode: while true {
                var t = 0.0, d = 0.0, status: Int32 = 0
                // опоздавшие кадры не готовим, только раскодируем
                let late = first ? target : max(target, (clock?().time ?? 0) - 0.08)
                let buffer = sn_video(media.raw, late - loop, &t, &d, &status)
                switch status {
                case 0:
                    let f = Frame(picture: painter.apply(buffer!), time: t + loop, duration: d)
                    queue.append(f)
                    last = max(last, f.time + d)
                    sn_hurry(media.raw, false)
                case SN_SKIP:
                    last = max(last, t + loop + d)
                    if !first {
                        dropped += 1
                        sn_hurry(media.raw, (clock?().time ?? 0) - t - loop > 0.4)
                    }
                case SN_MORE:
                    if sent == SN_MORE { sent = sn_send(media.raw, SN_VIDEO, item.packet) } else { break decode }
                case SN_END:
                    break decode
                default:
                    if sent != SN_MORE { break decode }
                    sent = sn_send(media.raw, SN_VIDEO, item.packet)
                }
            }
            if item.packet == nil {
                if looped {
                    sn_flush(media.raw, SN_VIDEO)
                    if last > loop { loop = last } else { usleep(50000) }
                } else {
                    ended = true
                    // перемотали в самый конец: показать всё равно что-то надо
                    lock { if ringSerial == serial { (videoEnd, lastFrame, pictureReady) = (true, last, true) } }
                }
            }
            sn_packet_free(item.packet)
        }
        (kept + pending).forEach { sn_packet_free($0.packet) }
        wake.lock()
        shown = []
        wake.unlock()
    }

    private func sample(_ f: Frame, now: Bool) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: f.picture, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: f.duration, preferredTimescale: 90000),
            presentationTimeStamp: CMTime(seconds: f.time, preferredTimescale: 90000),
            decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: f.picture, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &out)
        if now, let out, let list = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true) {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return out
    }
}

func now() -> Double { CACurrentMediaTime() }

/// Часы слоя: идут сами и мягко подстраиваются под звук.
private struct Beat {
    let timebase: CMTimebase
    private var speed = -1.0
    private var drift = 0.0
    private var tuned = 0.0

    init() {
        var t: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &t)
        timebase = t!
    }

    mutating func reset() { speed = -1 }

    mutating func follow(_ time: Double, _ rate: Double) {
        let diff = time - CMTimebaseGetTime(timebase).seconds
        if rate != speed || abs(diff) > 0.08 {
            CMTimebaseSetRateAndAnchorTime(timebase, rate: rate, anchorTime: CMTime(seconds: time, preferredTimescale: 90000), immediateSourceTime: CMClockGetTime(CMClockGetHostTimeClock()))
            (speed, drift, tuned) = (rate, 0, now())
            return
        }
        if rate == 0 { return }
        drift += (diff - drift) * 0.01
        if now() - tuned > 1 {
            tuned = now()
            // меньше 4 мс глазом и ухом не заметить, не трогаем
            let fix = abs(drift) < 0.004 ? 0 : min(max(drift * 0.4, -0.01), 0.01)
            CMTimebaseSetRate(timebase, rate: rate * (1 + fix))
        }
    }
}

/// Яркость, контраст, насыщенность и гамма. Без них кадр не трогаем.
struct Paint {
    private static let lock = NSLock()
    private static var value = [0.0, 1.0, 1.0, 1.0]
    static var settings: [Double] {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero

    mutating func apply(_ b: CVPixelBuffer) -> CVPixelBuffer {
        let s = Self.settings
        if s == [0, 1, 1, 1] { return b }
        let new = CGSize(width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b))
        if pool == nil || new != size {
            size = new
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferWidthKey: new.width, kCVPixelBufferHeightKey: new.height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:],
            ] as CFDictionary, &pool)
        }
        var out: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == 0, let out else { return b }
        let image = CIImage(cvPixelBuffer: b)
            .applyingFilter("CIColorControls", parameters: ["inputBrightness": s[0], "inputContrast": s[1], "inputSaturation": s[2]])
            .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / s[3]])
        Self.context.render(image, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return out
    }

    static func image(_ b: CVPixelBuffer) -> CGImage? {
        let i = CIImage(cvPixelBuffer: b)
        return context.createCGImage(i, from: i.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

/// Кадры для полосы перемотки: файл открыт один раз, просьбы идут по очереди.
final class Stills: @unchecked Sendable {
    private let queue = DispatchQueue(label: "sonora.stills", qos: .utility)
    private let media: Media, side: CGFloat
    private var ready: Bool?

    init(_ path: String, side: CGFloat = 256) { (media, self.side) = (Media(path), side) }
    deinit { media.cancel() }

    func ask(_ time: Double, _ done: @escaping (CGImage?) -> Void) {
        queue.async { [self] in
            let image = still(time)
            DispatchQueue.main.async { done(image) }
        }
    }

    private func still(_ time: Double) -> CGImage? {
        if ready == nil {
            ready = (try? media.open()) != nil && media.shape != nil && sn_select(media.raw, SN_VIDEO, Int32(media.videoTrack)) >= 0
        }
        guard ready == true, let shape = media.shape else { return nil }
        sn_flush(media.raw, SN_VIDEO)
        sn_seek(media.raw, time)
        // достаточно ближайшего опорного кадра
        for _ in 0..<400 {
            var t = 0.0, d = 0.0, status: Int32 = 0
            if let b = sn_video(media.raw, -1e9, &t, &d, &status) {
                let i = CIImage(cvPixelBuffer: b)
                let s = shape.size, scale = side / max(s.width, s.height)
                let small = i.transformed(by: CGAffineTransform(scaleX: s.width * scale / i.extent.width, y: s.height * scale / i.extent.height))
                    .transformed(by: CGAffineTransform(rotationAngle: -shape.turn * .pi / 180))
                return Self.context.createCGImage(small, from: small.extent)
            }
            guard status == SN_MORE else { return nil }
            var p: OpaquePointer?
            let kind = sn_read(media.raw, &p)
            _ = sn_send(media.raw, SN_VIDEO, p)
            sn_packet_free(p)
            if kind < 0 && p == nil && status == SN_END { return nil }
        }
        return nil
    }
    private static let context = CIContext()
}
