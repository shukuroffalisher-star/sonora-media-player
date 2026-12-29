import AVFoundation
import CSonora
import CoreAudio

/// Звук: микширование, эквалайзер, скорость, устройство. И текущая дека.
final class Engine {
    /// Общее с потоком звуковой карты.
    private final class Core: @unchecked Sendable {
        let lock = Lock()
        var deck: Deck?
        var next: Deck?
        var playing = false
        var volume: Float = 0.8
        var tone = Tone()
        var switched = 0
        var speed = 1.0
        /// Сколько звук идёт от нас до уха.
        var latency = 0.0
        private var gain: Float = 0
        private var level: Float = 0
        private let filter = Filter()
        let tap = Tap()
        // часы: где был звук и когда его забрали
        private var mark = 0.0, stamp = 0.0, moving = false, best = -1.0

        /// Зовёт звуковая карта. Нельзя ждать и просить память.
        func render(_ out: UnsafeMutablePointer<Float>, _ frames: Int) {
            lock {
                var filled = 0
                var start = 0.0
                if let deck, playing || gain > 0 {
                    let (n, time) = deck.pull(out, frames)
                    (filled, start) = (n, time)
                    if n < frames, let next, deck.finished {
                        // следующий трек встык
                        self.deck = next
                        self.next = nil
                        switched += 1
                        best = -1
                        let (m, t) = next.pull(out + 2 * n, frames - n)
                        filled += m
                        start = t - Double(n) / rate
                        deck.stop()
                    }
                    (mark, stamp, moving) = (start, now(), filled == frames)
                }
                for i in 2 * filled..<2 * frames { out[i] = 0 }
                if filled > 0 {
                    filter.run(out, frames: frames, tone: tone)
                    tap.push(out, frames: frames, at: start)
                }
                // громкость и пауза меняются за один блок, без щелчка
                let to: Float = playing ? 1 : 0
                let from = gain * level, end = to * volume
                if from != 1 || end != 1 {
                    let step = (end - from) / Float(frames)
                    for i in 0..<frames {
                        let g = from + step * Float(i + 1)
                        out[2 * i] *= g
                        out[2 * i + 1] *= g
                    }
                }
                (gain, level) = (to, volume)
                if !playing { moving = false }
            }
        }

        func position(raw: Bool = false) -> Double {
            lock {
                guard let deck else { return 0 }
                let late = latency * speed
                guard moving && playing else { return raw || best < 0 ? max(deck.position - (playing ? late : 0), 0) : best }
                let t = max(0, mark + min(now() - stamp, 0.25) * speed - late)
                if raw { return t }
                best = max(best, t)
                return best
            }
        }

        func jump() {
            lock {
                (moving, best) = (false, -1)
                tap.clear()
                filter.reset()
            }
        }
    }

    private let core = Core()
    private let audio = AVAudioEngine()
    private let pitch = AVAudioUnitTimePitch()
    private var source: AVAudioSourceNode!
    private var fallback: DispatchSourceTimer?
    private var idle: Timer?
    private var natureNode: AVAudioPlayerNode?
    private var naturePath: String?
    private let calm = CalmSource()
    private var calmNode: AVAudioSourceNode?
    private(set) var calming = false
    /// Приветствие: голос и тихий хор под ним.
    private var hallNodes: [AVAudioNode] = [], hallTimer: Timer?
    private var hallVoice: AVAudioPlayerNode? { hallNodes.first as? AVAudioPlayerNode }
    private let pad = CalmSource()
    private var watcher: NSObjectProtocol?
    var trouble: ((String) -> Void)?

    private(set) var deck: Deck?
    private(set) var prepared: Deck?
    private var switched = 0
    private(set) var path = ""
    private(set) var track = 0
    var tap: Tap { core.tap }

