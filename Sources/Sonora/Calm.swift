import AppKit
import AVFoundation
import CSonora

/// Фоновые звуки: дождь, прибой, космос, музыка. Играют сами по себе или вместе с треками.
struct CalmMix: Codable, Equatable {
    /// Набор, который человек сохранил сам.
    struct Own: Codable, Equatable {
        var name: String
        var volumes: [Double]
        var beat: Double
        var tone: Double
        var shape: [Double]
    }
    /// Громкость каждого звука в порядке `calmNames`.
    var volumes = calmSets[0].volumes
    var volume = 0.6
    /// Разница между ушами, Гц.
    var beat = calmSets[0].beat
    var tone = 432.0
    /// Звонкость, простор, темп и дыхание, от 0 до 1.
    var shape = calmShape
    var own: [Own] = []

    mutating func repair() {
        func hold(_ x: Double, _ from: Double, _ to: Double) -> Double { x.isFinite ? min(max(x, from), to) : from }
        // в прошлых версиях звуков было меньше: новые пока молчат
        func fit(_ v: [Double]) -> [Double] { v.isEmpty ? calmSets[0].volumes : (0..<calmNames.count).map { $0 < v.count ? hold(v[$0], 0, 1) : 0 } }
        func form(_ v: [Double]) -> [Double] { v.count == calmShape.count ? v.map { hold($0, 0, 1) } : calmShape }
        volumes = fit(volumes)
        volume = hold(volume, 0, 1)
        beat = hold(beat, 0.5, 40)
        tone = hold(tone, 60, 2000)
        shape = form(shape)
        own = own.prefix(50).map { Own(name: String($0.name.prefix(60)), volumes: fit($0.volumes), beat: hold($0.beat, 0.5, 40), tone: hold($0.tone, 60, 2000), shape: form($0.shape)) }
    }
}

let calmShape = [0.5, 0.5, 0.5, 0.0]
let calmNames = [
    L("Дождь"), L("Прибой"), L("Ветер"), L("Огонь"), L("Мягкий шум"), L("Тихая музыка"), L("Поющая чаша"), L("Ритм для наушников"),
    L("Далёкая гроза"), L("Ручей"), L("Листва"), L("Сверчки"), L("Капли в пещере"),
    L("Глубокий космос"), L("Гул корабля"), L("Солнечный ветер"), L("Звёздная пыль"), L("Пульсар"), L("Голоса планет"),
    L("Хор"), L("Колокольчики"), L("Белый шум"), L("Вентилятор"), L("Салон самолёта"), L("Ночной поезд"), L("Поющий лёд"),
]
/// Как звуки разложены в окне: номера из `calmNames`.
let calmGroups: [(name: String, sounds: [Int])] = [
    (L("Космос"), [13, 18, 25, 16, 15, 14, 17]),
    (L("Природа"), [0, 8, 1, 9, 2, 10, 11, 3, 12]),
    (L("Музыка"), [5, 19, 6, 20, 7]),
    (L("Ровные шумы"), [4, 21, 22, 23, 24]),
]
private func calmSet(_ name: String, _ v: [Int: Double], _ beat: Double) -> (name: String, volumes: [Double], beat: Double) {
    (name, calmNames.indices.map { v[$0] ?? 0 }, beat)
}
let calmSets: [(name: String, volumes: [Double], beat: Double)] = [
    calmSet(L("Сон"), [13: 0.55, 5: 0.6, 0: 0.35], 2.5),
    calmSet(L("Медитация"), [5: 0.6, 6: 0.55, 13: 0.4, 1: 0.35], 6),
    calmSet(L("Отдых"), [5: 0.6, 3: 0.55, 2: 0.35], 10),
    calmSet(L("Фокус"), [0: 0.45, 13: 0.45, 7: 0.3], 16),
    calmSet(L("Открытый космос"), [13: 0.75, 18: 0.5, 25: 0.4, 16: 0.35], 6),
    calmSet(L("Орбитальная станция"), [14: 0.5, 13: 0.55, 18: 0.35], 10),
    calmSet(L("Туманность"), [13: 0.6, 19: 0.55, 25: 0.45, 5: 0.4], 6),
    calmSet(L("Гроза за окном"), [0: 0.6, 8: 0.6, 5: 0.35], 2.5),
    calmSet(L("Летняя ночь"), [11: 0.4, 9: 0.4, 10: 0.3, 5: 0.4], 6),
    calmSet(L("Ночной берег"), [1: 0.65, 13: 0.4, 5: 0.35], 2.5),
    calmSet(L("Храм"), [19: 0.6, 6: 0.55, 13: 0.35], 6),
    calmSet(L("Ночной экспресс"), [24: 0.5, 5: 0.5, 0: 0.25], 2.5),
    calmSet(L("Перелёт"), [23: 0.45, 13: 0.5, 5: 0.3], 16),
]
let calmBeats: [(hz: Double, name: String)] = [(2.5, L("Сон, 2,5 Гц")), (6, L("Медитация, 6 Гц")), (10, L("Отдых, 10 Гц")), (16, L("Фокус, 16 Гц"))]
let calmTones: [Double] = [396, 417, 432, 440, 528, 639, 741, 852]

