import AppKit

enum Phase { case began, moved, ended }

/// Место на холсте, которое отвечает мыши.
struct Area {
    var id: String
    var rect: CGRect
    var label = ""
    var hint = ""
    var role = NSAccessibility.Role.button
    var value: Any?
    var click: (() -> Void)?
    /// Щелчок с Shift или Cmd, номер щелчка подряд.
    var press: ((NSEvent) -> Void)?
    var double: (() -> Void)?
    var drag: ((Phase, CGPoint, NSEvent) -> Void)?
    var menu: (() -> NSMenu?)?
    /// Меню открывается и обычным щелчком.
    var opens = false
    /// Стрелки в программах для незрячих меняют значение.
    var adjust: ((Double) -> Void)?
}

/// Холст: рисует себя целиком и тут же говорит, что где нажимается.
class Canvas: NSView {
    private(set) var areas: [Area] = []
    private(set) var hovered: String?
    private(set) var pressed: String?
    var mouse: CGPoint?
    private var held: Area?
    private var start = CGPoint.zero, travelled = false
    private var tips = Tips()
    private var voices: [String: Voice] = [:]
    var look = Look() { didSet { if look != oldValue { needsDisplay = true } } }
    var hints = true
    var zoom: CGFloat = 1 { didSet { if zoom != oldValue { rescale() } } }
    var wheel: ((CGFloat, NSEvent) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        rescale()
    }
    private func rescale() {
        setBoundsSize(NSSize(width: frame.width / zoom, height: frame.height / zoom))
        needsDisplay = true
    }

    /// Рисует содержимое. Здесь же через `area` добавляются кнопки.
    func paint(_ p: Painter) {}

    override func draw(_ dirty: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        areas.removeAll(keepingCapacity: true)
        paint(Painter(c: c, look: look))
        if let mouse, held == nil {
            let now = find(mouse)
            if now?.id != hovered { point(now) }
        }
    }

    func area(_ a: Area) { areas.append(a) }
    func hover(_ id: String) -> Bool { hovered == id && (held == nil || held?.id == id) }
    private func find(_ p: CGPoint) -> Area? { areas.last { $0.rect.contains(p) } }

    // MARK: мышь

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    private func point(_ a: Area?) {
        let changed = hovered != a?.id
        hovered = a?.id
        if changed {
            needsDisplay = true
            if let a, hints, !a.hint.isEmpty { tips.plan(a.hint, over: self, a.rect) } else { tips.hide() }
        }
    }

    override func mouseMoved(with e: NSEvent) {
        let at = convert(e.locationInWindow, from: nil)
        mouse = at
        point(find(at))
        moved()
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override func mouseExited(with e: NSEvent) {
        mouse = nil
        if held == nil { point(nil) }
        moved()
    }
    /// Мышь сдвинулась или ушла.
    func moved() {}

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        tips.hide()
        let at = convert(e.locationInWindow, from: nil)
        mouse = at
        guard let a = find(at) else { return }
        (held, pressed) = (a, a.id)
        (start, travelled) = (at, false)
        needsDisplay = true
        a.press?(e)
        if e.modifierFlags.contains(.control), a.menu != nil { return rightMouseDown(with: e) }
        if a.opens, let menu = a.menu?() {
            (held, pressed) = (nil, nil)
            menu.popUp(positioning: nil, at: P(a.rect.minX, a.rect.maxY + 4), in: self)
            point(nil)
            needsDisplay = true
            return
        }
        a.drag?(.began, at, e)
    }
    override func mouseDragged(with e: NSEvent) {
        let at = convert(e.locationInWindow, from: nil)
        mouse = at
        if hypot(at.x - start.x, at.y - start.y) > 4 { travelled = true }
        held?.drag?(.moved, at, e)
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        let at = convert(e.locationInWindow, from: nil)
        guard let a = held else { return }
        (held, pressed) = (nil, nil)
        needsDisplay = true
        a.drag?(.ended, at, e)
        // перетаскивание не считается щелчком
        if a.rect.insetBy(dx: -2, dy: -2).contains(at), a.drag == nil || !travelled {
            // после двойного щелчка по кнопке каждый щелчок всё равно считается
            if e.clickCount == 2, let double = a.double { double() } else { a.click?() }
        }
        point(find(at))
    }
    override func rightMouseDown(with e: NSEvent) {
        let at = convert(e.locationInWindow, from: nil)
        tips.hide()
        guard let a = areas.last(where: { $0.rect.contains(at) && $0.menu != nil }) else { return }
        a.press?(e)
        if let menu = a.menu?() { menu.popUp(positioning: nil, at: at, in: self) }
        (held, pressed) = (nil, nil)
        needsDisplay = true
    }
    override func scrollWheel(with e: NSEvent) {
        guard let wheel else { return super.scrollWheel(with: e) }
        // одно деление колеса мыши или 24 точки на трекпаде
        let turn = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 24 : e.scrollingDeltaY
        if turn != 0 && e.momentumPhase == [] { wheel(turn, e) }
    }

