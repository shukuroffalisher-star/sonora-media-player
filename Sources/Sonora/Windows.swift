import AppKit

let gap: CGFloat = 4
private let pull: CGFloat = 26

enum Side { case main, list, video, other }

/// Где окно должно стоять, если оно примагничено. Ось Y вверх, как у macOS.
func dockedFrame(_ side: Side, main: CGRect, height: CGFloat) -> CGRect {
    CGRect(x: main.minX, y: side == .video ? main.maxY + gap : main.minY - gap - height, width: main.width, height: height)
}

/// Окно тащат: прилипнуть или оторваться?
func sticks(_ side: Side, main: CGRect, window: CGRect) -> Bool {
    // сравниваем края, которыми окна соприкасаются
    let distance = side == .video ? window.minY - gap - main.maxY : window.maxY + gap - main.minY
    return abs(distance) < pull && window.minX < main.maxX && window.maxX > main.minX
}

final class Window: NSWindow {
    var closing: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    // прилипшие окна ставим точно, система их не поправляет
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    override func performClose(_ sender: Any?) { closing?() }
    override func close() { orderOut(nil) }

    static func make(_ title: String, _ size: NSSize, buttons: Bool) -> Window {
        let w = Window(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        w.title = title
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.isRestorable = false
        w.animationBehavior = .none
        if !buttons { for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true } }
        return w
    }
}

/// Корень окна: принимает файлы и ссылки, которые бросают мышью.
final class Root: NSView {
    unowned let player: Player
    var resized: (() -> Void)?
    private var hint: Hint?
    init(_ player: Player) {
        self.player = player
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL, .URL, .string])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        resized?()
    }

    private final class Hint: Canvas {
        override func paint(_ p: Painter) {
            p.fill(bounds, 0, p.look.display.fade(0.88))
            p.outline(bounds.insetBy(dx: 12, dy: 12), 12, p.look.accent, 1.5)
            p.text(L("Отпустите, чтобы добавить"), bounds.mid, p.bold(16), p.look.text, .center, max: bounds.width - 40)
        }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        guard good(i) else { return [] }
        let h = Hint(frame: bounds)
        h.look = Look(player.state.settings)
        h.autoresizingMask = [.width, .height]
        addSubview(h)
        hint = h
        return .copy
    }
    override func draggingExited(_ i: NSDraggingInfo?) { off() }
    override func draggingEnded(_ i: NSDraggingInfo) { off() }
    private func off() {
        hint?.removeFromSuperview()
        hint = nil
    }
    private func good(_ i: NSDraggingInfo) -> Bool {
        i.draggingPasteboard.canReadObject(forClasses: [NSURL.self]) || i.draggingPasteboard.string(forType: .string).map { !findLinks($0).isEmpty } == true
    }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        off()
        let board = i.draggingPasteboard
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            player.add(files.map(\.path))
            return true
        }
        let text = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first?.absoluteString ?? board.string(forType: .string) ?? ""
        return player.addLinks(text)
    }
}

/// Плейлист или видео: окно, которое прилипает к плееру.
class Panes: NSObject, NSWindowDelegate {
    unowned let player: Player
    let window: Window
    let root: Root
    let side: Side
    private var held: (mouse: CGPoint, frame: CGRect)?
    var full: Bool { window.styleMask.contains(.fullScreen) }
    /// Идёт раскрытие на весь экран или обратно: окно не трогаем.
    var flying = false

    init(_ player: Player, _ side: Side, _ title: String) {
        (self.player, self.side) = (player, side)
        window = Window.make(title, NSSize(width: 460, height: 210), buttons: false)
        root = Root(player)
        super.init()
        window.contentView = root
        window.delegate = self
        window.isMovable = false
        window.closing = { [unowned self] in hide() }
        window.collectionBehavior = side == .video ? [.fullScreenPrimary] : [.fullScreenNone]
        window.minSize = NSSize(width: 300, height: 170)
        root.resized = { [unowned self] in layout() }
    }