/// Настоящие записи из папки Sounds внутри программы. Читаются, когда звук понадобился, и остаются в памяти.
enum CalmRecords {
    static let files = [0: "rain", 1: "sea", 2: "wind", 3: "fire", 8: "thunder", 9: "stream", 10: "leaves", 11: "crickets", 18: "saturn", 25: "ice"]
    static let folder = Bundle.main.resourceURL?.appendingPathComponent("Sounds")
    private static var ready: [Int: AVAudioPCMBuffer] = [:]
    private static let queue = DispatchQueue(label: "calm.records", qos: .userInitiated)

    static func file(_ i: Int, in folder: URL?) -> URL? {
        guard let name = files[i], let f = folder?.appendingPathComponent(name + ".m4a"), FileManager.default.fileExists(atPath: f.path) else { return nil }
        return f
    }
    static func load(_ i: Int, in folder: URL?, _ done: @escaping (AVAudioPCMBuffer?) -> Void) {
        queue.async {
            if ready[i] == nil, let url = file(i, in: folder), let f = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
               f.processingFormat.sampleRate == 48000, f.processingFormat.channelCount == 2,
               let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil { ready[i] = b }
            let b = ready[i]
            DispatchQueue.main.async { done(b) }
        }
    }
}

/// Генератор звука из calm.c.
final class CalmSource {
    let calm = calm_new(UInt32.random(in: 1...UInt32.max))!
    private var mix: CalmMix?
    /// Записи, которые уже просили, и те, что ещё читаются с диска.
    private var asked: Set<Int> = [], waiting: Set<Int> = []
    private let folder: URL?
    init(records: URL? = CalmRecords.folder) { folder = records }
    deinit { calm_free(calm) }

    private func ask(_ i: Int) {
        guard asked.insert(i).inserted, CalmRecords.file(i, in: folder) != nil else { return }
        waiting.insert(i)
        CalmRecords.load(i, in: folder) { [weak self] b in
            guard let self else { return }
            waiting.remove(i)
            if let b, let p = b.int16ChannelData { calm_record(calm, Int32(i), p[0], Int32(b.frameLength)) }
            set(mix)
        }
    }

    /// `nil` плавно выключает.
    func set(_ mix: CalmMix?) {
        self.mix = mix
        for i in 0..<Int(CALM_COUNT) {
            let v = mix?.volumes[i] ?? 0
            if v > 0 { ask(i) }
            // пока запись читается, звук молчит, а не подменяется рассчитанным
            calm_volume(calm, Int32(i), waiting.contains(i) ? 0 : Float(v))
        }
        guard let mix else { return }
        calm_master(calm, Float(mix.volume))
        calm_beat(calm, Float(mix.beat))
        calm_tone(calm, Float(mix.tone))
        calm_shape(calm, Float(mix.shape[0]), Float(mix.shape[1]), Float(mix.shape[2]), Float(mix.shape[3]))
    }
}

final class CalmWindow: SideWindow {
    private let root = Flipped()
    private var scroll: NSScrollView?
    private var shown: Look?
    private var power: Push?
    private var sets: Pick?
    init(_ player: Player) {
        super.init(player, L("Фоновые звуки"), NSSize(width: 450, height: 620), least: NSSize(width: 430, height: 320))
        window.contentView = root
    }
    override func restyle() {
        super.restyle()
        if shown != look { build() }
    }
    override func show() {
        build()
        super.show()
    }
    /// Без перестройки: ползунок могут держать прямо сейчас.
    func refresh() {
        power?.title = player.calming ? L("Выключить звуки") : L("Включить звуки")
        sets?.selectItem(at: chosen ?? -1)
    }
    /// Номер набора: сначала готовые, потом свои.
    private var chosen: Int? {
        let m = player.state.calm
        return calmSets.firstIndex { $0.volumes == m.volumes && $0.beat == m.beat }
            ?? m.own.firstIndex { $0.volumes == m.volumes && $0.beat == m.beat }.map { $0 + calmSets.count }
    }

