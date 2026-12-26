import AppKit

/// Главное окно: три вида, волна, кнопки.
final class PlayerView: Canvas {
    unowned let player: Player
    private var s: Settings { player.state.settings }

    init(_ player: Player) {
        self.player = player
        super.init(frame: .zero)
        wheel = { [unowned player] turn, e in player.ui.scroll(turn, e) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Что показывает дисплей.
    private struct Now {
        var loaded = false
        var position = 0.0, shown = 0.0, duration = 0.0
        var name = "", details = ""
        var message = "", notice = false
    }

    private var now: Now {
        let path = player.path
        let empty = L("Перетащите сюда музыку или видео")
        var details = s.kind == .minimal ? empty : ""
        if let path, let i = player.current {
            let meta = player.state.meta[path]
            let radio = player.radio
            let by = !radio.isEmpty ? radio : meta?.by ?? (isLink(path) ? linkHost(path) : ending(path).uppercased())
            // в других видах скорость видна отдельной кнопкой
            let fast = player.speed == 1 || s.kind != .minimal ? "" : ", \(short(player.speed))×"
            details = L("\(by)\(fast), \(i + 1) из \(player.state.playlist.count)")
        }
        let notice = !player.message.isEmpty
        let at = player.position
        return Now(loaded: player.loaded, position: at, shown: player.seeking ?? at, duration: player.loaded ? player.duration : 0,
                   name: path.map(player.state.title) ?? L("Ничего не играет"), details: notice && s.kind == .minimal ? player.message : details,
                   message: notice ? player.message : empty, notice: notice)
    }

    override func paint(_ p: Painter) {
        let n = now
        p.backdrop(bounds, n.position, CGFloat(player.meter.energy))
        // за пустое место тащат всю связку окон
        area(Area(id: "move", rect: bounds, press: { [unowned self] e in player.ui.dragMain(e) }, menu: { [unowned self] in popup(player.moreItems(all: true)) }))
        titleBar(p, n)
        let inner = bounds.insetBy(dx: 12, dy: 0)
        switch p.look.kind {
        case .classic: classic(p, inner, n)
        case .future: future(p, inner, n)
        case .minimal: minimal(p, inner, n)
        }
    }

    /// Верх окна: имя программы, а когда есть что сказать, сообщение.
    private func titleBar(_ p: Painter, _ n: Now) {
        let y: CGFloat = 14, room = bounds.width - 2 * 78
        if p.look.kind == .minimal {
            _ = tools(p, bounds.maxX - 11, y, 26, 11)
        } else if n.notice {
            p.text(n.message, P(bounds.midX, y), p.regular(11.5), p.look.accent, .center, max: room)
        } else if player.path == nil {
            p.text(n.message, P(bounds.midX, y), p.regular(11.5), p.look.dim, .center, max: room)
        } else {
            p.text(p.look.kind == .future ? "S O N O R A" : "Sonora Media Player", P(bounds.midX, y), p.bold(11), p.look.dim, .center, max: room)
        }
    }

    /// Окна и настройки одним рядом, прижатым к `right`. Возвращает левый край ряда.
    private func tools(_ p: Painter, _ right: CGFloat, _ y: CGFloat, _ step: CGFloat, _ r: CGFloat) -> CGFloat {
        var x = right - r
        let ui = player.ui
        func button(_ icon: Icon, _ hint: String, _ lit: Bool, _ click: @escaping () -> Void) {
            round(p, P(x, y), r, icon, hint, lit: lit, click)
            x -= step
        }
        button(.list, L("Плейлист (⌘1)"), ui.list.open) { ui.list.toggle() }
        if player.hasPicture { button(.film, L("Окно видео (⌘3)"), ui.video.open) { ui.video.toggle() } }
        button(.moon, L("Ambient mode: тёмные спокойные сцены под музыку (⌘5)"), ui.visual.open && ui.visual.ambient) { ui.visual.toggle(ambient: true) }
        button(.spark, L("Визуализация музыки (⌘4)"), ui.visual.open && !ui.visual.ambient) { ui.visual.toggle(ambient: false) }
        button(.sliders, L("Эквалайзер: басы и высокие частоты (⌘2)"), player.state.equalizer.on) { ui.equalizer.toggle() }
        let fresh = player.updater.fresh
        let gear = P(x, y)
        button(.gear, fresh ? L("Настройки. Вышла новая версия") : L("Настройки: вид, размер, клавиши (⌘,)"), false) { fresh ? ui.settings.show(page: SettingsWindow.pages.count - 1) : ui.settings.toggle() }
        if fresh { p.dot(gear + P(7, -7), 3, p.look.accent) }
        return x + step - r
    }

    // MARK: виды

    private func classic(_ p: Painter, _ r: CGRect, _ n: Now) {
        let card = CGRect(x: r.minX, y: 28, width: r.width, height: 104)
        p.fill(card, 8, p.look.display)
        p.outline(card, 8, p.look.edge)
        let inner = card.insetBy(dx: 10, dy: 9)
        let disc = CGRect(x: inner.minX, y: inner.minY, width: 38, height: 38)
        cover(p, disc, n)
        let time = clockText(p, P(inner.maxX, inner.minY + 11), 22, n)
        // место под время постоянное, чтобы спектр не ездил
        let right = min(time.minX, inner.maxX - 62) - 12
        var width = right - disc.maxX - 10
        if p.look.spectrum != .off {
            let bars = CGRect(right - 74, inner.minY, right, disc.maxY)
            p.analyzer(bars, player.meter)
            area(Area(id: "bars", rect: bars, label: L("Спектр"), hint: L("Спектр. Щелчок меняет форму, правый щелчок убирает"), click: { [unowned self] in
                player.set(spectrum: s.spectrum.next)
            }, menu: { [unowned self] in popup(player.spectrumItems()) }))
            width -= 82
        }
        titles(p, P(disc.maxX + 10, inner.minY + 11), 14.5, width, n, tools: true)
        wave(p, CGRect(inner.minX, disc.maxY + 11, inner.maxX, inner.maxY), n)
        controls(p, CGRect(r.minX, card.maxY, r.maxX, bounds.maxY), play: 17)
    }

    private func future(_ p: Painter, _ r: CGRect, _ n: Now) {
        let stage = CGRect(x: r.minX, y: 28, width: r.width, height: 140)
        let c = P(stage.minX + 68, stage.midY)
        p.reactor(c, 39, player.meter, n.duration > 0 ? min(max(n.shown / n.duration, 0), 1) : 0, n.position)
        playButton(p, c, 23, primary: true)
        let x = c.x + 80
        let time = clockText(p, P(stage.maxX, stage.minY + 22), 25, n)
        titles(p, P(x, stage.minY + 22), 15, min(time.minX, stage.maxX - 74) - x - 10, n, tools: true)
        wave(p, CGRect(x, stage.minY + 66, stage.maxX, stage.maxY - 12), n)
        controls(p, CGRect(r.minX, stage.maxY, r.maxX, bounds.maxY), play: nil)
    }

    private func minimal(_ p: Painter, _ r: CGRect, _ n: Now) {
        let row = CGRect(x: r.minX, y: 28, width: r.width, height: 42)
        let disc = CGRect(x: row.minX, y: row.minY, width: 40, height: 40)
        cover(p, disc, n)
        let y = disc.midY
        roundMenu(p, P(row.maxX - 10, y), 11, .sliders, L("Повтор, скорость, таймер сна и другое"), label: L("Ещё"), menu: { [unowned self] in popup(player.moreItems(all: true)) })
        let sound = CGRect(row.maxX - 104, y - 10, row.maxX - 28, y + 10)
        volume(p, sound)
        let play = P(sound.minX - 44, y)
        playButton(p, play, 15, primary: false)
        skips(p, play - P(28, 0), play + P(28, 0), 12)
        let x = disc.maxX + 10
        titles(p, P(x, row.minY + 12), 13, play.x - 46 - x, n)

        let line = row.maxY + 13, dim = p.look.dim
        let left = p.text(clock(n.shown), P(row.minX, line), p.digits(10), dim)
        let rest = player.state.remaining && n.duration > 0
        let whole = rest ? "-" + clock(n.duration - n.shown) : n.loaded && n.duration <= 0 && !player.busy ? L("эфир") : clock(n.duration)
        let right = p.text(whole, P(row.maxX, line), p.digits(10), dim, .right)
        flip(right)
        wave(p, CGRect(left.maxX + 9, line - 8, right.minX - 9, line + 8), n)
    }

    // MARK: части

    private func cover(_ p: Painter, _ r: CGRect, _ n: Now) {
        if let i = player.cover?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            // не квадратную обложку обрезаем, а не сплющиваем
            let w = CGFloat(i.width), h = CGFloat(i.height), side = min(w, h)
            let cut = i.cropping(to: CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)) ?? i
            p.image(cut, r, 6)
        } else {
            p.disc(r, n.name, n.position * 1.6)
        }
    }