    var panel: Panel {
        get { side == .video ? player.state.videoWindow : player.state.playlistWindow }
        set { if side == .video { player.state.videoWindow = newValue } else { player.state.playlistWindow = newValue } }
    }
    var open: Bool { panel.open }
    var wanted: Bool { open }
    var visible: Bool { window.isVisible && window.occlusionState.contains(.visible) }

    func layout() {}
    func refresh() {
        window.backgroundColor = side == .video ? .black : Look(player.state.settings).body
    }
    /// Высота, если окно прилипло.
    func dockedHeight(_ width: CGFloat) -> CGFloat { panel.size[1] }

    func toggle() { open ? hide() : show() }
    func show() {
        panel.open = true
        sync()
        player.save()
    }
    func hide() {
        if full { return window.toggleFullScreen(nil) }
        panel.open = false
        sync()
        player.save()
    }

    /// Приводит окно к тому, что записано в настройках.
    func sync() {
        guard !full && !flying else { return }
        if !wanted {
            detach()
            if window.isVisible { window.orderOut(nil) }
            return
        }
        place()
        if !window.isVisible { window.orderFront(nil) }
        if panel.docked { attach() } else { detach() }
        refresh()
    }

    func place() {
        guard !full && !flying else { return }
        let main = player.ui.main.frame
        if panel.docked {
            let f = dockedFrame(side, main: main, height: dockedHeight(main.width))
            if window.frame != f { window.setFrame(f, display: true) }
        } else if !window.isVisible {
            window.setFrame(visiblePlace(fromTop(panel.pos, NSSize(width: panel.size[0], height: panel.size[1]))), display: true)
        }
    }

    func attach() {
        guard window.parent == nil, player.ui.main.isVisible, window.isVisible, !full, !flying else { return }
        player.ui.main.addChildWindow(window, ordered: .above)
    }
    func detach() { window.parent?.removeChildWindow(window) }

    func remember() {
        guard !full, !flying, window.isVisible, !panel.docked else { return }
        let f = window.frame
        panel.pos = toTop(f)
        panel.size = [f.width, f.height]
    }

    // MARK: полоса окна

    /// Полоса, за которую таскают окно. Двойной щелчок отрывает его или возвращает к плееру.
    func titleBar(_ v: Canvas, _ p: Painter, _ r: CGRect, _ title: String, right: CGFloat = 26) {
        let hint = panel.docked ? L("Тащите, чтобы оторвать. Двойной щелчок тоже отрывает") : L("Тащите, чтобы передвинуть. Двойной щелчок возвращает к плееру")
        v.area(Area(id: "bar", rect: r, hint: hint, double: { [unowned self] in flip() }, drag: { [unowned self] phase, _, _ in drag(phase) }))
        p.text(title, r.mid, p.bold(11), p.look.dim, .center, max: r.width - 2 * right)
        v.round(p, P(r.minX + 18, r.midY), 10, .remove, L("Закрыть окно")) { [unowned self] in hide() }
    }

    func flip() {
        guard !full else { return }
        panel.docked.toggle()
        if !panel.docked {
            detach()
            window.setFrame(visiblePlace(window.frame.offsetBy(dx: 40, dy: side == .video ? 40 : -40)), display: true, animate: false)
            remember()
        }
        sync()
        player.save()
    }

    func drag(_ phase: Phase, mouse: CGPoint = NSEvent.mouseLocation) {
        guard !full else { return }
        switch phase {
        case .began: held = (mouse, window.frame)
        case .moved:
            guard let held else { return }
            let by = mouse - held.mouse
            if window.parent != nil && hypot(by.x, by.y) < 4 { return }
            detach()
            var f = held.frame.offsetBy(dx: by.x, dy: by.y)
            let main = player.ui.main.frame
            let stick = sticks(side, main: main, window: f)
            if stick { f.origin = dockedFrame(side, main: main, height: f.height).origin }
            panel.docked = stick
            window.setFrameOrigin(f.origin)
        case .ended:
            guard held != nil else { return }
            held = nil
            remember()
            sync()
            player.save()
        }
    }

