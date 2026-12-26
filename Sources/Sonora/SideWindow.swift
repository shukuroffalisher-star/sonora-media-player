import AppKit

/// Небольшое окно с одной кнопкой закрытия: настройки, подсказки, о программе, эквалайзер.
class SideWindow: NSObject, NSWindowDelegate {
    unowned let player: Player
    let window: Window
    private var placed = false
    var look: Look { Look(player.state.settings) }

    init(_ player: Player, _ title: String, _ size: NSSize, least: NSSize) {
        self.player = player
        window = Window.make(title, size, buttons: true)
        super.init()
        window.titleVisibility = .visible
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.contentMinSize = least
        window.delegate = self
        window.closing = { [unowned self] in hide() }
    }

    var open: Bool { window.isVisible }
    func toggle() { open && window.isKeyWindow ? hide() : show() }

    func show() {
        if !placed {
            placed = true
            // рядом с плеером, но не поверх него
            let m = player.ui.main.frame, s = window.frame.size
            let screen = player.ui.main.screen?.visibleFrame ?? m
            var x = m.maxX + 14
            if x + s.width > screen.maxX { x = m.minX - 14 - s.width }
            if x < screen.minX { x = screen.midX - s.width / 2 }
            let y = min(max(m.maxY - s.height, screen.minY + 8), screen.maxY - s.height - 8)
            var at = P(x, y)
            // два новых окна не встают точь-в-точь друг на друга
            while NSApp.windows.contains(where: { $0 !== window && $0.isVisible && $0 is Window && abs($0.frame.minX - at.x) < 12 && abs($0.frame.maxY - at.y - s.height) < 12 }) { at = at + P(26, -26) }
            window.setFrameOrigin(at)
        }
        window.level = player.ui.level
        restyle()
        window.makeKeyAndOrderFront(nil)
        player.ui.face.needsDisplay = true
    }
    func hide() {
        window.orderOut(nil)
        player.save()
    }
    /// Цвета сменились.
    func restyle() { window.backgroundColor = look.body }
}

// MARK: кирпичики страниц

final class Flipped: NSView { override var isFlipped: Bool { true } }