    private func flip(_ r: CGRect) {
        area(Area(id: "time", rect: r.insetBy(dx: -4, dy: -4), label: L("Время"), hint: L("Щёлкните: прошло или осталось"), click: { [unowned self] in
            player.state.remaining.toggle()
            player.save()
        }))
    }

    /// Время крупно, под ним длительность.
    private func clockText(_ p: Painter, _ right: CGPoint, _ size: CGFloat, _ n: Now) -> CGRect {
        let left = player.state.remaining && n.duration > 0
        let color = !n.loaded ? p.look.idle : p.look.kind == .future ? p.look.accent : p.look.text
        let text = left ? "-" + clock(n.duration - n.shown) : clock(n.shown)
        // часы длиннее минут, поэтому мельче
        let r = p.text(text, right, p.digits(text.count > 5 ? size * 0.82 : size), color, .right)
        flip(r)
        if n.loaded {
            let whole = n.duration > 0 ? L("из \(clock(n.duration))") : player.busy ? L("жду…") : player.web == nil || player.web!.status.live ? L("эфир") : ""
            p.text(whole, P(right.x, right.y + size * 0.95), p.regular(10.5), p.look.dim, .right)
        }
        return r
    }

    /// `tools`: значки окон стоят в той же строке, что и подробности.
    private func titles(_ p: Painter, _ at: CGPoint, _ size: CGFloat, _ width: CGFloat, _ n: Now, tools with: Bool = false) {
        p.text(n.name, at, p.bold(size), p.look.text, max: width)
        area(Area(id: "title", rect: CGRect(x: at.x, y: at.y - size * 0.7, width: max(width, 0), height: size * 2.6), label: "\(n.name). \(n.notice ? n.message : n.details)", hint: n.notice ? n.message : n.details.isEmpty ? n.name : "\(n.name)\n\(n.details)", role: .staticText,
                  press: { [unowned self] e in player.ui.dragMain(e) }, menu: { [unowned self] in popup(player.moreItems(all: true)) }))
        let y = at.y + size * 1.25 + (with ? 1 : 0)
        let left = with ? tools(p, at.x + width + 3, y, 20, 10) : at.x + width
        let room = left - at.x - (with ? 4 : 0)
        // тесно: важнее номер трека, чем формат
        let wide = (n.details as NSString).size(withAttributes: [.font: p.regular(11)]).width > room
        let text = with && wide ? n.details.components(separatedBy: ", ").last ?? "" : n.details
        p.text(text, P(at.x, y), p.regular(11), n.notice && !with ? p.look.accent : p.look.dim, max: room)
    }

