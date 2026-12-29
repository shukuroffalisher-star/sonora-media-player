import AVFoundation
import AppKit
import UniformTypeIdentifiers

/// Окно визуализации и Ambient mode.
final class VisualWindow: NSObject, NSWindowDelegate {
    unowned let player: Player
    let window: Window
    private let root: Root
    let drawing = VisualView()
    private let picture = PictureView()
    private let album = AlbumView()
    private let aerial = AerialView()
    private let greeting: GreetingView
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
        window = Window.make(L("Визуализация"), NSSize(width: 720, height: 405), buttons: false)
        root = Root(player)
        bars = BarsView(player)
        gallery = GalleryView(player)
        greeting = GreetingView(player)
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
        greeting.isHidden = true
        greeting.done = { [unowned self] in greet(false) }
        [drawing, picture, album, aerial, shade, bars, scroll, greeting].forEach(root.addSubview)
        root.resized = { [unowned self] in layout() }
        drawing.source = { [unowned player] in
            // главное окно, если его не видно, почти спит: уровни считаем сами на каждый кадр
            player.measure()
            return (player.meter, player.playing ? player.engine.tap.samples(at: player.engine.position) : [Float](repeating: 0, count: 2048))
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
        if a {
            player.scenes.refresh()
            if watcher == nil { watcher = Aerials.watch { [weak self] in self?.rescan() } }
            rescan()
        }
        if a && !greeted && player.state.settings.greeting {
            greeted = true
            // сначала картина, через несколько секунд приветствие
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self else { return }
                if open && ambient { greet(true) } else { greeted = false }
            }
        } else if !a { greet(false) }
        play()
        refresh()
        player.ui.refresh()
    }
    func hide() {
        if full { return toggleFull() }
        window.orderOut(nil)
        greet(false)
        play()
        player.ui.refresh()
    }

    /// Приветствие: один раз за запуск, при первом входе.
    private var greeted = false
    func greets(_ w: NSWindow?) -> Bool { w === window && !greeting.isHidden }
    func greet(_ on: Bool) {
        if on {
            greeting.isHidden = false
            greeting.begin()
            window.makeFirstResponder(greeting)
        } else if !greeting.isHidden {
            greeting.isHidden = true
            greeting.end()
            window.makeFirstResponder(bars)
        }
        refresh()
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

    /// Что показывать: видео по кругу, фотоальбом или заставка Apple.
    enum Show: Equatable {
        case film(String), album([String]), apple(String)
    }
    private var show: Show? {
        let id = player.state.settings.ambient
        if id.hasPrefix(Aerials.mark) { return films.first { $0.id == id }.map { .apple($0.file) } }
        if id == Self.myVideos { return ownVideos.isEmpty ? nil : .film(ownVideos[turnAt % ownVideos.count]) }
        if id == Self.mine { return ownPhotos.isEmpty ? nil : .album(ownPhotos) }
        if let s = player.scenes.get(id) {
            if s.album { return s.photoFiles.isEmpty ? nil : .album(s.photoFiles) }
            return s.file.map { .film($0) }
        }
        return player.state.settings.scenes.contains(id) && exists(id) ? .film(id) : nil
    }
    private(set) lazy var films = Aerials.films()
    private var watcher: DispatchSourceFileSystemObject?
    var picking: Bool { ambient && (choosing || show == nil || failed) }

    /// Сцены, которые можно включить сразу: скачанные, свои и заставки Apple.
    var here: [(id: String, title: String)] {
        player.scenes.list.filter { $0.file != nil }.map { ($0.id, $0.name()) }
            + player.state.settings.scenes.filter(exists).map { ($0, (($0 as NSString).lastPathComponent as NSString).deletingPathExtension) }
            + (ownVideos.count > 1 ? [(Self.myVideos, L("Мои видео по очереди"))] : [])
            + (ownPhotos.isEmpty ? [] : [(Self.mine, L("Мои фотографии"))]) + films.map { ($0.id, $0.title) }
    }
    var isAlbum: Bool { if case .album = show { return true } else { return false } }
    func step(photo by: Int) { album.step(by) }
    /// Кто снял то, что сейчас на экране.
    var caption: String? {
        guard let s = player.scenes.get(player.state.settings.ambient) else { return nil }
        guard s.album else { return s.credit }
        guard let list = s.photos, list.indices.contains(album.at) else { return nil }
        return list[album.at].by
    }
    private var slide: (id: String, at: Int) = ("", 0)

    /// Включает то, что должно идти сейчас, и отпускает лишнее.
    func play() {
        let on = visible && ambient
        let scene = player.scenes.get(player.state.settings.ambient)
        // звуки природы слышны, пока сцена открыта, даже за другими окнами
        player.engine.nature(open && ambient && show != nil ? scene?.soundFile : nil, player.state.settings.nature)
        drawing.isPaused = !(visible && !ambient)
        drawing.preferredFramesPerSecond = player.state.settings.visualFps
        drawing.kind = player.state.settings.visual
        let now = on ? show : nil, id = player.state.settings.ambient
        if case .album(let files) = now {
            album.pace = player.state.settings.photoPace
            if other != now { album.start(files, from: slide.id == id ? slide.at : 0) }
        } else if case .album = other { slide = (otherId, album.stop()) }
        album.changed = { [unowned self] in bars.needsDisplay = true }
        if case .apple(let file) = now { if other != now { aerial.start(file) } } else { aerial.stop() }
        (other, otherId) = (now, id)
        guard case .film(let path) = now else {
            if deck != nil { place = size.width > 0 ? position : 0 }
            rest()
            if now != nil { failed = false }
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
                self.picture.renew(again ? 0.3 : 1.2)
                self.size = shape.size
                self.turn = shape.turn
                self.start(deck, media.duration > 1 ? from.truncatingRemainder(dividingBy: media.duration) : 0)
                self.waitTurn(media.duration - from)
                self.layout()
                self.refresh()
            }
        }
    }
    private var other: Show?, otherId = ""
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

    /// Свои видео одно за другим, потом снова с первого.
    static let myVideos = "own-videos"
    var ownVideos: [String] { player.state.settings.scenes.filter(exists) }
    private var turnAt = 0, turnTimer: Timer?
    private func waitTurn(_ seconds: Double) {
        turnTimer?.invalidate()
        guard player.state.settings.ambient == Self.myVideos, ownVideos.count > 1, seconds > 0 else { return }
        turnTimer = Timer.scheduledTimer(withTimeInterval: max(seconds, 1), repeats: false) { [weak self] _ in
            guard let self, player.state.settings.ambient == Self.myVideos else { return }
            guard visible else { return waitTurn(5) }
            turnAt += 1
            play()
        }
    }

    /// Свои фотографии идут одним альбомом.
    static let mine = "own-photos"
    private(set) lazy var ownPhotos = AlbumView.photos(player.state.settings.photos)
    func addPhotos(folder: Bool) {
        let list = Player.pickMany(folder ? [] : [.image], folders: folder)
        if list.isEmpty { return }
        for f in list where !player.state.settings.photos.contains(f) { player.state.settings.photos.append(f) }
        ownPhotos = AlbumView.photos(player.state.settings.photos)
        if !ownPhotos.isEmpty { set(scene: Self.mine) } else { player.save() }
        player.ui.settings.refresh()
    }
    func forgetPhotos() {
        player.state.settings.photos = []
        ownPhotos = []
        player.save()
        play()
        refresh()
        player.ui.settings.refresh()
    }
    func paceItems() -> [NSMenuItem] {
        paces.map { s in
            Item(paceName(s), on: player.state.settings.photoPace == s) { [unowned self] in
                player.state.settings.photoPace = s
                player.save()
                play()
                refresh()
                player.ui.settings.refresh()
            }
        }
    }
    /// macOS докачала заставку, или в папке с фотографиями что-то сменилось.
    func rescan() {
        let new = Aerials.films(), photos = AlbumView.photos(player.state.settings.photos)
        if new == films && photos == ownPhotos { return }
        (films, ownPhotos) = (new, photos)
        gallery.reload()
        play()
        refresh()
        player.ui.settings.scenesChanged()
    }

    func addScene() {
        let list = Player.pickMany(videoTypes.compactMap { UTType(filenameExtension: $0) }, folders: false)
        guard let first = list.first else { return }
        for f in list where !player.state.settings.scenes.contains(f) { player.state.settings.scenes.append(f) }
        set(scene: first)
        player.ui.settings.refresh()
    }

    // MARK: вид

    private func layout() {
        let b = root.bounds
        for v in [drawing, picture, album, aerial, shade, bars, greeting] as [NSView] { v.frame = b }
        picture.fit(size, turn: turn, mirror: false, crop: 1, whole: false)
        let side = max(18, b.width * 0.06)
        scroll.frame = NSRect(x: side - 6, y: 40, width: b.width - 2 * side + 12, height: max(b.height - 46, 0))
        gallery.fit(scroll.frame.width - 12)
    }

    func refresh() {
        let l = Look(player.state.settings).darkly
        for v in [bars, gallery, greeting] as [Canvas] { (v.look, v.hints) = (l, player.state.settings.hints) }
        drawing.isHidden = ambient
        picture.isHidden = !ambient
        album.isHidden = !(ambient && isAlbum)
        if case .apple = show { aerial.isHidden = !ambient } else { aerial.isHidden = true }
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
        [(0, L("Авто, для этого Mac \(heightName(bestHeight))")), (1080, L("1080p, экономно")), (1440, "1440p"), (2160, "4K")].map { v, n in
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
        return q == 0 ? L("авто, \(heightName(bestHeight))") : heightName(q)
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
        round(p, P(18, 16), 10, .remove, L("Закрыть окно")) { o.hide() }
        pill(p, right: P(top.maxX - 8, 16), o.full ? .shrink : .expand, o.full ? L("Свернуть") : L("На весь экран"), o.full ? L("Выйти из полного экрана (Esc)") : L("На весь экран (или двойной щелчок)")) { o.toggleFull() }
        let a = pill(p, right: P(min(top.midX + 98, top.maxX - 140), 16), nil, "Ambient mode", L("Тёмные спокойные сцены под вашу музыку (⌘5)"), lit: o.ambient) { if !o.ambient { o.show(ambient: true) } }
        pill(p, right: P(a.minX - 4, 16), nil, L("Визуализация"), L("Рисует саму музыку (⌘4)"), lit: !o.ambient) { if o.ambient { o.show(ambient: false) } }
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
        round(p, P(20, y), 11, .previous, L("Предыдущая картинка")) { pick(at - 1) }
        let name = names[at], w = max((name as NSString).size(withAttributes: [.font: p.bold(11)]).width + 16, 96)
        let box = CGRect(x: 36, y: y - 11, width: min(w, 190), height: 22)
        p.fill(box, 6, hover("name") ? p.look.hover : p.look.raised)
        p.text(name, box.mid, p.bold(11), p.look.text, .center, max: box.width - 10)
        area(Area(id: "name", rect: box, label: name, hint: L("Выбрать картинку"), menu: { popup(names.enumerated().map { i, n in Item(n, on: i == at) { pick(i) } }) }, opens: true))
        round(p, P(box.maxX + 16, y), 11, .next, L("Следующая картинка")) { pick(at + 1) }
        guard o.ambient else { return }
        var x = box.maxX + 34
        func add(_ text: String, _ hint: String, _ click: @escaping () -> Void) {
            let wide = (text as NSString).size(withAttributes: [.font: p.regular(11.5)]).width + 16
            guard x + wide < r.maxX - 8 else { return }
            pill(p, right: P(x + wide, y), nil, text, hint, bold: false, click)
            x += wide + 5
        }
        add(L("Все сцены"), L("Видео, фотографии, заставки Apple и своё видео")) { o.toggleGallery() }
        if let by = o.caption { p.text(by, P(12, r.minY - 14), p.regular(11), NSColor(white: 1, alpha: 0.75), max: bounds.width - 24) }
        if o.isAlbum { add(L("Следующий снимок"), L("Снимки меняются и сами")) { o.step(photo: 1) } }
        add(L("Фоновые звуки"), L("Дождь, прибой, космос и тихая музыка: 26 звуков (⌘6)")) { [unowned self] in player.ui.calm.toggle() }
        if let own = s.scenes.firstIndex(of: s.ambient) {
            add(L("Убрать"), L("Убрать эту сцену из списка. Файл останется")) { [unowned self] in
                player.state.settings.scenes.remove(at: own)
                o.set(scene: o.here.first?.id ?? "")
            }
        }
        slider(p, &x, y, L("Темнее"), s.dim / 0.8, L("Приглушить картинку, чтобы отдыхали глаза")) { [unowned self] v in
            player.state.settings.dim = v * 0.8
            o.refresh()
        }
        if player.scenes.get(s.ambient)?.soundFile != nil {
            slider(p, &x, y, L("Звук сцены"), s.nature, L("Треск огня, дождь или прибой поверх музыки")) { [unowned self] v in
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

/// Выбор сцен: видео по полкам, фотоальбомы и заставки Apple.
final class GalleryView: Canvas {
    enum Tab: Int, CaseIterable { case video, photo, apple }
    unowned let player: Player
    /// Свой заголовок и кнопки: в окне Ambient mode, но не в настройках.
    var heading = false
    private(set) var tab = Tab.video
    private var apple: [String: CGImage] = [:], loadingApple = false
    /// Кадры своих видео и те, о которых уже спросили.
    private var ownFrames: [String: CGImage] = [:], asked: Set<String> = []
    var changedSize: (() -> Void)?

    init(_ p: Player) {
        player = p
        super.init(frame: .zero)
        let id = p.state.settings.ambient
        tab = id.hasPrefix(Aerials.mark) ? .apple : id == VisualWindow.mine ? .photo : p.scenes.get(id)?.album == true ? .photo : .video
    }
    required init?(coder: NSCoder) { fatalError() }

    private struct Card {
        var id: String, title: String, credit: String? = nil, image: CGImage? = nil, here: Bool, want: [Scene.File], own = false
    }
    private var sections: [(name: String, cards: [Card])] {
        let q = player.state.settings.quality
        func card(_ s: Scene) -> Card { Card(id: s.id, title: s.name(), credit: s.credit, image: player.scenes.previews[s.id], here: s.file != nil, want: s.missing(q)) }
        let list = player.scenes.list
        switch tab {
        case .video:
            let films = list.filter { !$0.album }
            let known = shelves.map { shelf in (shelf.name, films.filter { $0.group == shelf.id }.map(card)) }
            let rest = films.filter { s in !shelves.contains { $0.id == s.group } }.map(card)
            let own = player.state.settings.scenes.filter(exists).map { Card(id: $0, title: (($0 as NSString).lastPathComponent as NSString).deletingPathExtension, image: ownFrames[$0], here: true, want: [], own: true) }
            let turns = own.count > 1 ? [Card(id: VisualWindow.myVideos, title: L("Мои видео по очереди"), image: ownFrames[own[0].id], here: true, want: [], own: true)] : []
            return ([(L("Своё видео"), turns + own)] + known + [(L("Другие сцены"), rest)]).filter { !$0.1.isEmpty }
        case .photo:
            let photos = player.ui.visual.ownPhotos
            let own = photos.isEmpty ? [] : [Card(id: VisualWindow.mine, title: L("Мои фотографии: \(photos.count)"), image: apple[VisualWindow.mine], here: true, want: [], own: true)]
            return [(L("Свои"), own), (L("Готовые альбомы"), list.filter(\.album).map(card))].filter { !$0.1.isEmpty }
        case .apple: return [("", player.ui.visual.films.map { Card(id: $0.id, title: $0.title, credit: nil, image: apple[$0.id], here: true, want: []) })].filter { !$0.1.isEmpty }
        }
    }

    private func columns(_ w: CGFloat) -> (Int, CGFloat) {
        let n = max(Int((w + 14) / 214), 1)
        return (n, (w - 14 * CGFloat(n - 1)) / CGFloat(n))
    }
    private static let foot: CGFloat = 44
    private var top: CGFloat { heading ? 94 : 38 }
    func height(_ w: CGFloat) -> CGFloat {
        let (n, side) = columns(w), all = sections
        let cards = all.reduce(CGFloat(0)) { h, s in h + (s.name.isEmpty ? 0 : 30) + CGFloat((s.cards.count + n - 1) / n) * (side * 0.5625 + Self.foot + 14) }
        return top + cards + (player.scenes.error != nil || all.isEmpty ? 30 : 0) + (tab == .apple ? 30 : 0) + (heading ? 44 : 0)
    }
    func fit(_ w: CGFloat) {
        let size = NSSize(width: max(w, 10), height: max(height(max(w, 10)), enclosingScrollView?.contentSize.height ?? 0))
        if frame.size != size { setFrameSize(size) }
        needsDisplay = true
    }
    private func turn(to t: Tab) {
        tab = t
        if t == .apple { player.ui.visual.rescan() }
        loadApple()
        if heading { fit(bounds.width) } else { changedSize?() }
        needsDisplay = true
    }
    /// Список заставок или своих фотографий сменился.
    func reload() {
        loadingApple = false
        needsDisplay = true
    }
    private func loadApple() {
        if loadingApple { return }
        loadingApple = true
        let films = player.ui.visual.films, mine = player.ui.visual.ownPhotos.first
        DispatchQueue.global(qos: .userInitiated).async {
            let list = (films.map { ($0.id, $0.picture) } + [(VisualWindow.mine, mine)]).compactMap { id, f in f.flatMap { AlbumView.load($0, side: 640) }.map { (id, $0) } }
            DispatchQueue.main.async { [weak self] in
                self?.apple = Dictionary(list) { a, _ in a }
                self?.needsDisplay = true
            }
        }
    }

    private func loadOwn() {
        for f in player.ui.visual.ownVideos where asked.insert(f).inserted {
            // файл закроется сам, как только кадр готов
            Stills(f, side: 640).ask(2) { [weak self] image in
                self?.ownFrames[f] = image
                self?.needsDisplay = true
            }
        }
    }

    override func paint(_ p: Painter) {
        let l = p.look, scenes = player.scenes, w = bounds.width
        if tab == .video { loadOwn() } else { loadApple() }
        var y: CGFloat = 2
        if heading {
            let sounds = pill(p, right: P(w - 2, 14), nil, player.calming ? L("Фоновые звуки играют") : L("Фоновые звуки"), L("Дождь, прибой, космос и тихая музыка: 26 звуков (⌘6)"), lit: true, height: 24) { [unowned self] in player.ui.calm.toggle() }
            p.text(L("Время расслабиться или сосредоточиться"), P(0, 12), p.bold(17), l.text, max: sounds.minX - 12)
            p.text(L("Выберите картину, включите свою музыку или фоновые звуки и разверните на весь экран."), P(0, 34), p.regular(12), l.dim, max: w)
            y = 56
        }
        var x: CGFloat = 0
        for (t, name, hint) in [(Tab.video, L("Видео"), L("Настоящая съёмка, по кругу и без стыков")), (.photo, L("Фотографии"), L("Альбомы снимков, которые медленно сменяют друг друга")), (.apple, L("Заставки Apple"), L("Те, что уже скачаны на этот Mac"))] {
            let wide = (name as NSString).size(withAttributes: [.font: p.bold(11)]).width + 16
            pill(p, right: P(x + wide, y + 13), nil, name, hint, lit: tab == t, height: 24) { [unowned self] in turn(to: t) }
            x += wide + 6
        }
        // свои видео и снимки добавляются прямо здесь, справа от вкладок
        let bar = y + 13
        switch tab {
        case .video:
            pill(p, right: P(w - 2, bar), nil, L("+ Своё видео…"), L("Любое видео с диска, тоже по кругу"), height: 24) { [unowned self] in player.ui.visual.addScene() }
        case .photo:
            let add = pill(p, right: P(w - 2, bar), nil, L("+ Папка с фото…"), L("Все снимки из папки по кругу. Новые в ней появятся сами"), height: 24) { [unowned self] in player.ui.visual.addPhotos(folder: true) }
            let some = pill(p, right: P(add.minX - 6, bar), nil, L("+ Фото…"), L("Отдельные снимки, можно несколько сразу"), height: 24) { [unowned self] in player.ui.visual.addPhotos(folder: false) }
            pill(p, right: P(some.minX - 6, bar), nil, paceName(player.state.settings.photoPace), L("Как часто меняются снимки"), height: 24, does: nil) { [unowned self] in popup(player.ui.visual.paceItems()) }
        case .apple:
            pill(p, right: P(w - 2, bar), nil, L("Скачать ещё…"), L("Настройки macOS, раздел «Обои». Скачанные сами появятся здесь"), height: 24) { Aerials.openSettings() }
        }
        y = top
        let (n, side) = columns(w), size = CGSize(width: side, height: side * 0.5625 + Self.foot), all = sections
        for (name, cards) in all {
            if !name.isEmpty {
                p.text(name, P(0, y + 10), p.bold(13), l.text)
                y += 30
            }
            for (i, c) in cards.enumerated() {
                card(p, c, CGRect(origin: CGPoint(x: CGFloat(i % n) * (side + 14), y: y + CGFloat(i / n) * (size.height + 14)), size: size))
            }
            y += CGFloat((cards.count + n - 1) / n) * (size.height + 14)
        }
        if tab == .apple {
            p.text(all.isEmpty ? L("На этом Mac пока нет скачанных заставок.") : L("Эти ролики принадлежат Apple. Sonora показывает их прямо с вашего Mac и никуда не копирует."), P(0, y + 10), p.regular(12), l.dim, max: w)
            y += 30
        } else if let e = scenes.error {
            let r = p.text(L("Не получилось: \(e)."), P(0, y + 12), p.regular(12), l.text, max: w - 100)
            pill(p, right: P(min(r.maxX + 90, w), y + 12), nil, L("Ещё раз"), L("Попробовать снова"), bold: false) { [unowned self] in player.scenes.refresh(again: true); needsDisplay = true }
            y += 30
        } else if all.isEmpty && !(tab == .photo && !scenes.asking) {
            p.text(scenes.asking ? L("Загружаю список сцен…") : L("Сцен пока нет"), P(0, y + 12), p.regular(12), l.dim)
            y += 30
        }
        guard heading else { return }
        x = 0
        func add(_ text: String, _ hint: String, _ click: (() -> Void)?, _ menu: (() -> NSMenu?)? = nil) {
            let wide = (text as NSString).size(withAttributes: [.font: p.regular(11.5)]).width + 16
            pill(p, right: P(x + wide, y + 16), nil, text, hint, bold: false, does: click, menu)
            x += wide + 6
        }
        if tab == .video {
            add(L("Качество: \(player.ui.visual.qualityName)"), L("Чем выше, тем чётче картинка и больше файл"), nil, { [unowned self] in popup(player.ui.visual.qualityItems()) })
        }
        if player.ui.visual.here.contains(where: { $0.id == player.state.settings.ambient }) {
            add(L("Назад"), L("Вернуться к сцене"), { [unowned self] in player.ui.visual.toggleGallery() })
        }
    }

    private func card(_ p: Painter, _ c: Card, _ r: CGRect) {
        let l = p.look, scenes = player.scenes, id = "scene " + c.id, over = hover(id)
        let now = c.here && player.state.settings.ambient == c.id
        let part = scenes.loading.flatMap { $0.id == c.id ? $0.part : nil }
        p.fill(r, 10, over ? l.hover : l.raised)
        let view = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - Self.foot)
        if let image = c.image {
            p.c.saveGState()
            p.c.addPath(CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil))
            p.c.clip()
            p.c.clip(to: view)
            // снимки бывают других пропорций: заполняем, лишнее обрезается
            let k = max(view.width / CGFloat(image.width), view.height / CGFloat(image.height))
            let s = CGSize(width: CGFloat(image.width) * k, height: CGFloat(image.height) * k)
            p.image(image, CGRect(x: view.midX - s.width / 2, y: view.midY - s.height / 2, width: s.width, height: s.height))
            if !c.here && !over { p.fill(view, 0, NSColor(white: 0, alpha: 0.25)) }
            p.c.restoreGState()
        }
        if now { p.outline(r, 10, l.accent, 2) }
        p.text(c.title, P(r.minX + 11, r.maxY - 29), p.bold(12), l.text, max: r.width - 22)
        let size = (c.want.reduce(0) { $0 + $1.size } + 999_999) / 1_000_000
        let state = part.map { L("\(Int($0 * 100))%, щелчок отменит") } ?? (now ? L("Выбрана") : c.here ? L("Включить") : L("Скачать, \(size) МБ"))
        p.text(state, P(r.minX + 11, r.maxY - 13), p.bold(11), now || part != nil ? l.accent : l.dim, max: r.width - 22)
        if let part { p.fill(CGRect(x: view.minX, y: view.maxY - 3, width: view.width * part, height: 3), 0, l.accent) }
        let credit = c.credit.map { "\n\($0)" } ?? "", file = !c.own && !c.id.hasPrefix(Aerials.mark)
        let hint = part != nil ? L("Скачивается. Щелчок отменит") : (!c.here ? L("Скачать и включить") : file ? L("Включить. Правый щелчок: удалить с диска") : L("Включить")) + credit
        var items: [NSMenuItem] = []
        if c.here && file {
            if let f = c.want.last, tab == .video { items.append(Item(L("Скачать в \(heightName(f.height ?? 0)), \(size) МБ")) { [unowned self] in player.scenes.download(c.id, player.state.settings.quality) }) }
            items.append(Item(L("Удалить с диска")) { [unowned self] in
                player.scenes.remove(c.id)
                player.ui.visual.play()
                player.ui.visual.refresh()
            })
        } else if c.own {
            items.append(Item(L("Убрать")) { [unowned self] in
                if c.id == VisualWindow.mine { return player.ui.visual.forgetPhotos() }
                if c.id == VisualWindow.myVideos { player.state.settings.scenes = [] }
                player.state.settings.scenes.removeAll { $0 == c.id }
                player.save()
                player.ui.visual.play()
                player.ui.visual.refresh()
            })
        }
        area(Area(id: id, rect: r, label: c.title, hint: hint, value: state, click: { [unowned self] in
            if part != nil { player.scenes.cancel() } else if c.here { player.ui.visual.set(scene: c.id) } else { player.scenes.download(c.id, player.state.settings.quality) }
        }, menu: items.isEmpty ? nil : { popup(items) }))
    }
}