    override func viewDidMoveToWindow() { if window == nil { tips.hide() } }
    override func viewDidHide() { tips.hide() }

    // MARK: доступность

    /// Кнопка холста для VoiceOver и других помощников.
    private final class Voice: NSAccessibilityElement {
        weak var canvas: Canvas?
        var area: Area?
        override func accessibilityPerformPress() -> Bool {
            guard let area, let canvas else { return false }
            if area.opens, let menu = area.menu?() {
                // не через главную очередь: пока меню открыто, она бы стояла, и с ней открытие файлов
                RunLoop.main.perform(inModes: [.common]) { menu.popUp(positioning: nil, at: P(area.rect.minX, area.rect.maxY), in: canvas) }
                return true
            }
            guard let action = area.click ?? area.double else { return false }
            action()
            canvas.needsDisplay = true
            return true
        }
        override func accessibilityPerformIncrement() -> Bool { step(1) }
        override func accessibilityPerformDecrement() -> Bool { step(-1) }
        private func step(_ by: Double) -> Bool {
            guard let adjust = area?.adjust else { return false }
            adjust(by)
            canvas?.needsDisplay = true
            return true
        }
    }

    override func accessibilityChildren() -> [Any]? {
        var used: [String: Voice] = [:]
        let list = areas.filter { !$0.label.isEmpty }.map { a -> Voice in
            let v = voices[a.id] ?? Voice()
            v.canvas = self
            v.area = a
            v.setAccessibilityRole(a.role)
            v.setAccessibilityLabel(a.label)
            v.setAccessibilityEnabled(a.click != nil || a.double != nil || a.drag != nil || a.menu != nil)
            v.setAccessibilityHelp(a.hint.isEmpty ? nil : a.hint)
            v.setAccessibilityValue(a.value)
            v.setAccessibilityParent(self)
            v.setAccessibilityFrameInParentSpace(convert(a.rect, to: nil))
            if let window { v.setAccessibilityFrame(window.convertToScreen(convert(a.rect, to: nil))) }
            used[a.id] = v
            return v
        }
        voices = used
        return list + (super.accessibilityChildren() ?? [])
    }

    // MARK: кнопки

    /// Круглая кнопка со значком. `primary`: большая акцентная.
    func roundMenu(_ p: Painter, _ c: CGPoint, _ r: CGFloat, _ icon: Icon, _ hint: String, primary: Bool = false, lit: Bool = false, label: String? = nil, menu: @escaping () -> NSMenu?) {
        round(p, c, r, icon, hint, primary: primary, lit: lit, label: label, does: nil, menu)
    }
    func round(_ p: Painter, _ c: CGPoint, _ r: CGFloat, _ icon: Icon, _ hint: String, primary: Bool = false, lit: Bool = false, label: String? = nil, _ click: @escaping () -> Void) {
        round(p, c, r, icon, hint, primary: primary, lit: lit, label: label, does: click, nil)
    }
    private func round(_ p: Painter, _ c: CGPoint, _ r: CGFloat, _ icon: Icon, _ hint: String, primary: Bool, lit: Bool, label: String?, does click: (() -> Void)?, _ menu: (() -> NSMenu?)?) {
        let id = "\(icon)\(Int(c.x))\(Int(r))"
        let over = hover(id), down = pressed == id && over
        let l = p.look, size = down ? r * 0.94 : r
        let color: NSColor
        if primary && l.kind == .future {
            p.glow(c, size * 1.5, l.accent, over ? 0.2 : 0.1)
            p.dot(c, size, l.display)
            p.ring(c, size, 1.8, l.accent)
            color = over ? l.accent.mix(l.text, 0.6) : l.accent
        } else if primary {
            p.dot(c, size + 2.5, l.display)
            p.dot(c, size, over ? l.accent.mix(l.light ? .black : .white, 0.14) : l.accent)
            color = l.onAccent
        } else {
            if over { p.dot(c, size, l.hover) }
            color = lit ? l.accent : over ? l.text : l.dim.mix(l.text, 0.5)
        }
        p.icon(icon, c, r * (primary ? 0.34 : 0.42), color)
        let name = label ?? String(hint.split(whereSeparator: { "(:.".contains($0) }).first ?? "").trimmingCharacters(in: .whitespaces)
        area(Area(id: id, rect: CGRect(center: c, r * 2, r * 2), label: name, hint: hint, click: click, menu: menu, opens: menu != nil))
    }

