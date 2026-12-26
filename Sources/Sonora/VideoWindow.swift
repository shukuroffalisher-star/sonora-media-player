import AVFoundation
import AppKit

/// Картинка. Кадры показывает сама macOS, главный поток в этом не участвует.
final class PictureView: NSView {
    private(set) var video = PictureView.make()
    private static func make() -> AVSampleBufferDisplayLayer {
        let v = AVSampleBufferDisplayLayer()
        v.videoGravity = .resize
        v.preventsDisplaySleepDuringVideoPlayback = false
        return v
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.masksToBounds = true
        layer?.addSublayer(video)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Новой картине свой слой: в очереди прежнего ещё лежат старые кадры, и новые ждали бы за ними.
    /// Старая картина тает под новой.
    func renew(_ fade: Double) {
        let old = video
        video = Self.make()
        layer?.addSublayer(video)
        let a = CABasicAnimation(keyPath: "opacity")
        (a.fromValue, a.toValue, a.duration) = (0, 1, fade)
        a.beginTime = CACurrentMediaTime() + 0.2 // пока придут первые кадры
        a.fillMode = .backwards
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            old.flushAndRemoveImage()
            old.removeFromSuperlayer()
        }
        video.add(a, forKey: "come")
        CATransaction.commit()
    }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    /// `whole` вписывает кадр, иначе он закрывает всё, а лишнее по краям обрезается.
    func fit(_ size: CGSize, turn: Double, mirror: Bool, crop: CGFloat, whole: Bool) {
        let b = bounds
        guard size.width > 0, size.height > 0, b.width > 0 else { return }
        let side = turn.truncatingRemainder(dividingBy: 180) == 90
        let shown = side ? CGSize(width: size.height, height: size.width) : size
        let (x, y) = (b.width / shown.width, b.height / shown.height)
        var k = (whole ? min(x, y) : max(x, y)) * crop
        // почти совпало с окном: тонкие чёрные полоски по краям не нужны
        if whole && crop == 1 && abs(x - y) / max(x, y) < 0.012 { k = max(x, y) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.setAffineTransform(.identity)
        video.bounds = CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k)
        video.position = P(b.midX, b.midY)
        video.setAffineTransform(CGAffineTransform(rotationAngle: -turn * .pi / 180).scaledBy(x: mirror ? -1 : 1, y: 1))
        CATransaction.commit()
    }
}

final class VideoWindow: Panes {
    private let picture = PictureView()
    private let cover: VideoView
    private let bar: WebBar
    private weak var page: NSView?
    private weak var deck: Deck?
    private var wasVisible = false
    private static let barHeight: CGFloat = 34

    init(_ player: Player) {
        cover = VideoView(player)
        bar = WebBar(player)
        super.init(player, .video, L("Видео"))
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        root.addSubview(picture)
        root.addSubview(cover)
        root.addSubview(bar)
        cover.owner = self
        bar.owner = self
        bar.isHidden = true
        window.acceptsMouseMovedEvents = true
    }

    override var wanted: Bool { open && player.hasPicture }

    /// Пропорции: сколько высоты на точку ширины.
    private var ratio: CGFloat {
        guard player.web == nil, let s = player.shape else { return 0.5625 }
        var size = s.shown
        if let a = player.aspect { size = CGSize(width: size.height * a, height: size.height) }
        if player.turn % 2 == 1 { size = CGSize(width: size.height, height: size.width) }
        return size.height / size.width
    }
    private var extra: CGFloat { player.web == nil ? 0 : Self.barHeight }

    /// Место, которое занимает прилипший плейлист.
    private var listRoom: CGFloat {
        let p = player.ui.list.panel
        return p.open && p.docked ? CGFloat(p.size[1]) + gap : 0
    }