    private func playButton(_ p: Painter, _ c: CGPoint, _ r: CGFloat, primary: Bool) {
        let on = player.playing
        round(p, c, r, on ? .pause : .play, s.fill(on ? L("Пауза ({toggle})") : L("Играть ({toggle})")), primary: primary) { [unowned self] in player.toggle() }
    }

    private func skips(_ p: Painter, _ a: CGPoint, _ b: CGPoint, _ r: CGFloat) {
        round(p, a, r, .previous, s.fill(L("Предыдущий ({previous})"))) { [unowned self] in player.previous() }
        round(p, b, r, .next, s.fill(L("Следующий ({next})"))) { [unowned self] in player.next(manual: true) }
    }

    private func volume(_ p: Painter, _ r: CGRect) {
        player.ui.volume(self, p, r)
    }

    /// Нижний ряд. `play`: размер кнопки «Играть», если она здесь.
    private func controls(_ p: Painter, _ row: CGRect, play: CGFloat?) {
        let c = row.mid
        let at = { (dx: CGFloat) in P(c.x + dx, c.y) }
        if let play { playButton(p, c, play, primary: true) }
        let near: CGFloat = play == nil ? 14 : 34, far = near + 26
        skips(p, at(-near), at(near), 13)
        round(p, at(-far), 11, .stop, L("Стоп (⌘.)")) { [unowned self] in player.stop() }
        let r = player.state.repeat
        let hint = switch r {
        case .off: L("Повтор выключен. Щёлкните: повторять весь список")
        case .all: L("Повторяется весь список. Щёлкните: только один трек")
        case .one: L("Повторяется один трек. Щёлкните: выключить повтор")
        }
        round(p, at(far), 11, r == .one ? .repeatOne : .repeatAll, hint, lit: r != .off) { [unowned self] in player.nextRepeat() }
        let mix = player.state.shuffle
        round(p, at(-far - 24), 11, .shuffle, mix ? L("Треки идут вперемешку. Щёлкните: по порядку") : L("Играть вперемешку, без повторов"), lit: mix, label: L("Перемешать")) { [unowned self] in player.toggleShuffle() }
        small(p, CGRect(row.minX, row.minY, c.x - far - 38, row.maxY))
        volume(p, CGRect(max(row.maxX - 140, c.x + far + 16), c.y - 10, row.maxX - 5, c.y + 10))
    }