    // MARK: размер мышью

    func windowWillStartLiveResize(_ n: Notification) { if panel.docked { detach() } }
    func windowDidEndLiveResize(_ n: Notification) {
        if panel.docked && !full {
            panel.size = [window.frame.width, window.frame.height]
            player.ui.follow()
            sync()
        } else { remember() }
        player.save()
    }
    func windowWillResize(_ w: NSWindow, to s: NSSize) -> NSSize {
        guard panel.docked, !full, window.inLiveResize else { return s }
        // плейлист меняет только высоту, ширина у связки общая
        return NSSize(width: window.frame.width, height: s.height)
    }
    func windowDidMove(_ n: Notification) { if held == nil && !panel.docked { remember() } }
}

/// Все окна программы: появление, прилипание, часы перерисовки.
final class Windows: NSObject, NSWindowDelegate {
    unowned let player: Player
    let main: Window
    let face: PlayerView
    private(set) lazy var list = ListWindow(player)
    private(set) lazy var video = VideoWindow(player)
    private(set) lazy var visual = VisualWindow(player)
    private(set) lazy var equalizer = EqualizerWindow(player)
    private(set) lazy var settings = SettingsWindow(player)
    private(set) lazy var tips = TipsWindow(player)
    private(set) lazy var calm = CalmWindow(player)
    private(set) lazy var about = AboutWindow(player)
    private(set) lazy var welcome = WelcomeWindow(player)
    private var timer: Timer?
    private var hadPicture = false
    private static let counting = ProcessInfo.processInfo.environment["SONORA_STATS"] != nil
    private var turned: CGFloat = 0
    private var ready = false

    var zoom: CGFloat { CGFloat(player.state.settings.zoom) }

    init(_ player: Player) {
        self.player = player
        main = Window.make("Sonora Media Player", NSSize(width: 460, height: 178), buttons: true)
        face = PlayerView(player)
        super.init()
        let root = Root(player)
        main.contentView = root
        face.autoresizingMask = [.width, .height]
        root.addSubview(face)
        main.delegate = self
        main.collectionBehavior = [.fullScreenNone]
        main.standardWindowButton(.zoomButton)?.isEnabled = false
        main.closing = { NSApp.terminate(nil) }
    }