/// Обычная кнопка macOS с готовым действием.
final class Push: NSButton {
    private var run: () -> Void = {}
    static func make(_ title: String, hint: String? = nil, primary: Bool = false, _ run: @escaping () -> Void) -> Push {
        let b = Push(title: title, target: nil, action: #selector(go))
        b.target = b
        b.run = run
        b.toolTip = hint
        b.bezelStyle = .rounded
        if primary { b.keyEquivalent = "\r" }
        return b
    }
    static func check(_ title: String, _ on: Bool, hint: String? = nil, _ set: @escaping (Bool) -> Void) -> Push {
        let b = Push(checkboxWithTitle: title, target: nil, action: #selector(go))
        b.target = b
        b.state = on ? .on : .off
        b.toolTip = hint
        b.run = { [unowned b] in set(b.state == .on) }
        return b
    }
    @objc private func go() { run() }
}

final class Pick: NSPopUpButton {
    private var run: (Int) -> Void = { _ in }
    static func make(_ names: [String], _ at: Int?, _ run: @escaping (Int) -> Void) -> Pick {
        let b = Pick(frame: .zero, pullsDown: false)
        // не addItems: одинаковые названия он склеивает
        for n in names { b.menu?.addItem(NSMenuItem(title: n, action: nil, keyEquivalent: "")) }
        b.selectItem(at: at ?? -1)
        b.target = b
        b.action = #selector(go)
        b.run = run
        return b
    }
    @objc private func go() { run(indexOfSelectedItem) }
}

final class Choice: NSSegmentedControl {
    private var run: (Int) -> Void = { _ in }
    static func make(_ names: [String], _ at: Int?, _ run: @escaping (Int) -> Void) -> Choice {
        let b = Choice(labels: names, trackingMode: .selectOne, target: nil, action: #selector(go))
        b.selectedSegment = at ?? -1
        b.target = b
        b.run = run
        return b
    }
    @objc private func go() { run(selectedSegment) }
}

final class Slide: NSSlider {
    private var run: (Double) -> Void = { _ in }
    static func make(_ value: Double, _ range: ClosedRange<Double>, width: CGFloat = 170, name: String, _ run: @escaping (Double) -> Void) -> Slide {
        let b = Slide(value: value, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: #selector(go))
        b.target = b
        b.run = run
        b.isContinuous = true
        b.setAccessibilityLabel(name)
        b.widthAnchor.constraint(equalToConstant: width).isActive = true
        return b
    }
    @objc private func go() { run(doubleValue) }
}

final class Field: NSTextField, NSTextFieldDelegate {
    private var run: (String) -> Void = { _ in }
    static func make(_ text: String, _ hint: String, _ run: @escaping (String) -> Void) -> Field {
        let f = Field(string: text)
        f.placeholderString = hint
        f.run = run
        f.delegate = f
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.widthAnchor.constraint(equalToConstant: 230).isActive = true
        return f
    }
    func controlTextDidChange(_ n: Notification) { run(stringValue) }
}

final class Well: NSColorWell {
    private var run: ([Int]) -> Void = { _ in }
    static func make(_ now: NSColor, _ run: @escaping ([Int]) -> Void) -> Well {
        let w = Well(frame: .zero)
        w.color = now
        w.run = run
        w.target = w
        w.action = #selector(go)
        w.toolTip = L("Любой свой цвет")
        w.widthAnchor.constraint(equalToConstant: 38).isActive = true
        w.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return w
    }
    @objc private func go() { run(color.bytes) }
}

/// Столбик строк, который переносит текст по ширине окна.
final class Page: NSStackView {
    let look: Look
    init(_ look: Look, spacing: CGFloat = 9) {
        self.look = look
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        self.spacing = spacing
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func add(_ v: NSView) { addArrangedSubview(v) }
    /// Во всю ширину страницы.
    func wide(_ v: NSView, height: CGFloat? = nil) {
        add(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        if let height { v.heightAnchor.constraint(equalToConstant: height).isActive = true }
    }
    func space(_ h: CGFloat) { if let last = arrangedSubviews.last { setCustomSpacing(h, after: last) } }

    static func label(_ text: String, _ font: NSFont, _ color: NSColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = font
        l.textColor = color
        l.isSelectable = false
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }
    func note(_ text: String) { wide(Self.label(text, .systemFont(ofSize: 11.5), look.dim)) }
    func title(_ text: String, _ size: CGFloat = 15) { wide(Self.label(text, .systemFont(ofSize: size, weight: .semibold), look.text)) }

    /// Слева название, справа выбор.
    func row(_ name: String, _ views: [NSView], left: CGFloat = 118) {
        let l = NSTextField(labelWithString: name)
        l.textColor = look.dim
        // на некоторых языках подпись длиннее: она станет чуть мельче
        let long = l.intrinsicContentSize.width
        if long > left { (l.font, l.toolTip) = (.systemFont(ofSize: NSFont.systemFontSize * max(left / long * 0.98, 0.78)), name) }
        l.lineBreakMode = .byTruncatingTail
        l.widthAnchor.constraint(equalToConstant: left).isActive = true
        let r = NSStackView(views: [l] + views)
        r.spacing = 8
        r.alignment = .centerY
        add(r)
    }
    func text(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.textColor = look.dim
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }
}

/// Прокрутка со страницей внутри.
func scrolling(_ page: Page, insets: NSEdgeInsets) -> NSScrollView {
    let s = NSScrollView(), doc = Flipped()
    s.drawsBackground = false
    s.hasVerticalScroller = true
    s.scrollerStyle = .overlay
    s.automaticallyAdjustsContentInsets = false
    s.documentView = doc
    doc.translatesAutoresizingMaskIntoConstraints = false
    doc.addSubview(page)
    NSLayoutConstraint.activate([
        doc.leadingAnchor.constraint(equalTo: s.contentView.leadingAnchor),
        doc.topAnchor.constraint(equalTo: s.contentView.topAnchor),
        doc.widthAnchor.constraint(equalTo: s.contentView.widthAnchor),
        page.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: insets.left),
        page.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -insets.right),
        page.topAnchor.constraint(equalTo: doc.topAnchor, constant: insets.top),
        doc.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: insets.bottom),
    ])
    return s
}

// MARK: эквалайзер

final class EqualizerWindow: SideWindow {
    private let view: EqualizerView
    init(_ player: Player) {
        view = EqualizerView(player)
        super.init(player, L("Эквалайзер"), NSSize(width: 460, height: 250), least: NSSize(width: 400, height: 220))
        window.contentView = view
    }
    override func restyle() {
        super.restyle()
        view.look = look
        view.hints = player.state.settings.hints
        view.needsDisplay = true
    }
}

private final class EqualizerView: Canvas {
    unowned let player: Player
    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    private func set(_ e: Equalizer, save: Bool = true) {
        player.state.equalizer = e
        player.applyTone()
        if save { player.save() }
        needsDisplay = true
    }

    override func paint(_ p: Painter) {
        let l = p.look
        p.backdrop(bounds, 0, 0)
        let e = player.state.equalizer, y: CGFloat = 44
        let name = presets.first { $0.bands == e.bands }?.name ?? L("Свои настройки")
        let on = pill(p, right: P(12 + 84, y), nil, e.on ? L("Включён") : L("Выключен"), L("Включить или выключить"), lit: e.on, height: 24) { [unowned self] () -> Void in
            var e = e
            e.on.toggle()
            set(e)
        }
        let w = (name as NSString).size(withAttributes: [.font: p.regular(11.5)]).width + 16
        pillMenu(p, right: P(on.maxX + 8 + w, y), nil, name, L("Готовые настройки"), bold: false, height: 24, menu: { [unowned self] in
            popup(presets.map { n, bands in Item(n, on: n == name) { [unowned self] in
                // запас, чтобы поднятые полосы не упирались в предел
                set(Equalizer(on: true, pre: -(bands.max() ?? 0) / 2, bands: bands))
            } })
        })
        pill(p, right: P(bounds.maxX - 12, y), nil, L("Сбросить"), L("Все ползунки в ноль"), bold: false, height: 24) { [unowned self] in set(Equalizer(on: e.on)) }

        let card = CGRect(12, 64, bounds.maxX - 12, bounds.maxY - 12)
        p.fill(card, 8, l.display)
        p.outline(card, 8, l.edge)
        let rail = card.insetBy(dx: 18, dy: 25)
        for db in [-1.0, -0.5, 0, 0.5, 1] as [CGFloat] {
            p.fill(CGRect(rail.minX + 34, rail.midY - db * rail.height / 2 - 0.5, rail.maxX + 14, rail.midY - db * rail.height / 2 + 0.5), 0, db == 0 ? l.idle : l.edge)
        }
        let labels = [L("Общий"), "31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
        let step = (rail.width - 52) / 9
        for (i, label) in labels.enumerated() {
            let value = i == 0 ? e.pre : e.bands[i - 1], id = "band \(i)"
            let x = i == 0 ? rail.minX + 4 : rail.minX + 52 + CGFloat(i - 1) * step
            let put = { [unowned self] (v: Double, save: Bool) in
                var e = player.state.equalizer
                let v = abs(v) < 0.8 ? 0 : min(max((v * 2).rounded() / 2, -12), 12) // около нуля прилипает
                e.on = true // тронули ползунок, значит хотят слышать
                if i == 0 { e.pre = v } else { e.bands[i - 1] = v }
                set(e, save: save)
            }
            let shown = value == 0 ? "0" : (value > 0 ? "+" : "") + short(value)
            var started: CGPoint?
            area(Area(id: id, rect: CGRect(x: x - 14, y: rail.minY - 10, width: 28, height: rail.height + 20), label: label, hint: L("Двойной щелчок возвращает в ноль"),
                      role: .slider, value: shown, double: { put(0, true) }, drag: { phase, at, _ in
                if phase == .began { started = at }
                // лёгкий щелчок по ручке ничего не сдвигает
                if phase == .ended { return self.player.save() }
                if phase == .moved, let s = started, abs(s.y - at.y) < 1 { return }
                put(Double((rail.midY - at.y) / (rail.height / 2)) * 12, false)
            }, adjust: { put(value + $0, true) }))
            let at = rail.midY - CGFloat(value / 12) * rail.height / 2
            let held = hover(id) || pressed == id
            p.fill(CGRect(x: x - 2, y: rail.minY, width: 4, height: rail.height), 2, l.idle)
            p.fill(CGRect(x - 2, min(at, rail.midY), x + 2, max(at, rail.midY)), 2, e.on ? l.accent : l.dim)
            p.dot(P(x, at), held ? 7 : 5.5, e.on ? l.text : l.dim)
            p.text(shown, P(x, card.minY + 11), p.digits(9.5), held ? l.text : l.dim, .center)
            p.text(label, P(x, card.maxY - 11), p.regular(10), l.dim, .center)
        }
    }
}