    override func dockedHeight(_ width: CGFloat) -> CGFloat {
        let screen = (player.ui.main.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        // вертикальное видео не должно вытолкнуть плеер с экрана
        return min(max(width * ratio + extra, 170), max(screen - player.ui.main.frame.height - listRoom - 16, 170))
    }

    /// Сменился файл: показать его картинку или убрать окно.
    func attachPicture() {
        if player.web?.view !== page {
            page?.removeFromSuperview()
            page = player.web?.view
            if let page {
                page.autoresizingMask = []
                root.addSubview(page, positioned: .below, relativeTo: cover)
            }
        }
        let isPage = player.web != nil
        (picture.isHidden, cover.isHidden, bar.isHidden) = (isPage, isPage, !isPage)
        if let d = player.engine.deck, player.shape != nil {
            if d !== deck {
                deck = d
                d.show(on: picture.video)
            }
        } else {
            deck = nil
            picture.video.flushAndRemoveImage()
        }
        if !player.hasPicture && full {
            // новое видео может открыться сразу следом, тогда остаёмся на весь экран
            window.toggleFullScreen(nil)
            return
        }
        aspectLock()
        if !panel.docked && window.isVisible && !full && player.hasPicture { keepShape() }
        sync()
        layout()
        refresh()
    }

    /// Поворот или пропорции изменились.
    func reshape() {
        aspectLock()
        if !full {
            if panel.docked { sync() } else { keepShape() }
        }
        layout()
        refresh()
    }

    private func aspectLock() {
        if panel.docked || player.web != nil { window.resizeIncrements = NSSize(width: 1, height: 1) } else {
            window.contentAspectRatio = NSSize(width: 1000, height: 1000 * ratio)
        }
    }

    /// Свободное окно держит ширину, а высоту берёт под кадр.
    private func keepShape() {
        let f = window.frame, limit = window.screen?.visibleFrame ?? f
        var w = f.width, h = w * ratio + extra
        if h > limit.height * 0.9 {
            h = limit.height * 0.9
            w = (h - extra) / ratio
        }
        window.setFrame(NSRect(x: f.minX, y: f.maxY - h, width: w, height: h), display: true)
        remember()
    }

    override func layout() {
        let b = root.bounds
        let top = full ? 0 : Self.barHeight
        bar.frame = NSRect(x: 0, y: 0, width: b.width, height: Self.barHeight)
        if player.web != nil { bar.isHidden = full }
        // страница на весь экран живёт в своём окне, туда не лезем
        if let web = player.web, web.view.superview === root { web.view.frame = NSRect(x: 0, y: top, width: b.width, height: max(b.height - top, 1)) }
        picture.frame = b
        cover.frame = b
        if let s = player.shape {
            var size = s.size
            if let a = player.aspect {
                let shown = s.shown, new = CGSize(width: shown.height * a, height: shown.height)
                size = s.turn.truncatingRemainder(dividingBy: 180) == 90 ? CGSize(width: new.height, height: new.width) : new
            }
            picture.fit(size, turn: s.turn + Double(player.turn) * 90, mirror: player.mirror, crop: player.crop, whole: true)
        }
    }

    override func refresh() {
        super.refresh()
        let l = Look(player.state.settings).darkly
        for v in [cover, bar] as [Canvas] {
            v.look = l
            v.zoom = 1
            v.hints = player.state.settings.hints
        }
        window.backgroundColor = player.web == nil ? .black : l.body
        cover.needsDisplay = true
        bar.needsDisplay = true
    }

    override func hide() {
        if full { return toggleFull() }
        // у сервиса без картинки не должно быть и звука
        if player.web?.status.playing == true { player.web?.pause() }
        super.hide()
        deck?.hide(true)
        wasVisible = false
    }

    func metrics(_ done: @escaping (String) -> Void) {
        guard #available(macOS 14.4, *) else { return done("") }
        picture.video.sampleBufferRenderer.loadVideoPerformanceMetrics { m in
            done(m.map { L("кадров \($0.totalNumberOfFrames), потеряно \($0.numberOfDroppedFrames), опоздание \($0.totalAccumulatedFrameDelay)") } ?? L("видео нет"))
        }
    }

    func tick() {
        let seen = visible || (window.isVisible && flying)
        if seen != wasVisible {
            wasVisible = seen
            player.engine.deck?.hide(!seen)
        }
        if seen && player.web == nil { cover.tick() }
    }

    // MARK: весь экран

    func toggleFull() {
        guard !flying else { return }
        if !full {
            panel.open = true
            sync()
            detach()
            // дочернее окно macOS на весь экран не раскрывает
            flying = true
            player.ui.levels()
            window.contentResizeIncrements = NSSize(width: 1, height: 1)
            window.makeKeyAndOrderFront(nil)
        }
        window.toggleFullScreen(nil)
    }
    func windowWillEnterFullScreen(_ n: Notification) { flying = true }
    func windowDidEnterFullScreen(_ n: Notification) { flying = false; layout(); refresh(); window.makeFirstResponder(player.web?.view ?? cover) }
    func windowWillExitFullScreen(_ n: Notification) { flying = true; NSCursor.setHiddenUntilMouseMoves(false) }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) { flying = false; player.ui.levels(); sync() }
    func windowDidExitFullScreen(_ n: Notification) {
        flying = false
        aspectLock()
        player.ui.levels()
        sync()
        layout()
        refresh()
    }