    /// Кнопка с надписью и, если нужно, значком. Возвращает своё место.
    @discardableResult
    func pillMenu(_ p: Painter, right: CGPoint, _ icon: Icon? = nil, _ text: String, _ hint: String, lit: Bool = false, enabled: Bool = true, bold: Bool = true, height: CGFloat = 22, menu: @escaping () -> NSMenu?) -> CGRect {
        pill(p, right: right, icon, text, hint, lit: lit, enabled: enabled, bold: bold, height: height, does: nil, menu)
    }
    @discardableResult
    func pill(_ p: Painter, right: CGPoint, _ icon: Icon? = nil, _ text: String, _ hint: String, lit: Bool = false, enabled: Bool = true, bold: Bool = true, height: CGFloat = 22, _ click: @escaping () -> Void) -> CGRect {
        pill(p, right: right, icon, text, hint, lit: lit, enabled: enabled, bold: bold, height: height, does: click, nil)
    }
    @discardableResult
    func pill(_ p: Painter, right: CGPoint, _ icon: Icon? = nil, _ text: String, _ hint: String, lit: Bool = false, enabled: Bool = true, bold: Bool = true, height: CGFloat = 22, does click: (() -> Void)?, _ menu: (() -> NSMenu?)?) -> CGRect {
        let font = bold ? p.bold(11) : p.regular(11.5)
        let mark: CGFloat = icon == nil ? 0 : 17
        let w = (text as NSString).size(withAttributes: [.font: font]).width
        let r = CGRect(x: right.x - w - mark - 16, y: right.y - height / 2, width: w + mark + 16, height: height)
        let id = "pill " + text
        let l = p.look, over = hover(id) && enabled
        p.fill(r, l.kind == .future ? 3 : 6, lit ? l.accent : over ? l.hover : l.raised)
        if l.kind == .future && !lit { p.outline(r, 3, l.edge) }
        let ink = !enabled ? l.idle : lit ? l.onAccent : l.text
        if let icon { p.icon(icon, P(r.minX + 14, right.y), 4.2, ink) }
        p.text(text, P(r.minX + 8 + mark, right.y), font, ink)
        if enabled { area(Area(id: id, rect: r, label: text, hint: hint, click: click, menu: menu, opens: menu != nil)) }
        return r
    }
}

/// Подсказка под мышью. Системная не успевает появиться, когда холст рисуется часто.
final class Tips {
    private static let panel: NSPanel = {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        w.level = .popUpMenu
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.hasShadow = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let back = NSVisualEffectView()
        back.material = .toolTip
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 6
        w.contentView = back
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 11.5)
        back.addSubview(label)
        return w
    }()
    private var timer: Timer?

    func plan(_ text: String, over view: NSView, _ rect: CGRect) {
        hide()
        timer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: false) { [weak view] _ in
            guard let view, let window = view.window, window.isVisible, NSApp.isActive || window.isKeyWindow else { return }
            let label = Self.panel.contentView!.subviews[0] as! NSTextField
            label.stringValue = text
            let size = label.sizeThatFits(NSSize(width: 260, height: 400))
            let whole = NSSize(width: ceil(size.width) + 14, height: ceil(size.height) + 9)
            let place = window.convertToScreen(view.convert(rect, to: nil))
            let screen = window.screen?.visibleFrame ?? place
            var at = P(NSEvent.mouseLocation.x - whole.width / 2, place.minY - whole.height - 6)
            if rect.height > 60 { at.y = NSEvent.mouseLocation.y - whole.height - 20 }
            if at.y < screen.minY { at.y = place.maxY + 6 }
            at.x = min(max(at.x, screen.minX + 4), screen.maxX - whole.width - 4)
            label.frame = NSRect(x: 7, y: 4, width: ceil(size.width), height: ceil(size.height))
            Self.panel.setFrame(NSRect(origin: at, size: whole), display: true)
            Self.panel.orderFront(nil)
        }
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        if Self.panel.isVisible { Self.panel.orderOut(nil) }
    }
}

/// Пункт меню с готовым действием.
final class Item: NSMenuItem {
    private var action_: () -> Void
    init(_ title: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command, on: Bool = false, enabled: Bool = true, hint: String? = nil, _ action: @escaping () -> Void) {
        action_ = action
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        keyEquivalentModifierMask = flags
        target = self
        state = on ? .on : .off
        isEnabled = enabled
        toolTip = hint
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { action_() }
}

func popup(_ items: [NSMenuItem]) -> NSMenu {
    let m = NSMenu()
    m.autoenablesItems = false
    items.forEach(m.addItem)
    return m
}

func group(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
    let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    i.submenu = popup(items)
    return i
}