    /// «…» со всем остальным. Отрезок и скорость появляются рядом, только пока они включены.
    private func small(_ p: Painter, _ r: CGRect) {
        let l = p.look
        var x = r.minX
        func button(_ id: String, _ text: String, _ w: CGFloat, _ hint: String, fill: NSColor? = nil, ink: NSColor? = nil, bold: Bool = false, _ click: @escaping () -> Void = {}, menu: (() -> NSMenu?)? = nil) {
            guard x + w <= r.maxX + 8 else { return }
            let box = CGRect(x: x, y: r.midY - 10, width: w, height: 20)
            let over = hover(id)
            p.fill(box, l.kind == .future ? 3 : 6, fill ?? (over ? l.hover : l.raised))
            if l.kind == .future && fill == nil { p.outline(box, 3, l.edge) }
            p.text(text, box.mid, bold ? p.bold(10.5) : p.regular(11), ink ?? l.text, .center)
            area(Area(id: id, rect: box, label: id == "more" ? L("Ещё") : text, hint: hint, click: click, menu: menu, opens: menu != nil))
            x += w + 3
        }
        let sleeping = player.sleep != nil || player.sleepAfterTrack
        let rest = player.sleep.map { L("Музыка выключится через \(clock($0.timeIntervalSinceNow))") } ?? (sleeping ? L("Музыка выключится после этого трека") : L("Скорость, отрезок A-B, закладка, таймер сна и другое"))
        button("more", "…", 26, rest, ink: sleeping ? l.accent : nil, menu: { [unowned self] in popup(player.moreItems(all: false)) })
        if player.ab != .off {
            let begun = if case .start = player.ab { true } else { false }
            button("ab", begun ? "A-…" : "A-B", 32, begun ? L("Теперь нажмите в конце отрезка") : L("Убрать повтор отрезка"), fill: l.accent, ink: l.onAccent, bold: true, { [unowned self] in player.pressAB() })
        }
        if player.speed != 1 {
            let speed = short(player.speed) + "×"
            button("speed", speed, 20 + CGFloat(speed.count) * 5, s.fill(L("Скорость ({slower} медленнее, {faster} быстрее)")), ink: l.accent, menu: { [unowned self] in popup(player.speedItems()) })
        }
    }