    // MARK: размер мышью

    override func windowWillResize(_ w: NSWindow, to s: NSSize) -> NSSize {
        guard panel.docked, !full, !flying, window.inLiveResize else { return s }
        // прилипшее видео тянет за собой всю связку
        let now = window.frame.size, z = player.ui.zoom
        let byWidth = abs(s.width - now.width) >= abs(s.height - now.height)
        let least = player.state.settings.kind.size.least * z
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? s
        let most = min(1600 * z, screen.width, (screen.height - player.ui.main.frame.height - listRoom - 16 - extra) / ratio)
        let width = min(max(byWidth ? s.width : (s.height - extra) / ratio, least), max(most, least))
        return NSSize(width: width.rounded(), height: dockedHeight(width.rounded()))
    }
    func windowDidResize(_ n: Notification) {
        guard panel.docked, !full, !flying, window.inLiveResize else { return }
        let f = window.frame, m = player.ui.main
        m.setFrame(NSRect(x: f.minX, y: f.minY - gap - m.frame.height, width: f.width, height: m.frame.height), display: true)
        player.ui.list.place()
    }
    override func windowWillStartLiveResize(_ n: Notification) {
        super.windowWillStartLiveResize(n)
        if panel.docked { player.ui.list.detach() }
    }
    override func windowDidEndLiveResize(_ n: Notification) {
        super.windowDidEndLiveResize(n)
        player.ui.list.sync()
        player.ui.rememberPlaces()
    }

    func fullButton(_ v: Canvas, _ p: Painter, _ right: CGPoint) -> CGRect {
        let hint = player.state.settings.fill(full ? L("Выйти из полного экрана ({full} или Esc)") : L("Видео на весь экран ({full} или двойной щелчок по картинке)"))
        return v.pill(p, right: right, full ? .shrink : .expand, full ? L("Свернуть") : L("На весь экран"), hint) { [unowned self] in player.ui.toggleFull() }
    }
}

/// Полоса над страницей сервиса.
private final class WebBar: Canvas {
    unowned let player: Player
    weak var owner: VideoWindow?
    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func paint(_ p: Painter) {
        p.fill(bounds, 0, p.look.body)
        owner?.titleBar(self, p, bounds, player.path.map(player.state.title) ?? "", right: 155)
        guard let owner else { return }
        let b = owner.fullButton(self, p, P(bounds.maxX - 8, bounds.midY))
        roundMenu(p, P(b.minX - 16, bounds.midY), 11, .gear, L("Скорость, браузер, поверх окон"), label: L("Меню видео"), menu: { [unowned self] in popup(player.videoItems()) })
    }
}

/// Поверх картинки: субтитры, надписи, полосы с кнопками.
final class VideoView: Canvas {
    unowned let player: Player
    weak var owner: VideoWindow?
    private var movedAt = 0.0
    private var line: String?
    private var wasAwake = false
    private var drawn = 0.0
    private var thumb: (place: Int, image: CGImage)?
    private var asked: Int?
    private var clicking: DispatchWorkItem?
    private var toggled = 0.0

