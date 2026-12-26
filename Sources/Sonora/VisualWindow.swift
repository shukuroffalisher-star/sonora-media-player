import AVFoundation
import AppKit

/// Окно визуализации и Ambient mode.
final class VisualWindow: NSObject, NSWindowDelegate {
    unowned let player: Player
    let window: Window
    private let root: Root
    private let drawing = VisualView()
    private let picture = PictureView()
    private let shade = NSView()
    private let bars: BarsView
    private let scroll = NSScrollView()
    private let gallery: GalleryView
    private(set) var ambient = false
    private var choosing = false { didSet { refresh() } }

    // сцена
    private var deck: Deck?
    private var size = CGSize.zero
    private var playing = ""
    private var failed = false
    private var started = 0.0
    private var place = 0.0
    private var ticket = 0

    var open: Bool { window.isVisible }
    var full: Bool { window.styleMask.contains(.fullScreen) }
    var visible: Bool { open && window.occlusionState.contains(.visible) }
    var wantsMeter: Bool { visible && !ambient }
    var keepsScreen: Bool { visible && (full || ambient) }

    init(_ player: Player) {
        self.player = player
        window = Window.make("Визуализация", NSSize(width: 720, height: 405), buttons: false)
        root = Root(player)
        bars = BarsView(player)
        gallery = GalleryView(player)
        super.init()
        window.contentView = root
        window.delegate = self
        window.minSize = NSSize(width: 440, height: 240)
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.fullScreenPrimary]
        window.closing = { [unowned self] in hide() }
        window.center()
        shade.wantsLayer = true
        shade.layer?.backgroundColor = .black
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = gallery
        scroll.isHidden = true
        gallery.heading = true
        bars.owner = self
        [drawing, picture, shade, bars, scroll].forEach(root.addSubview)
        root.resized = { [unowned self] in layout() }
        drawing.source = { [unowned player] in
            (player.meter, player.playing ? player.engine.tap.samples(at: player.engine.position) : [Float](repeating: 0, count: 2048))
        }
        player.scenes.changed = { [weak self] in self?.scenesChanged() }
        player.scenes.ready = { [weak self] id in
            // скачанное сразу включаем: ради этого его и качали
            guard let self else { return }
            player.state.settings.ambient = id
            choosing = false
            player.save()
            if open && ambient { play() }
            scenesChanged()
        }
    }

    // MARK: показать и убрать

    func toggle(ambient a: Bool) {
        if open && ambient == a { return hide() }
        show(ambient: a)
    }
    func show(ambient a: Bool) {
        ambient = a
        choosing = false
        layout()
        window.level = player.ui.level
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(bars)
        if a { player.scenes.refresh() }
        play()
        refresh()
        player.ui.refresh()
    }
    func hide() {
        if full { return toggleFull() }
        window.orderOut(nil)
        play()
        player.ui.refresh()
    }

    func toggleFull() {
        window.toggleFullScreen(nil)
    }
    func windowWillEnterFullScreen(_ n: Notification) { player.ui.levels() }
    func windowDidExitFullScreen(_ n: Notification) {
        player.ui.levels()
        refresh()
    }
    func windowDidEnterFullScreen(_ n: Notification) { player.ui.levels(); refresh() }
    func windowDidChangeOcclusionState(_ n: Notification) { play() }

    // MARK: сцена

    private var path: String? {
        let id = player.state.settings.ambient
        if let s = player.scenes.get(id) { return s.file }
        return player.state.settings.scenes.contains(id) && exists(id) ? id : nil
    }
    var picking: Bool { ambient && (choosing || path == nil || failed) }

    /// Сцены, которые можно включить сразу: скачанные и свои.
    var here: [(id: String, title: String)] {
        player.scenes.list.filter { $0.file != nil }.map { ($0.id, $0.title) }
            + player.state.settings.scenes.filter(exists).map { ($0, (($0 as NSString).lastPathComponent as NSString).deletingPathExtension) }
    }

    /// Включает то, что должно идти сейчас, и отпускает лишнее.
    func play() {
        let on = visible && ambient
        let scene = player.scenes.get(player.state.settings.ambient)
        // звуки природы слышны, пока сцена открыта, даже за другими окнами
        player.engine.nature(open && ambient && path != nil ? scene?.soundFile : nil, player.state.settings.nature)
        drawing.isPaused = !(visible && !ambient)
        drawing.preferredFramesPerSecond = player.state.settings.visualFps
        drawing.kind = player.state.settings.visual
        guard on, let path else {
            if deck != nil { place = size.width > 0 ? position : 0 }
            rest()
            if !on || path == nil { return }
            return
        }
        if playing == path && (deck != nil || !failed && started < 0) { return }
        let again = playing == path
        if !again { place = 0 }
        let from = place
        rest()
        (playing, failed, started) = (path, false, -1)
        ticket += 1
        let mine = ticket
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let media = Media(path)
            let deck = (try? media.open(hardware: true)).flatMap { media.shape == nil ? nil : try? Deck(media, at: media.duration > 1 ? from.truncatingRemainder(dividingBy: media.duration) : 0, looped: true) }
            DispatchQueue.main.async {
                guard let self, mine == self.ticket else { deck?.stop(); return }
                self.started = 0
                guard let deck, let shape = media.shape else {
                    self.failed = true
                    self.refresh()
                    return
                }
                self.failed = false
                self.size = shape.size
                self.turn = shape.turn
                self.start(deck, media.duration > 1 ? from.truncatingRemainder(dividingBy: media.duration) : 0)
                self.layout()
                self.refresh()
            }
        }
    }
    private var turn = 0.0
    private var base = 0.0
    private var position: Double { deck == nil ? place : base + now() - started }

    private func start(_ d: Deck, _ at: Double) {
        deck = d
        (base, started) = (at, now() + 0.15) // запас на первые кадры
        let (from, zero) = (base, started)
        d.clock = {
            let t = now() - zero
            return t < 0 ? (from, 0) : (from + t, 1)
        }
        d.show(on: picture.video)
    }
    private func rest() {
        ticket += 1
        started = 0
        deck?.show(on: nil)
        deck?.stop()
        deck = nil
    }

    func set(scene id: String) {
        player.state.settings.ambient = id
        choosing = false
        failed = false
        player.save()
        if !open || !ambient { show(ambient: true) } else { play() }
        refresh()
    }

    func addScene() {
        guard let f = Player.pick(Array(videoTypes)) else { return }
        if !player.state.settings.scenes.contains(f) { player.state.settings.scenes.append(f) }
        set(scene: f)
        player.ui.settings.refresh()
    }

    // MARK: вид

    private func layout() {
        let b = root.bounds
        for v in [drawing, picture, shade, bars] as [NSView] { v.frame = b }
        picture.fit(size, turn: turn, mirror: false, crop: 1, whole: false)
        let side = max(18, b.width * 0.06)
        scroll.frame = NSRect(x: side - 6, y: 40, width: b.width - 2 * side + 12, height: max(b.height - 46, 0))
        gallery.fit(scroll.frame.width - 12)
    }

    func refresh() {
        let l = Look(player.state.settings).darkly
        for v in [bars, gallery] as [Canvas] { (v.look, v.hints) = (l, player.state.settings.hints) }
        drawing.isHidden = ambient
        picture.isHidden = !ambient
        shade.isHidden = !ambient
        shade.alphaValue = CGFloat(player.state.settings.dim)
        scroll.isHidden = !picking
        if picking { gallery.fit(scroll.frame.width - 12) }
        bars.needsDisplay = true
        gallery.needsDisplay = true
    }
    private func scenesChanged() {
        gallery.fit(scroll.frame.width - 12)
        gallery.needsDisplay = true
        bars.needsDisplay = true
        player.ui.settings.scenesChanged()
    }
    func tick() { if open { bars.tick() } }

    func toggleGallery() { choosing.toggle() }

    func qualityItems() -> [NSMenuItem] {
        [(0, "Авто, для этого Mac \(heightName(bestHeight))"), (1080, "1080p, экономно"), (1440, "1440p"), (2160, "4K")].map { v, n in
            Item(n, on: player.state.settings.quality == v) { [unowned self] in
                player.state.settings.quality = v
                player.save()
                player.ui.settings.refresh()
                refresh()
            }
        }
    }
    var qualityName: String {
        let q = player.state.settings.quality
        return q == 0 ? "авто, \(heightName(bestHeight))" : heightName(q)
    }
}