    private func wave(_ p: Painter, _ r: CGRect, _ n: Now) {
        let l = p.look, on = n.loaded && n.duration > 0 && r.width > 20
        let time = { (x: CGFloat) in Double(min(max((x - r.minX) / r.width, 0), 1)) * n.duration }
        let x = { (t: Double) in r.minX + r.width * CGFloat(min(max(t / max(n.duration, 0.001), 0), 1)) }
        if on {
            area(Area(id: "wave", rect: r.insetBy(dx: 0, dy: -2), label: L("Позиция"), role: .slider, value: L("\(clock(n.shown)) из \(clock(n.duration))"),
                      drag: { [unowned self] phase, at, _ in
                          // перематываем, когда волну отпустили
                          player.seeking = phase == .ended ? nil : time(at.x)
                          if phase == .ended { player.seek(time(at.x)) }
                      }, adjust: { [unowned self] d in player.jump(by: d * s.step) }))
        }
        if on, player.ab != .off {
            let (a, b): (Double, Double) = switch player.ab {
            case .start(let a): (a, max(n.shown, a))
            case .range(let a, let b): (a, b)
            case .off: (0, 0)
            }
            p.fill(CGRect(x(a), r.minY, x(b), r.maxY), 3, l.accent.fade(0.16))
        }
        let slim = l.kind == .minimal
        let at = on ? x(n.shown) : r.minX
        let over = on && (hover("wave")) ? mouse : nil
        if slim {
            let groove = CGRect(x: r.minX, y: r.midY - 1.5, width: r.width, height: 3)
            p.fill(groove, 2, l.idle)
            p.fill(CGRect(groove.minX, groove.minY, at, groove.maxY), 2, l.accent)
        } else {
            let step: CGFloat = 4, count = Int(r.width / step)
            let levels = resample(player.levels, count)
            for (i, v) in levels.enumerated() {
                let c = r.minX + CGFloat(i) * step + 1.2
                let h = max(CGFloat(v) * (r.height - 4), 2)
                let color = on && c <= at ? l.accent.mix(l.second, (c - r.minX) / r.width) : over.map { c <= $0.x } == true ? l.dim : l.idle
                p.fill(CGRect(center: P(c, r.midY), 2.4, h), 1.2, color)
            }
        }
        guard on else { return }
        let ends: [(Double, String)] = switch player.ab {
        case .off: []
        case .start(let a): [(a, "A")]
        case .range(let a, let b): [(a, "A"), (b, "B")]
        }
        for (t, letter) in ends {
            p.fill(CGRect(x: x(t) - 0.75, y: r.minY, width: 1.5, height: r.height), 0, l.accent)
            let tag = CGRect(center: P(x(t), r.minY - 4), 12, 11)
            p.fill(tag, 4, l.accent)
            p.text(letter, tag.mid, p.bold(8.5), l.onAccent, .center)
        }
        if slim {
            p.dot(P(at, r.midY), hover("wave") || pressed == "wave" ? 5.5 : 4, l.text)
        } else {
            p.fill(CGRect(x: at - 0.75, y: r.minY, width: 1.5, height: r.height), 0, l.text)
        }
        for (i, t) in (player.path.flatMap { player.state.bookmarks[$0] } ?? []).enumerated() {
            let c = P(x(t), r.maxY + 3), id = "flag \(i)"
            let big: CGFloat = hover(id) ? 1 : 0.75
            p.shape([c + P(0, -6 * big), c + P(5 * big, 3 * big), c + P(-5 * big, 3 * big)], hover(id) ? l.accent : l.text)
            area(Area(id: id, rect: CGRect(center: c, 14, 12), label: L("Закладка \(clock(t))"), hint: L("Закладка \(clock(t)). Правый щелчок удаляет"),
                      click: { [unowned self] in player.seek(t) },
                      menu: { [unowned self] in popup([Item(L("Удалить закладку \(clock(t))")) { [unowned self] in player.removeBookmark(t) }]) }))
        }
        if let over, pressed == nil || pressed == "wave" {
            let text = clock(time(over.x))
            let w = CGFloat(text.count) * 6.6 + 8
            let tag = CGRect(center: P(min(max(over.x, r.minX + w / 2), r.maxX - w / 2), r.minY - 6), w, 15)
            p.fill(tag, 5, l.hover)
            p.text(text, tag.mid, p.digits(10.5), l.text, .center)
        }
    }

    override func moved() { if player.duration > 0 { needsDisplay = true } }
}