    func start() {
        let s = player.state.settings
        let width = s.width > 0 ? CGFloat(s.width) : s.kind.size.usual
        fit(width: width)
        let place = player.state.mainPlace ?? [120, 90]
        main.setFrame(visiblePlace(fromTop(place, main.frame.size)), display: true)
        applyLook()
        main.makeKeyAndOrderFront(nil)
        ready = true
        list.sync()
        levels()
        beat()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.screensChanged() }
        NSApp.addObserver(self, forKeyPath: "effectiveAppearance", context: nil)
    }

    override func observeValue(forKeyPath k: String?, of o: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        // своё же присвоение темы тоже приходит сюда: без сравнения вышел бы вечный круг
        DispatchQueue.main.async { [self] in if Look(player.state.settings) != face.look { applyLook() } }
    }

    // MARK: перерисовка

    /// Пока играет и окно видно, рисуем часто; в тишине почти не просыпаемся.
    private func beat() {
        let busy = player.playing || !player.meter.still || player.busy
        let seen = main.occlusionState.contains(.visible)
        let pace = player.ab != .off ? 0.02 : busy && seen ? (NSApp.isActive ? 1.0 / 30 : 1.0 / 20) : 0.25
        asked = now() + pace
        let t = Timer(timeInterval: pace, repeats: false) { [weak self] _ in self?.tick() }
        t.tolerance = pace * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private var late = 0.0, asked = 0.0, told = now()
    /// SONORA_STATS=1 печатает, сколько кадров потеряно и на сколько опаздывало окно.
    private func stats() {
        late = max(late, now() - asked)
        guard now() - told > 5 else { return }
        told = now()
        let line = String(format: "место %.2f опоздание окна %.0f мс, декодер пропустил %d", player.position, late * 1000, player.engine.deck?.dropped ?? 0)
        late = 0
        video.metrics { print(line, $0) }
    }

    private func tick() {
        if Self.counting { stats() }
        player.tick()
        let seen = main.occlusionState.contains(.visible)
        let moving = player.playing || !player.meter.still
        if moving && (seen || visual.wantsMeter) { player.measure() }
        if seen && (moving || player.sleep != nil || player.busy || !player.message.isEmpty || wasMessage) { face.needsDisplay = true }
        wasMessage = !player.message.isEmpty
        video.tick()
        list.beat()
        visual.tick()
        beat()
    }
    private var wasMessage = false

    /// Что-то изменилось: показать во всех окнах.
    func refresh() {
        guard ready else { return }
        face.needsDisplay = true
        list.refresh()
        video.refresh()
    }

    func applyLook() {
        let s = player.state.settings, l = Look(s)
        let wanted: NSAppearance.Name? = s.mode == .system ? nil : s.mode == .light ? .aqua : .darkAqua
        if NSApp.appearance?.name != wanted { NSApp.appearance = wanted.flatMap(NSAppearance.init) }
        face.look = l
        face.zoom = zoom
        face.hints = s.hints
        face.frame = main.contentView!.bounds
        main.backgroundColor = l.body
        [equalizer, settings, tips, about, calm, welcome].forEach { $0.restyle() }
        visual.refresh()
        refresh()
    }

    /// После любой настройки. Вид и масштаб меняют размер окна.
    func applySettings() {
        let s = player.state.settings
        let size = NSSize(width: s.kind.size.least * zoom, height: s.kind.size.height * zoom)
        if main.contentMinSize != size {
            let kindChanged = main.contentMinSize.height / main.contentMinSize.width != size.height / size.width
            let width = kindChanged ? s.kind.size.usual : main.frame.width / face.zoom
            fit(width: width)
        }
        player.usePrefs()
        applyLook()
        player.save()
    }

    func step(zoom up: Bool) {
        let now = player.state.settings.zoom
        if let z = up ? zooms.first(where: { $0 > now + 0.01 }) : zooms.last(where: { $0 < now - 0.01 }) {
            player.state.settings.zoom = z
            applySettings()
        }
    }

    /// Подгоняет окно плеера под вид и масштаб, левый верхний угол на месте.
    private func fit(width: CGFloat) {
        let k = player.state.settings.kind.size
        let w = min(max(width, k.least), 1600) * zoom, h = k.height * zoom
        main.contentMinSize = NSSize(width: k.least * zoom, height: h)
        main.contentMaxSize = NSSize(width: 1600 * zoom, height: h)
        let f = main.frame
        let docks = [list, video].filter { $0.panel.docked && $0.window.isVisible }
        if ready { docks.forEach { $0.detach() } }
        main.setFrame(NSRect(x: f.minX, y: f.maxY - h, width: w, height: h), display: true)
        face.zoom = zoom
        if ready { [list, video].forEach { $0.sync() } }
    }

    // MARK: окна вместе

    var level: NSWindow.Level { player.state.onTop && !video.full && !video.flying && !visual.full ? .floating : .normal }
    func levels() {
        // над фильмом на весь экран плееру делать нечего
        let level = level
        for w in [main, list.window, video.window, visual.window, equalizer.window, settings.window, tips.window, about.window, calm.window, welcome.window] where w.level != level && !w.styleMask.contains(.fullScreen) { w.level = level }
    }

    /// Щёлкнули по одному окну: поднимаем все.
    func raise() {
        for w in NSApp.orderedWindows.reversed() where w is Window && w.isVisible && w.parent == nil && !w.isMiniaturized { w.orderFront(nil) }
        NSApp.keyWindow?.orderFront(nil)
    }

    func dragMain(_ e: NSEvent) {
        if e.type == .leftMouseDown { main.performDrag(with: e) }
    }

    /// Связка меняет размер вместе.
    func follow() { [list, video].forEach { if $0.panel.docked && $0.window.isVisible { $0.place() } } }

    func windowWillStartLiveResize(_ n: Notification) { [list, video].forEach { if $0.panel.docked { $0.detach() } } }
    func windowDidResize(_ n: Notification) { if main.inLiveResize { follow() } }
    func windowDidEndLiveResize(_ n: Notification) {
        [list, video].forEach { $0.sync() }
        rememberPlaces()
        player.save()
    }
    func windowDidMove(_ n: Notification) { if ready { player.state.mainPlace = toTop(main.frame) } }
    func windowDidDeminiaturize(_ n: Notification) { [list, video].forEach { $0.sync() } }
    func windowDidChangeOcclusionState(_ n: Notification) {
        if main.occlusionState.contains(.visible) {
            timer?.invalidate()
            face.needsDisplay = true
            beat()
        }
    }

    func rememberPlaces() {
        player.state.mainPlace = toTop(main.frame)
        player.state.settings.width = Double(main.frame.width / zoom)
        list.remember()
        video.remember()
    }

    private func screensChanged() {
        let f = visiblePlace(main.frame)
        if f != main.frame { main.setFrame(f, display: true) }
        for p in [list, video] as [Panes] where p.window.isVisible {
            if p.panel.docked { p.place() } else { p.window.setFrame(visiblePlace(p.window.frame), display: true) }
        }
    }

    // MARK: видео

    /// Файл или страница открылись. Новое видео само показывает своё окно.
    func picture(had: Bool) {
        let has = player.hasPicture
        if has && !hadPicture { player.state.videoWindow.open = true }
        let appeared = has && !hadPicture
        hadPicture = has
        video.attachPicture()
        if has { makeRoom() }
        if appeared {
            if player.state.settings.autoFull && !video.full { DispatchQueue.main.async { self.toggleFull() } }
        }
        refresh()
    }

    func pictureGone() {
        hadPicture = false
        video.attachPicture()
    }

    func showVideoIfHidden() {
        if player.web != nil && !video.open { video.show() }
    }

    func toggleFull() {
        guard player.hasPicture else {
            player.message = L("Сейчас нет видео")
            face.needsDisplay = true
            return
        }
        video.toggleFull()
    }

    /// Видео встаёт над плеером, список под ним: сдвигаем связку, чтобы всё влезло на экран.
    private func makeRoom() {
        guard video.panel.docked, video.open, !video.full, let screen = main.screen?.visibleFrame else { return }
        let below = list.open && list.panel.docked ? CGFloat(list.panel.size[1]) + gap : 0
        let above = video.dockedHeight(main.frame.width) + gap
        var y = main.frame.minY
        y = max(y, screen.minY + below + 2)
        y = min(y, screen.maxY - above - main.frame.height)
        if y != main.frame.minY { main.setFrameOrigin(P(main.frame.minX, y)) }
        [list, video].forEach { $0.sync() }
    }

    // MARK: ввод

    /// Прокрутка над плеером и видео.
    func scroll(_ turn: CGFloat, _ e: NSEvent) {
        if abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) { return }
        turned += turn
        let steps = turned.rounded(.towardZero)
        if steps == 0 { return }
        turned -= steps
        let s = player.state.settings
        switch s.wheel {
        case .volume: player.change(volume: Double(steps) * min(s.volumeStep, 0.05))
        case .seek: player.jump(by: Double(steps) * s.step)
        case .nothing: break
        }
    }

    /// Динамик выключает звук, полоска меняет громкость.
    func volume(_ v: Canvas, _ p: Painter, _ r: CGRect) {
        let l = p.look, now = CGFloat(player.state.volume)
        let hint = player.state.settings.fill(player.silent ? L("Включить звук ({mute})") : L("Выключить звук ({mute})"))
        v.round(p, P(r.minX + 8, r.midY), 11, now <= 0 ? .muted : .speaker, hint, label: L("Звук")) { [unowned self] in player.mute() }
        let track = CGRect(r.minX + 24, r.minY, r.maxX, r.maxY)
        let x = track.minX + track.width * now
        let groove = CGRect(x: track.minX, y: track.midY - 1.5, width: track.width, height: 3)
        p.fill(groove, 2, l.idle)
        p.fill(CGRect(groove.minX, groove.minY, x, groove.maxY), 2, l.kind == .future ? l.accent : l.text)
        p.dot(P(x, track.midY), v.hover("volume") || v.pressed == "volume" ? 6 : 4.5, l.text)
        let percent = "\(Int((now * 100).rounded()))%"
        v.area(Area(id: "volume", rect: track.insetBy(dx: -5, dy: 0), label: L("Громкость"), hint: L("Громкость \(percent)"), role: .slider, value: percent, drag: { [unowned self] phase, at, _ in
            player.set(volume: Double((at.x - track.minX) / track.width))
            if phase == .ended { player.save() }
        }, adjust: { [unowned self] d in player.change(volume: d * 0.05) }))
    }

    /// Клавиши работают в любом из окон. Возвращает, забрали ли мы нажатие.
    func key(_ e: NSEvent) -> Bool {
        if settings.catching(e) { return true }
        let w = e.window ?? NSApp.keyWindow
        if w?.attachedSheet != nil || !(w is Window) { return false }
        // пока набирают текст, клавиши не наши
        if w?.firstResponder is NSText { return false }
        let inPage = (w?.firstResponder as? NSView).map { v in player.web.map { v.isDescendant(of: $0.view) } ?? false } ?? false
        let flags = e.modifierFlags.intersection([.command, .control, .option])
        if !flags.isEmpty { return false }
        if visual.greets(w) && [36, 53, 76].contains(e.keyCode) { visual.greet(false); return true }
        if e.keyCode == 53 {
            if inPage && player.web?.view.fullscreenState != .notInFullscreen { return false }
            if video.full && w === video.window { video.toggleFull(); return true }
            if visual.full && w === visual.window { visual.toggleFull(); return true }
            for x in [settings, tips, about, equalizer, calm, welcome] where x.window === w { x.hide(); return true }
            return false
        }
        if inPage { return false }
        let once = !e.isARepeat
        switch e.keyCode {
        case 51, 117:
            if once { player.remove(player.marked) }
            return true
        case 36, 76:
            if once, let i = player.marked.first { player.play(i) }
            return true
        default: break
        }
        guard let a = player.state.settings.action(e.keyCode) else { return false }
        // долгое нажатие повторяет только плавные действия
        if once || [.forward, .back, .louder, .quieter].contains(a) { player.act(a, shift: e.modifierFlags.contains(.shift)) }
        return true
    }
}

// MARK: координаты от верха экрана, как их хранили раньше

private var top: CGFloat { NSScreen.screens.first?.frame.maxY ?? 900 }
func fromTop(_ p: [Double], _ s: NSSize) -> NSRect { NSRect(x: p[0], y: top - p[1] - s.height, width: s.width, height: s.height) }
func toTop(_ f: NSRect) -> [Double] { [f.minX, top - f.maxY] }

/// Монитор могли отключить: окно за краем возвращаем туда, где его видно.
func visiblePlace(_ f: NSRect) -> NSRect {
    let bar = NSRect(x: f.minX + 20, y: f.maxY - 20, width: max(f.width - 40, 20), height: 16)
    if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(bar).width > 60 && $0.visibleFrame.intersects(bar) }) { return f }
    guard let s = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return f }
    let size = NSSize(width: min(f.width, s.width), height: min(f.height, s.height))
    return NSRect(x: min(max(f.minX, s.minX + 20), s.maxX - size.width - 20), y: min(max(f.minY, s.minY + 20), s.maxY - size.height - 20), width: size.width, height: size.height)
}
