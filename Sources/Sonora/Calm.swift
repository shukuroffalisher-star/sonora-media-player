import AppKit
import CSonora

/// Фоновые звуки: дождь, прибой, музыка. Играют сами по себе или вместе с треками.
struct CalmMix: Codable, Equatable {
    /// Громкость каждого звука в порядке `calmNames`.
    var volumes = calmSets[0].volumes
    var volume = 0.6
    /// Разница между ушами, Гц.
    var beat = calmSets[0].beat
    var tone = 432.0

    mutating func repair() {
        func hold(_ x: Double, _ from: Double, _ to: Double) -> Double { x.isFinite ? min(max(x, from), to) : from }
        if volumes.count != calmNames.count { volumes = calmSets[0].volumes }
        volumes = volumes.map { hold($0, 0, 1) }
        volume = hold(volume, 0, 1)
        beat = hold(beat, 0.5, 40)
        tone = hold(tone, 60, 2000)
    }
}

let calmNames = ["Дождь", "Прибой", "Ветер", "Огонь", "Мягкий шум", "Тихая музыка", "Поющая чаша", "Ритм для наушников"]
let calmSets: [(name: String, volumes: [Double], beat: Double)] = [
    ("Сон", [0.6, 0, 0, 0, 0.45, 0.5, 0, 0.3], 2.5),
    ("Медитация", [0, 0.45, 0, 0, 0, 0.6, 0.6, 0.35], 6),
    ("Отдых", [0, 0, 0.4, 0.7, 0, 0.55, 0, 0.3], 10),
    ("Фокус", [0.45, 0, 0, 0, 0.6, 0, 0, 0.45], 16),
]
let calmBeats: [(hz: Double, name: String)] = [(2.5, "Сон, 2,5 Гц"), (6, "Медитация, 6 Гц"), (10, "Отдых, 10 Гц"), (16, "Фокус, 16 Гц")]
let calmTones: [Double] = [396, 417, 432, 440, 528, 639, 741, 852]

/// Генератор звука из calm.c.
final class CalmSource {
    let calm = calm_new(UInt32.random(in: 1...UInt32.max))!
    deinit { calm_free(calm) }

    /// `nil` плавно выключает.
    func set(_ mix: CalmMix?) {
        for i in 0..<Int(CALM_COUNT) { calm_volume(calm, Int32(i), Float(mix?.volumes[i] ?? 0)) }
        guard let mix else { return }
        calm_master(calm, Float(mix.volume))
        calm_beat(calm, Float(mix.beat))
        calm_tone(calm, Float(mix.tone))
    }
}

final class CalmWindow: SideWindow {
    private let root = Flipped()
    private var shown: Look?
    private var power: Push?
    private var sets: Choice?
    init(_ player: Player) {
        super.init(player, "Фоновые звуки", NSSize(width: 430, height: 520), least: NSSize(width: 410, height: 300))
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
        power?.title = player.calming ? "Выключить звуки" : "Включить звуки"
        sets?.selectedSegment = chosen ?? -1
    }
    private var chosen: Int? { calmSets.firstIndex { $0.volumes == player.state.calm.volumes && $0.beat == player.state.calm.beat } }

    private func change(again: Bool = false, _ edit: (inout CalmMix) -> Void) {
        edit(&player.state.calm)
        // тронули ползунок, значит хотят слышать
        player.set(calm: true)
        if again { build() }
    }

    private func build() {
        root.subviews.forEach { $0.removeFromSuperview() }
        let l = look, p = Page(l), m = player.state.calm
        shown = l
        p.note("Звучат сами или вместе с вашей музыкой, сколько угодно и без стыков. Интернет не нужен.")
        let b = Push.make("") { [unowned self] in player.set(calm: !player.calming) }
        power = b
        p.add(b)
        p.space(14)
        let c = Choice.make(calmSets.map(\.name), nil) { [unowned self] i in
            change(again: true) { ($0.volumes, $0.beat) = (calmSets[i].volumes, calmSets[i].beat) }
        }
        sets = c
        p.row("Готовый набор", [c])
        refresh()
        p.space(14)
        for (i, name) in calmNames.enumerated() {
            p.row(name, [Slide.make(m.volumes[i], 0...1, width: 210, name: name) { [unowned self] v in change { $0.volumes[i] = v } }], left: 150)
        }
        p.space(14)
        p.row("Ритм", [Pick.make(calmBeats.map(\.name), calmBeats.firstIndex { $0.hz == m.beat }) { [unowned self] i in
            change(again: true) { $0.beat = calmBeats[i].hz }
        }], left: 150)
        p.row("Тон музыки и ритма", [Pick.make(calmTones.map { "\(Int($0)) Гц" }, calmTones.firstIndex(of: m.tone)) { [unowned self] i in
            change { $0.tone = calmTones[i] }
        }], left: 150)
        p.row("Общая громкость", [Slide.make(m.volume, 0...1, width: 210, name: "Общая громкость") { [unowned self] v in change { $0.volume = v } }], left: 150)
        p.note("Ритм слышен только в наушниках: левому и правому уху достаются чуть разные тоны. Таймер сна в меню «…» выключает и эти звуки.")
        let v = scrolling(p, insets: NSEdgeInsets(top: 8, left: 20, bottom: 18, right: 20))
        v.frame = NSRect(x: 0, y: 34, width: root.bounds.width, height: root.bounds.height - 34)
        v.autoresizingMask = [.width, .height]
        root.addSubview(v)
    }
}