    private func change(again: Bool = false, _ edit: (inout CalmMix) -> Void) {
        edit(&player.state.calm)
        // тронули ползунок, значит хотят слышать
        player.set(calm: true)
        if again { build() }
    }
    private func pick(_ i: Int) {
        change(again: true) { m in
            if i < calmSets.count { return (m.volumes, m.beat) = (calmSets[i].volumes, calmSets[i].beat) }
            let o = m.own[i - calmSets.count]
            (m.volumes, m.beat, m.tone, m.shape) = (o.volumes, o.beat, o.tone, o.shape)
        }
    }
    /// От двух до четырёх звуков, которые хорошо ложатся вместе: основа и что-нибудь сверху.
    static func surprise() -> [Double] {
        var v = [Double](repeating: 0, count: calmNames.count)
        let base = [0, 1, 4, 9, 13, 14, 15, 24], top = [2, 5, 6, 8, 10, 11, 12, 16, 18, 19, 20, 25]
        v[base.randomElement()!] = .random(in: 0.5...0.75)
        for i in top.shuffled().prefix(.random(in: 1...3)) { v[i] = .random(in: 0.25...0.55) }
        return v
    }
    private func keep() {
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        a.messageText = L("Как назвать набор?")
        a.addButton(withTitle: L("Сохранить"))
        a.addButton(withTitle: L("Отмена"))
        a.accessoryView = f
        a.window.initialFirstResponder = f
        a.beginSheetModal(for: window) { [weak self] answer in
            let name = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, answer == .alertFirstButtonReturn, !name.isEmpty else { return }
            let m = player.state.calm
            player.state.calm.own.removeAll { $0.name == name }
            player.state.calm.own.append(.init(name: name, volumes: m.volumes, beat: m.beat, tone: m.tone, shape: m.shape))
            player.save()
            build()
        }
    }

    private func build() {
        let place = scroll?.contentView.bounds.origin
        root.subviews.forEach { $0.removeFromSuperview() }
        let l = look, p = Page(l), m = player.state.calm
        shown = l
        p.note(L("Звучат сами или вместе с вашей музыкой, сколько угодно и без стыков. Интернет не нужен."))
        let b = Push.make("", primary: true) { [unowned self] in player.set(calm: !player.calming) }
        power = b
        p.add(NSStackView(views: [b,
            Push.make(L("Удивить меня"), hint: L("Новое сочетание звуков")) { [unowned self] in change(again: true) { $0.volumes = Self.surprise() } },
            Push.make(L("Всё в ноль")) { [unowned self] in change(again: true) { $0.volumes = $0.volumes.map { _ in 0 } } }]))
        p.space(14)
        let c = Pick.make(calmSets.map(\.name) + m.own.map(\.name), nil) { [unowned self] i in pick(i) }
        sets = c
        var tools: [NSView] = [c, Push.make(L("Сохранить…"), hint: L("Запомнить это сочетание под своим именем")) { [unowned self] in keep() }]
        if let i = chosen, i >= calmSets.count {
            tools.append(Push.make(L("Удалить")) { [unowned self] in
                player.state.calm.own.remove(at: i - calmSets.count)
                player.save()
                build()
            })
        }
        p.row(L("Набор"), tools, left: 60)
        refresh()
        p.space(14)
        p.row(L("Общая громкость"), [Slide.make(m.volume, 0...1, width: 210, name: L("Общая громкость")) { [unowned self] v in change { $0.volume = v } }], left: 160)
        for g in calmGroups {
            p.space(18)
            p.title(g.name, 13)
            for i in g.sounds {
                p.row(calmNames[i], [Slide.make(m.volumes[i], 0...1, width: 210, name: calmNames[i]) { [unowned self] v in change { $0.volumes[i] = v } }], left: 160)
            }
        }
        p.space(18)
        p.title(L("Характер звука"), 13)
        for (i, (name, hint)) in [(L("Звонкость"), L("Влево глуше, вправо звонче")), (L("Простор"), L("Влево рядом с вами, вправо огромный зал")), (L("Темп"), L("Как часто падают капли, гремит гром и звенят колокольчики")), (L("Дыхание"), L("Звуки сами становятся то тише, то громче"))].enumerated() {
            let s = Slide.make(m.shape[i], 0...1, width: 210, name: name) { [unowned self] v in change { $0.shape[i] = v } }
            s.toolTip = hint
            p.row(name, [s], left: 160)
        }
        p.row(L("Ритм"), [Pick.make(calmBeats.map(\.name), calmBeats.firstIndex { $0.hz == m.beat }) { [unowned self] i in
            change(again: true) { $0.beat = calmBeats[i].hz }
        }], left: 160)
        p.row(L("Тон музыки и ритма"), [Pick.make(calmTones.map { L("\(Int($0)) Гц") }, calmTones.firstIndex(of: m.tone)) { [unowned self] i in
            change { $0.tone = calmTones[i] }
        }], left: 160)
        p.add(Push.make(L("Вернуть обычный характер")) { [unowned self] in change(again: true) { $0.shape = calmShape } })
        p.note(L("Ритм слышен только в наушниках: левому и правому уху достаются чуть разные тоны. Таймер сна в меню «…» выключает и эти звуки."))
        p.note(L("Для сна лучше негромко и с таймером: шум на всю ночь не нужен."))
        let v = scrolling(p, insets: NSEdgeInsets(top: 8, left: 20, bottom: 18, right: 20))
        v.frame = NSRect(x: 0, y: 34, width: root.bounds.width, height: root.bounds.height - 34)
        v.autoresizingMask = [.width, .height]
        root.addSubview(v)
        scroll = v
        root.layoutSubtreeIfNeeded()
        if let place { v.contentView.scroll(to: place) }
    }
}