/// Полосы сверху и снизу, пока мышь движется.
private final class BarsView: Canvas {
    unowned let player: Player
    weak var owner: VisualWindow?
    private var movedAt = 0.0
    private var was = false

    init(_ p: Player) {
        player = p
        super.init(frame: .zero)
        wheel = { [unowned self] turn, e in player.ui.scroll(turn, e) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var awake: Bool { pressed != nil || owner?.picking == true || (mouse != nil && now() - movedAt < player.state.settings.hideAfter) }
    override func moved() {
        movedAt = now()
        if awake != was { needsDisplay = true }
    }
    func tick() {
        guard awake != was else { return }
        if !awake, owner?.full == true { NSCursor.setHiddenUntilMouseMoves(true) }
        needsDisplay = true
    }

    override func paint(_ p: Painter) {
        guard let o = owner else { return }
        was = awake
        area(Area(id: "view", rect: bounds, press: { [unowned self] e in
            // двойной щелчок раскрывает, а одиночный таскает окно
            if e.clickCount < 2 && !o.full && e.type == .leftMouseDown { window?.performDrag(with: e) }
            if e.clickCount == 2 && e.type == .leftMouseDown { o.toggleFull() }
        }))
        guard was else { return }
        let top = CGRect(x: 0, y: 0, width: bounds.width, height: 32)
        if o.picking { p.fill(bounds, 0, NSColor(white: 0, alpha: 0.80)) }
        p.fill(top, 0, NSColor(white: 0, alpha: 0.6))
        round(p, P(18, 16), 10, .remove, "Закрыть окно") { o.hide() }
        pill(p, right: P(top.maxX - 8, 16), o.full ? .shrink : .expand, o.full ? "Свернуть" : "На весь экран", o.full ? "Выйти из полного экрана (Esc)" : "На весь экран (или двойной щелчок)") { o.toggleFull() }
        let a = pill(p, right: P(min(top.midX + 98, top.maxX - 140), 16), nil, "Ambient mode", "Тёмные спокойные сцены под вашу музыку (⌘5)", lit: o.ambient) { if !o.ambient { o.show(ambient: true) } }
        pill(p, right: P(a.minX - 4, 16), nil, "Визуализация", "Рисует саму музыку (⌘4)", lit: !o.ambient) { if o.ambient { o.show(ambient: false) } }
        if o.picking { return }
        bottom(p, o)
    }

    private func bottom(_ p: Painter, _ o: VisualWindow) {
        let r = CGRect(0, bounds.maxY - 36, bounds.maxX, bounds.maxY)
        p.fill(r, 0, NSColor(white: 0, alpha: 0.6))
        area(Area(id: "bottom", rect: r))
        let y = r.midY
        let list = o.here
        let names = o.ambient ? list.map(\.title) : visualNames
        guard !names.isEmpty else { return }
        let s = player.state.settings
        let at = o.ambient ? list.firstIndex { $0.id == s.ambient } ?? 0 : s.visual
        let pick = { [unowned self] (i: Int) in
            let i = (i + names.count) % names.count
            if o.ambient { o.set(scene: list[i].id) } else {
                player.state.settings.visual = i
                player.save()
                o.play()
                o.refresh()
            }
        }
        round(p, P(20, y), 11, .previous, "Предыдущая картинка") { pick(at - 1) }
        let name = names[at], w = max((name as NSString).size(withAttributes: [.font: p.bold(11)]).width + 16, 96)
        let box = CGRect(x: 36, y: y - 11, width: min(w, 190), height: 22)
        p.fill(box, 6, hover("name") ? p.look.hover : p.look.raised)
        p.text(name, box.mid, p.bold(11), p.look.text, .center, max: box.width - 10)
        area(Area(id: "name", rect: box, label: name, hint: "Выбрать картинку", menu: { popup(names.enumerated().map { i, n in Item(n, on: i == at) { pick(i) } }) }, opens: true))
        round(p, P(box.maxX + 16, y), 11, .next, "Следующая картинка") { pick(at + 1) }
        guard o.ambient else { return }
        var x = box.maxX + 34
        func add(_ text: String, _ hint: String, _ click: @escaping () -> Void) {
            let wide = (text as NSString).size(withAttributes: [.font: p.regular(11.5)]).width + 16
            guard x + wide < r.maxX - 8 else { return }
            pill(p, right: P(x + wide, y), nil, text, hint, bold: false, click)
            x += wide + 5
        }
        add("Все сцены", "Скачать другие или добавить своё видео") { o.toggleGallery() }
        add("Фоновые звуки", "Дождь, прибой, огонь и тихая музыка (⌘6)") { [unowned self] in player.ui.calm.toggle() }
        if let own = s.scenes.firstIndex(of: s.ambient) {
            add("Убрать", "Убрать эту сцену из списка. Файл останется") { [unowned self] in
                player.state.settings.scenes.remove(at: own)
                o.set(scene: o.here.first?.id ?? "")
            }
        }
        slider(p, &x, y, "Темнее", s.dim / 0.8, "Приглушить картинку, чтобы отдыхали глаза") { [unowned self] v in
            player.state.settings.dim = v * 0.8
            o.refresh()
        }
        if player.scenes.get(s.ambient)?.soundFile != nil {
            slider(p, &x, y, "Звук сцены", s.nature, "Треск огня, дождь или прибой поверх музыки") { [unowned self] v in
                player.state.settings.nature = v
                o.play()
            }
        }
    }

    private func slider(_ p: Painter, _ x: inout CGFloat, _ y: CGFloat, _ name: String, _ value: Double, _ hint: String, _ set: @escaping (Double) -> Void) {
        let w = (name as NSString).size(withAttributes: [.font: p.regular(11.5)]).width
        guard x + w + 90 < bounds.maxX else { return }
        p.text(name, P(x + 6, y), p.regular(11.5), p.look.dim)
        let track = CGRect(x: x + w + 14, y: y - 1.5, width: 64, height: 3)
        p.fill(track, 2, p.look.idle)
        let at = track.minX + track.width * CGFloat(value)
        p.fill(CGRect(track.minX, track.minY, at, track.maxY), 2, p.look.accent)
        p.dot(P(at, y), hover(name) || pressed == name ? 6 : 4.5, p.look.text)
        area(Area(id: name, rect: track.insetBy(dx: -6, dy: -9), label: name, hint: hint, role: .slider, value: "\(Int(value * 100))%", drag: { [unowned self] phase, m, _ in
            set(Double(min(max((m.x - track.minX) / track.width, 0), 1)))
            if phase == .ended { player.save() }
            needsDisplay = true
        }, adjust: { d in set(min(max(value + d * 0.1, 0), 1)) }))
        x = track.maxX + 14
    }
}

/// Выбор сцен: картинка, название и одна кнопка, скачать или включить.
final class GalleryView: Canvas {
    unowned let player: Player
    /// Свой заголовок и кнопки: в окне Ambient mode, но не в настройках.
    var heading = false
    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    private func columns(_ w: CGFloat) -> (Int, CGFloat) {
        let n = max(Int((w + 12) / 172), 1)
        return (n, (w - 12 * CGFloat(n - 1)) / CGFloat(n))
    }
    func height(_ w: CGFloat) -> CGFloat {
        let (n, side) = columns(w), count = player.scenes.list.count
        let rows = (count + n - 1) / n
        let cards = CGFloat(rows) * (side * 0.5625 + 42 + 12)
        return cards + (heading ? 58 + 44 : 4) + (player.scenes.error != nil || count == 0 ? 30 : 0)
    }
    func fit(_ w: CGFloat) {
        let size = NSSize(width: max(w, 10), height: max(height(max(w, 10)), enclosingScrollView?.contentSize.height ?? 0))
        if frame.size != size { setFrameSize(size) }
        needsDisplay = true
    }

    override func paint(_ p: Painter) {
        let l = p.look, scenes = player.scenes, quality = player.state.settings.quality, w = bounds.width
        var y: CGFloat = 2
        if heading {
            let sounds = pill(p, right: P(w - 2, 14), nil, player.calming ? "Фоновые звуки играют" : "Фоновые звуки", "Дождь, прибой, огонь и тихая музыка (⌘6)", lit: true, height: 24) { [unowned self] in player.ui.calm.toggle() }
            p.text("Приглушите свет и включите спокойную музыку", P(0, 12), p.bold(17), l.text, max: sounds.minX - 12)
            p.text("Выберите сцену. Она скачается один раз и будет идти по кругу, в окне или на весь экран.", P(0, 34), p.regular(12), l.dim, max: w)
            y = 54
        }
        let (n, side) = columns(w), card = CGSize(width: side, height: side * 0.5625 + 42)
        for (i, s) in scenes.list.enumerated() {
            let r = CGRect(x: CGFloat(i % n) * (side + 12), y: y + CGFloat(i / n) * (card.height + 12), width: card.width, height: card.height)
            let id = "scene " + s.id, over = hover(id), here = s.file != nil
            let now = here && player.state.settings.ambient == s.id
            let part = scenes.loading.flatMap { $0.id == s.id ? $0.part : nil }
            p.fill(r, 8, over ? l.hover : l.raised)
            let view = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - 42)
            if let image = scenes.previews[s.id] {
                p.c.saveGState()
                p.c.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil))
                p.c.clip()
                p.c.clip(to: view)
                p.image(image, view)
                if !here && !over { p.fill(view, 0, NSColor(white: 0, alpha: 0.3)) }
                p.c.restoreGState()
            }
            if now { p.outline(r, 8, l.accent, 2) }
            p.text(s.title, P(r.minX + 10, r.maxY - 28), p.bold(12), l.text, max: r.width - 20)
            let want = s.wanted(quality)
            let state = part.map { "\(Int($0 * 100))%, щелчок отменит" } ?? (now ? "Выбрана" : here ? "Включить" : want.map { "Скачать, \(($0.size + 999_999) / 1_000_000) МБ" } ?? "")
            p.text(state, P(r.minX + 10, r.maxY - 12), p.bold(11), now || part != nil ? l.accent : l.dim, max: r.width - 20)
            if let part { p.fill(CGRect(x: view.minX, y: view.maxY - 3, width: view.width * part, height: 3), 0, l.accent) }
            let credit = s.credit.map { "\nВидео: \($0)" } ?? ""
            let hint = part != nil ? "Скачивается. Щелчок отменит" : here ? "Включить. Правый щелчок: удалить с диска\(credit)" : "Скачать и включить\(credit)"
            var items: [NSMenuItem] = []
            if here {
                if let f = want { items.append(Item("Скачать в \(heightName(f.height ?? 0)), \((f.size + 999_999) / 1_000_000) МБ") { [unowned self] in player.scenes.download(s.id, quality) }) }
                items.append(Item("Удалить с диска") { [unowned self] in
                    player.scenes.remove(s.id)
                    player.ui.visual.play()
                    player.ui.visual.refresh()
                })
            }
            area(Area(id: id, rect: r, label: s.title, hint: hint, value: state, click: { [unowned self] in
                if part != nil { player.scenes.cancel() } else if here { player.ui.visual.set(scene: s.id) } else { player.scenes.download(s.id, quality) }
            }, menu: items.isEmpty ? nil : { popup(items) }))
        }
        y += CGFloat((scenes.list.count + n - 1) / n) * (card.height + 12)
        if let e = scenes.error {
            let r = p.text("Не получилось: \(e).", P(0, y + 12), p.regular(12), l.text, max: w - 100)
            pill(p, right: P(min(r.maxX + 90, w), y + 12), nil, "Ещё раз", "Попробовать снова", bold: false) { [unowned self] in player.scenes.refresh(again: true); needsDisplay = true }
            y += 30
        } else if scenes.list.isEmpty {
            p.text(scenes.asking ? "Загружаю список сцен…" : "Сцен пока нет", P(0, y + 12), p.regular(12), l.dim)
            y += 30
        }
        guard heading else { return }
        let a = pill(p, right: P(92, y + 16), nil, "Своё видео…", "Любое видео с диска, тоже по кругу", bold: false) { [unowned self] in player.ui.visual.addScene() }
        let text = "Качество: \(player.ui.visual.qualityName)"
        let wide = (text as NSString).size(withAttributes: [.font: p.regular(11.5)]).width + 16
        let b = pillMenu(p, right: P(a.maxX + 6 + wide, y + 16), nil, text, "Чем выше, тем чётче картинка и больше файл", bold: false, menu: { [unowned self] in popup(player.ui.visual.qualityItems()) })
        if player.ui.visual.here.contains(where: { $0.id == player.state.settings.ambient }) {
            pill(p, right: P(b.maxX + 68, y + 16), nil, "Назад", "Вернуться к сцене", bold: false) { [unowned self] in player.ui.visual.toggleGallery() }
        }
    }
}