    init(_ p: Player) {
        player = p
        super.init(frame: .zero)
        wheel = { [unowned self] turn, e in player.ui.scroll(turn, e) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Мышь двигалась недавно, и кнопки видны.
    private var awake: Bool {
        pressed != nil || (mouse != nil && now() - movedAt < player.state.settings.hideAfter) || (!player.playing && !player.busy)
    }
    override func moved() {
        movedAt = now()
        if awake != wasAwake || hover("seek") { needsDisplay = true }
    }

    func tick() {
        let text = player.subtitle(at: player.position)
        let on = awake
        if on != wasAwake {
            if !on, mouse != nil, owner?.full == true { NSCursor.setHiddenUntilMouseMoves(true) }
            needsDisplay = true
        }
        if text != line || (on && now() - drawn > 0.2) || player.osd != nil { needsDisplay = true }
    }

    override func paint(_ p: Painter) {
        guard let owner else { return }
        let on = awake, area = bounds, full = owner.full, at = player.position
        (wasAwake, drawn) = (on, now())
        line = player.subtitle(at: at)
        self.area(Area(id: "view", rect: area, click: { [unowned self] in click() }, double: { [unowned self] in twice() }, drag: { [unowned owner] phase, _, e in owner.drag(phase) }, menu: { [unowned self] in popup(player.videoItems()) }))
        if let line { subtitle(p, line, area, bars: on ? 58 : 0) }
        if let osd = player.osd {
            let left = 1.3 - (now() - osd.since)
            let font = p.bold(17), w = (osd.text as NSString).size(withAttributes: [.font: font]).width
            let r = CGRect(x: 16, y: 38, width: w + 20, height: 32)
            let a = min(max(left * 4, 0), 1)
            p.fill(r, 7, NSColor(white: 0, alpha: 0.55 * a))
            p.text(osd.text, P(r.minX + 10, r.midY), font, NSColor(white: 1, alpha: a))
        }
        guard on else { return }
        let shade = NSColor(white: 0, alpha: 0.66)
        if !full {
            let top = CGRect(x: 0, y: 0, width: area.width, height: 28)
            p.fill(top, 0, shade)
            owner.titleBar(self, p, top, player.path.map(player.state.title) ?? "", right: 118)
            _ = owner.fullButton(self, p, P(area.maxX - 8, 14))
        }
        let bottom = CGRect(0, area.maxY - 56, area.maxX, area.maxY)
        p.fill(bottom, 0, shade)
        // щелчок мимо кнопок на полосе не ставит на паузу
        self.area(Area(id: "bottom", rect: bottom))
        seekLine(p, bottom, at)
        buttons(p, bottom, full)
    }

    private func seekLine(_ p: Painter, _ bottom: CGRect, _ at: Double) {
        let y = bottom.minY + 14, l = p.look, whole = player.duration
        let shown = player.seeking ?? at
        let left = p.text(clock(shown), P(14, y), p.digits(11), l.text)
        let right = p.text(whole > 0 ? player.state.remaining ? "-" + clock(whole - shown) : clock(whole) : L("эфир"), P(bottom.maxX - 14, y), p.digits(11), l.dim, .right)
        area(Area(id: "time", rect: right.insetBy(dx: -4, dy: -3), label: L("Время"), hint: L("Щёлкните: длительность или осталось"), click: { [unowned self] in player.state.remaining.toggle(); player.save() }))
        let track = CGRect(left.maxX + 14, y - 2, right.minX - 14, y + 2)
        guard track.width > 20 else { return }
        p.fill(track, 2, l.idle)
        guard whole > 0 else { return }
        let time = { (x: CGFloat) in Double(min(max((x - track.minX) / track.width, 0), 1)) * whole }
        let x = track.minX + track.width * CGFloat(min(max(shown / whole, 0), 1))
        p.fill(CGRect(track.minX, track.minY, x, track.maxY), 2, l.accent)
        p.dot(P(x, y), hover("seek") ? 6 : 5, l.text)
        area(Area(id: "seek", rect: track.insetBy(dx: -6, dy: -9), label: L("Позиция"), role: .slider, value: L("\(clock(shown)) из \(clock(whole))"), drag: { [unowned self] phase, at, _ in
            player.seeking = phase == .ended ? nil : time(at.x)
            if phase == .ended { player.seek(time(at.x)) }
        }, adjust: { [unowned self] d in player.jump(by: d * player.state.settings.step) }))
        if let mouse, hover("seek") || pressed == "seek" { thumbnail(p, P(mouse.x, bottom.minY - 4), time(mouse.x), whole) }
    }

    /// Кадр того места, над которым стоит мышь.
    private func thumbnail(_ p: Painter, _ above: CGPoint, _ time: Double, _ whole: Double) {
        // шкала делится на сто мест, чтобы не дёргать декодер на каждый пиксель
        let slot = whole / 100, place = Int(time / slot)
        if player.state.settings.thumbnails, let stills = player.stills, thumb?.place != place, asked == nil {
            asked = place
            stills.ask(Double(place) * slot) { [weak self, weak stills] image in
                guard let self else { return }
                asked = nil
                if let image, stills === player.stills { thumb = (place, image) }
                needsDisplay = true
            }
        }
        let x = min(max(above.x, 72), max(bounds.maxX - 72, 72))
        if let t = thumb, abs(t.place - place) <= 3, player.stills != nil, player.state.settings.thumbnails {
            let w = CGFloat(t.image.width), h = CGFloat(t.image.height), k = 128 / max(w, h)
            let r = CGRect(x: x - w * k / 2, y: above.y - 20 - h * k, width: w * k, height: h * k)
            p.fill(r.insetBy(dx: -2, dy: -2), 5, .black)
            p.image(t.image, r, 3)
        }
        let text = clock(time)
        let tag = CGRect(center: P(x, above.y - 9), CGFloat(text.count) * 6.8 + 10, 16)
        p.fill(tag, 4, NSColor(white: 0, alpha: 0.75))
        p.text(text, tag.mid, p.digits(11), .white, .center)
    }

    private func buttons(_ p: Painter, _ bottom: CGRect, _ full: Bool) {
        let y = bottom.maxY - 17, s = player.state.settings
        let on = player.playing
        round(p, P(20, y), 13, on ? .pause : .play, s.fill(on ? L("Пауза ({toggle})") : L("Играть ({toggle})"))) { [unowned self] in player.toggle() }
        round(p, P(48, y), 12, .previous, s.fill(L("Предыдущий ({previous})"))) { [unowned self] in player.previous() }
        round(p, P(74, y), 12, .next, s.fill(L("Следующий ({next})"))) { [unowned self] in player.next(manual: true) }
        player.ui.volume(self, p, CGRect(92, y - 10, 180, y + 10))
        var x = bottom.maxX - 8
        // в узком окне кнопка со словами остаётся в верхней полосе
        if full { x = owner!.fullButton(self, p, P(x, y)).minX - 4 } else {
            round(p, P(x - 12, y), 12, .expand, s.fill(L("Видео на весь экран ({full})")), label: L("Весь экран")) { [unowned self] in player.ui.toggleFull() }
            x -= 28
        }
        round(p, P(x - 12, y), 12, .pin, L("Поверх других окон (⌘T)"), lit: player.state.onTop) { [unowned self] in player.togglePin() }
        x -= 28
        round(p, P(x - 12, y), 12, .camera, L("Снимок кадра (⇧⌘S)")) { [unowned self] in player.snapshot() }
        x -= 28
        roundMenu(p, P(x - 12, y), 12, .gear, L("Дорожки, субтитры, скорость, пропорции"), label: L("Меню видео"), menu: { [unowned self] in popup(player.videoItems()) })
        x -= 30
        pill(p, right: P(x, y), nil, "CC", s.fill(L("Субтитры: показать или скрыть ({subtitles})")), lit: player.state.subtitles) { [unowned self] in player.toggleSubtitles() }
    }

    private func subtitle(_ p: Painter, _ text: String, _ area: CGRect, bars: CGFloat) {
        let s = player.state.settings
        let size = min(max(area.height * 0.05 * s.subtitleSize, 11), 90)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let t = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color(s.subtitleColor), .paragraphStyle: style])
        let box = t.boundingRect(with: CGSize(width: area.width * 0.86, height: area.height), options: [.usesLineFragmentOrigin])
        // кнопки не должны закрывать текст
        let margin = max(s.subtitleMargin, s.subtitleTop ? (bars > 0 ? 34 : 0) : bars)
        let y = s.subtitleTop ? area.minY + margin : area.maxY - margin - box.height
        let r = CGRect(x: area.midX - ceil(box.width) / 2 - 1, y: y, width: ceil(box.width) + 2, height: ceil(box.height))
        if s.subtitleBack { p.fill(r.insetBy(dx: -10, dy: -4), 6, NSColor(white: 0, alpha: 0.58)) }
        if s.subtitleOutline {
            let edge = NSMutableAttributedString(attributedString: t)
            edge.addAttributes([.strokeColor: NSColor.black, .strokeWidth: 14, .foregroundColor: NSColor.black], range: NSRange(location: 0, length: t.length))
            edge.draw(with: r, options: [.usesLineFragmentOrigin])
        }
        t.draw(with: r, options: [.usesLineFragmentOrigin])
    }

    // щелчок ставит на паузу, двойной раскрывает на весь экран
    private func click() {
        guard player.state.settings.clickPause else { return }
        clicking?.cancel()
        // ждём, не станет ли щелчок двойным: иначе видео моргнёт паузой
        let wait = player.state.settings.doubleFull ? NSEvent.doubleClickInterval * 0.6 : 0
        let work = DispatchWorkItem { [weak self] in
            self?.toggled = now()
            self?.player.toggle()
        }
        clicking = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }
    private func twice() {
        clicking?.cancel()
        clicking = nil
        // второй щелчок запоздал, и пауза уже сработала: возвращаем
        if now() - toggled < 0.5 && player.state.settings.doubleFull && player.state.settings.clickPause { player.toggle() }
        toggled = 0
        if player.state.settings.doubleFull { player.ui.toggleFull() } else if player.state.settings.clickPause { player.toggle() }
    }
}