    init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let core = core
        var mixed = [Float](repeating: 0, count: 2 * 8192)
        source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let list = UnsafeMutableAudioBufferListPointer(list)
            let n = min(Int(frames), 8192)
            mixed.withUnsafeMutableBufferPointer { m in
                core.render(m.baseAddress!, n)
                for c in 0..<min(list.count, 2) {
                    guard let out = list[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    for i in 0..<n { out[i] = m[2 * i + c] }
                }
            }
            return noErr
        }
        audio.attach(source)
        audio.attach(pitch)
        audio.connect(source, to: pitch, format: format)
        audio.connect(pitch, to: audio.mainMixerNode, format: format)
        pitch.bypass = true
        watcher = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: .main) { [weak self] _ in
            // наушники вынули или подключили
            guard let self else { return }
            if core.playing || calming || natureNode?.isPlaying == true || !hallNodes.isEmpty { run() }
        }
    }

    // MARK: устройство

    private static func property<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: UnsafeMutablePointer<T>) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, value) == noErr
    }

    /// Устройства, на которые можно выводить звук.
    static func devices() -> [(id: AudioObjectID, name: String)] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var out = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            AudioObjectGetPropertyDataSize(id, &out, 0, nil, &size)
            var name: Unmanaged<CFString>?
            guard size > 0, property(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name), let name else { return nil }
            let text = name.takeRetainedValue() as String
            return text.hasPrefix("CADefaultDevice") ? nil : (id, text)
        }
    }

    /// `nil`: как в macOS.
    func use(device name: String?) -> Bool {
        var id = AudioObjectID(0)
        if let name {
            guard let d = Self.devices().first(where: { $0.name == name }) else { return false }
            id = d.id
        } else if !Self.property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &id) {
            return false
        }
        let was = audio.isRunning
        audio.stop()
        guard let unit = audio.outputNode.audioUnit else { return false }
        let ok = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, 4) == noErr
        if was || core.playing { run() }
        return ok
    }

    private func run() {
        idle?.invalidate()
        if !audio.isRunning {
            audio.connect(audio.mainMixerNode, to: audio.outputNode, format: nil)
            audio.prepare()
            do {
                try audio.start()
                fallback?.cancel()
                fallback = nil
            } catch {
                trouble?(L("Нет звукового устройства"))
                silentClock()
                return
            }
            if natureNode != nil { natureNode?.play() }
            hallVoice?.play()
        }
        measure()
    }

    private func measure() {
        let out = audio.outputNode
        var buffer: UInt32 = 512
        if let unit = out.audioUnit {
            var size = UInt32(4)
            AudioUnitGetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &buffer, &size)
        }
        let hz = max(out.outputFormat(forBus: 0).sampleRate, 8000)
        let late = out.presentationLatency + Double(buffer) / hz + (pitch.bypass ? 0 : pitch.auAudioUnit.latency)
        core.lock { core.latency = min(late, 1) }
    }

    /// Без звуковой карты видео всё равно должно идти.
    private func silentClock() {
        guard fallback == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "sonora.silent", qos: .userInteractive))
        var last = now(), buffer = [Float](repeating: 0, count: 2 * 8192)
        timer.schedule(deadline: .now(), repeating: .milliseconds(10))
        timer.setEventHandler { [core] in
            let n = min(Int((now() - last) * rate * core.speed), 8192)
            last = now()
            if n > 0 { core.render(&buffer, n) }
        }
        timer.resume()
        fallback = timer
    }

    /// Когда всё молчит, звуковую карту отпускаем: она тратит батарею.
    private func rest() {
        idle?.invalidate()
        idle = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            guard let self, !core.playing, !calming, natureNode == nil, hallNodes.isEmpty else { return }
            audio.pause()
            fallback?.cancel()
            fallback = nil
        }
    }

    // MARK: воспроизведение

    func load(_ deck: Deck, path: String, track: Int, paused: Bool) {
        stop()
        (self.deck, self.path, self.track) = (deck, path, track)
        deck.clock = clock(deck)
        core.lock {
            core.deck = deck
            core.playing = !paused
        }
        core.jump()
        if !paused { run() }
    }

    private func clock(_ deck: Deck) -> () -> (time: Double, rate: Double) {
        { [core, weak deck] in
            let (mine, going, speed) = core.lock { (core.deck === deck, core.playing, core.speed) }
            guard mine, let deck else { return (deck?.position ?? 0, 0) }
            let wait = deck.waiting
            return (core.position(raw: true), going && !wait ? speed : 0)
        }
    }

    func prepare(_ deck: Deck) {
        forget()
        prepared = deck
        deck.clock = clock(deck)
        core.lock { core.next = deck }
    }

    func forget() {
        core.lock { core.next = nil }
        if core.deck !== prepared { prepared?.stop() }
        prepared = nil
    }

    /// Подготовленный трек уже заиграл?
    func movedOn() -> Bool {
        let n = core.lock { core.switched }
        if n == switched { return false }
        switched = n
        deck = prepared
        path = deck?.media.path ?? ""
        track = 0
        prepared = nil
        return true
    }

    func stop() {
        forget()
        // встык мог только что заиграть следующий, а мы об этом ещё не знаем
        let last = core.lock { () -> Deck? in
            defer { (core.deck, core.playing) = (nil, false) }
            return core.deck
        }
        if last !== deck { last?.stop() }
        core.jump()
        deck?.stop()
        deck = nil
        switched = core.lock { core.switched }
        rest()
    }

    var playing: Bool {
        get { deck != nil && core.lock { core.playing } }
        set {
            core.lock { core.playing = newValue }
            if newValue { run() } else { rest() }
        }
    }

    var finished: Bool { deck?.finished ?? false }
    var position: Double { core.position() }

    func seek(_ to: Double) {
        guard let deck else { return }
        // карта не должна забрать старый звук под новым временем
        core.lock { deck.seek(to) }
        core.jump()
    }

    var volume: Double {
        get { Double(core.lock { core.volume }) }
        set { core.lock { core.volume = Float(newValue) } }
    }
    var tone: Tone {
        get { core.lock { core.tone } }
        set { core.lock { core.tone = newValue } }
    }
    /// Меняет скорость, не меняя высоту голоса.
    var speed: Double {
        get { core.lock { core.speed } }
        set {
            pitch.rate = Float(newValue)
            pitch.bypass = newValue == 1
            core.lock { core.speed = newValue }
            measure()
        }
    }

    // MARK: фоновые звуки

    /// `nil` плавно выключает: звук затихает раньше, чем отпустится звуковая карта.
    func calm(_ mix: CalmMix?) {
        calm.set(mix)
        calming = mix != nil
        guard calming else {
            if !core.playing { rest() }
            return
        }
        if calmNode == nil {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, source = calm
            let mixed = UnsafeMutablePointer<Float>.allocate(capacity: 2 * 8192) // живёт столько же, сколько программа
            mixed.initialize(repeating: 0, count: 2 * 8192)
            let node = AVAudioSourceNode(format: format) { _, _, frames, list in
                let list = UnsafeMutableAudioBufferListPointer(list), n = min(Int(frames), 8192)
                calm_render(source.calm, mixed, Int32(n))
                for c in 0..<min(list.count, 2) {
                    guard let out = list[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    for i in 0..<n { out[i] = mixed[2 * i + c] }
                }
                return noErr
            }
            audio.attach(node)
            audio.connect(node, to: audio.mainMixerNode, format: format)
            calmNode = node
        }
        run()
    }

    // MARK: приветствие

    /// Ставит голос в большой зал: чуть ниже, с далёким эхом и хором, если больше ничего не играет.
    func hall(_ volume: Double) {
        leaveHall(after: 0)
        let voice = AVAudioPlayerNode(), low = AVAudioUnitTimePitch(), echo = AVAudioUnitDelay(), room = AVAudioUnitReverb()
        // эхо не умеет менять частоту и число каналов, это делает микшер перед ним
        let wide = AVAudioMixerNode()
        let one = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!, two = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        low.pitch = -180
        low.rate = 0.94
        (echo.delayTime, echo.feedback, echo.wetDryMix, echo.lowPassCutoff) = (0.42, 28, 14, 2600)
        room.loadFactoryPreset(.cathedral)
        room.wetDryMix = 38
        hallNodes = [voice, low, wide, echo, room]
        hallNodes.forEach(audio.attach)
        audio.connect(voice, to: low, format: one)
        audio.connect(low, to: wide, format: one)
        audio.connect(wide, to: echo, format: two)
        audio.connect(echo, to: room, format: two)
        audio.connect(room, to: audio.mainMixerNode, format: two)
        voice.volume = Float(volume)
        if !core.playing && !calming {
            var mix = CalmMix()
            mix.volumes = calmNames.indices.map { [13: 0.5, 19: 0.6, 5: 0.4][$0] ?? 0 }
            mix.volume = volume * 0.5
            pad.set(mix)
            let source = pad, mixed = UnsafeMutablePointer<Float>.allocate(capacity: 2 * 8192)
            let node = AVAudioSourceNode(format: two) { _, _, frames, list in
                let list = UnsafeMutableAudioBufferListPointer(list), n = min(Int(frames), 8192)
                calm_render(source.calm, mixed, Int32(n))
                for c in 0..<min(list.count, 2) {
                    guard let out = list[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    for i in 0..<n { out[i] = mixed[2 * i + c] }
                }
                return noErr
            }
            audio.attach(node)
            audio.connect(node, to: audio.mainMixerNode, format: two)
            hallNodes.append(node)
        }
        run()
        if audio.isRunning { voice.play() }
    }
    func say(_ b: AVAudioPCMBuffer) {
        guard let v = hallVoice else { return }
        // голоса бывают с разной частотой
        let was = v.outputFormat(forBus: 0)
        if was.sampleRate != b.format.sampleRate {
            v.stop()
            audio.connect(v, to: hallNodes[1], format: b.format)
            audio.connect(hallNodes[1], to: hallNodes[2], format: b.format)
            if audio.isRunning { v.play() }
        }
        v.scheduleBuffer(b)
    }
    func say(pause: Double) {
        guard let v = hallVoice, pause > 0 else { return }
        let f = v.outputFormat(forBus: 0), n = AVAudioFrameCount(pause * f.sampleRate)
        guard let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n) else { return }
        b.frameLength = n
        for c in 0..<Int(f.channelCount) { b.floatChannelData?[c].update(repeating: 0, count: Int(n)) }
        v.scheduleBuffer(b)
    }
    /// Договорили: дать эху и хору растаять и убрать всё.
    func leaveHall(after seconds: Double) {
        hallTimer?.invalidate()
        guard let v = hallVoice else { return }
        if seconds > 0 {
            let f = v.outputFormat(forBus: 0)
            if let last = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 1) {
                last.frameLength = 1
                last.floatChannelData?[0][0] = 0
                v.scheduleBuffer(last, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.hallVoice === v else { return }
                        self.fade(seconds)
                    }
                }
            }
            return
        }
        if hallNodes.last is AVAudioSourceNode { pad.set(nil) }
        hallNodes.reversed().forEach(audio.detach)
        hallNodes = []
        if !core.playing && !calming { rest() }
    }
    private func fade(_ seconds: Double) {
        if hallNodes.last is AVAudioSourceNode { pad.set(nil) }
        hallTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.leaveHall(after: 0) }
    }

    // MARK: звуки природы

    /// Включает звуки природы по кругу; тишина их выключает.
    func nature(_ file: String?, _ volume: Double) {
        guard let file, volume > 0 else {
            if let n = natureNode {
                n.stop()
                audio.detach(n)
                (natureNode, naturePath) = (nil, nil)
                if !core.playing { rest() }
            }
            return
        }
        natureNode?.volume = Float(volume)
        if naturePath == file { return }
        nature(nil, 0)
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: file)),
              let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: buffer)) != nil, buffer.frameLength > 0 else { return }
        let node = AVAudioPlayerNode()
        audio.attach(node)
        audio.connect(node, to: audio.mainMixerNode, format: f.processingFormat)
        node.volume = Float(volume)
        node.scheduleBuffer(buffer, at: nil, options: .loops)
        (natureNode, naturePath) = (node, file)
        run()
        if audio.isRunning { node.play() }
    }
}
