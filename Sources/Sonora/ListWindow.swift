import AppKit

/// Плейлист: полоса, поиск, кнопки и строки.
final class ListWindow: Panes {
    private let bar: BarView
    private let rows: RowsView
    private let scroll = NSScrollView()
    private let search = NSTextField()
    private let link = NSTextField()
    private var linkOpen = false { didSet { layout() } }
    private(set) var filter = ""

    init(_ player: Player) {
        bar = BarView(player)
        rows = RowsView(player)
        super.init(player, .list, L("Плейлист"))
        window.minSize = NSSize(width: 300, height: 110)
        bar.owner = self
        rows.owner = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = rows
        scroll.contentView.drawsBackground = false
        for (f, hint, action) in [(search, L("Поиск, ⌘F"), #selector(found)), (link, L("Вставьте ссылку: YouTube, радио, видео…"), #selector(openLink))] {
            f.placeholderString = hint
            f.isBezeled = false
            f.focusRingType = .none
            f.wantsLayer = true
            f.cell = Padded(textCell: "")
            f.isEditable = true
            f.isSelectable = true
            f.usesSingleLineMode = true
            f.cell?.isScrollable = true
            f.placeholderString = hint
            f.delegate = self
            f.target = self
            f.action = action
            f.cell?.sendsActionOnEndEditing = false
        }
        [bar, scroll, search, link].forEach(root.addSubview)
        changed()
    }

    var showing: [Int] = []

    /// Список или его названия изменились.
    func changed() {
        let list = player.state.playlist
        let needle = filter.lowercased()
        showing = needle.isEmpty ? Array(list.indices) : list.indices.filter {
            (player.state.title(list[$0]) + " " + (player.state.meta[list[$0]]?.by ?? "")).lowercased().contains(needle)
        }
        layout()
        bar.needsDisplay = true
        rows.needsDisplay = true
    }

    override func refresh() {
        super.refresh()
        if known != player.state.playlist {
            known = player.state.playlist
            changed()
        }
        let l = Look(player.state.settings)
        for v in [bar, rows] as [Canvas] {
            v.look = l
            v.zoom = player.ui.zoom
            v.hints = player.state.settings.hints
        }
        for f in [search, link] {
            f.font = .systemFont(ofSize: 12 * player.ui.zoom)
            f.textColor = l.text
            f.drawsBackground = false
            f.layer?.backgroundColor = l.display.cgColor
            f.layer?.cornerRadius = 6 * player.ui.zoom
        }
        bar.needsDisplay = true
        rows.needsDisplay = true
    }
    private var known: [String] = []
    /// Окно рисуется в тот же миг, как появится: строки должны быть уже свежими.
    override func show() {
        refresh()
        super.show()
    }

    override func layout() {
        let z = player.ui.zoom, b = root.bounds
        let empty = player.state.playlist.isEmpty
        let top: CGFloat = empty ? 28 : 58
        bar.frame = empty && !linkOpen ? b : NSRect(x: 0, y: 0, width: b.width, height: (empty ? 28 : top) * z)
        search.isHidden = empty
        search.frame = NSRect(x: 10 * z, y: 29 * z, width: max(b.width - 270 * z, 60), height: 24 * z)
        link.isHidden = !linkOpen
        link.frame = NSRect(x: 10 * z, y: (top + 2) * z, width: b.width - 20 * z, height: 26 * z)
        let from = (top + (linkOpen ? 34 : 0)) * z
        scroll.isHidden = empty && !linkOpen
        scroll.frame = NSRect(x: 0, y: from, width: b.width, height: max(b.height - from - 6 * z, 0))
        rows.setFrameSize(NSSize(width: b.width, height: max(CGFloat(showing.count) * rows.high * z, 24 * z)))
        if empty && linkOpen { rows.setFrameSize(scroll.frame.size) }
        bar.needsDisplay = true
    }

    private var danced = 0.0
    /// Столбики у играющей строки пляшут; перерисовываем только её.
    func beat() {
        let playing = player.playing
        guard open, visible, playing || danced > 0, now() - danced > 0.1, let i = player.current, let k = showing.firstIndex(of: i) else { return }
        danced = playing ? now() : 0
        rows.setNeedsDisplay(NSRect(x: 0, y: CGFloat(k) * rows.high, width: 44, height: rows.high))
    }

    /// Показывает играющую строку, если она ушла за край.
    func reveal(_ i: Int) {
        guard open, let row = showing.firstIndex(of: i) else { return }
        rows.scrollToVisible(NSRect(x: 0, y: CGFloat(row) * rows.high, width: 1, height: rows.high))
    }

    func find() {
        show()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(search)
    }

    func askLink() {
        show()
        linkOpen = true
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(link)
        // ссылка обычно уже скопирована
        if link.stringValue.isEmpty, let s = NSPasteboard.general.string(forType: .string), let first = findLinks(s).first {
            link.stringValue = first
            link.currentEditor()?.selectAll(nil)
        }
    }
    func toggleLink() {
        if linkOpen { closeLink() } else { askLink() }
    }
    private func closeLink() {
        link.stringValue = ""
        linkOpen = false
        window.makeFirstResponder(rows)
        refresh()
    }

    @objc private func found() {
        // Enter включает первое найденное
        if !filter.isEmpty, let i = showing.first { player.play(i) }
        window.makeFirstResponder(rows)
    }
    @objc private func openLink() {
        if link.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { return closeLink() }
        if player.addLinks(link.stringValue) { closeLink() } else {
            player.message = L("Это не похоже на ссылку")
            player.ui.refresh()
        }
    }

    func buttons(_ v: Canvas, _ p: Painter, right: CGPoint, all: Bool) {
        var x = right.x
        if all {
            x = v.pillMenu(p, right: P(x, right.y), nil, L("Список"), L("Сортировка, сохранение, очистка"), bold: false, height: 24, menu: { [unowned self] in popup(items) }).minX - 5
        }
        x = v.pill(p, right: P(x, right.y), nil, L("Файлы"), L("Добавить музыку или видео (⌘O)"), bold: false, height: 24) { [unowned self] in player.pickFiles() }.minX - 5
        x = v.pill(p, right: P(x, right.y), nil, L("Папка"), L("Добавить всю папку (⇧⌘O)"), bold: false, height: 24) { [unowned self] in player.pickFolder() }.minX - 5
        v.pill(p, right: P(x, right.y), nil, L("Ссылка"), L("Открыть ссылку: YouTube, радио, видео (⌘U или ⌘V)"), bold: false, height: 24) { [unowned self] in toggleLink() }
    }

    private var items: [NSMenuItem] {
        let some = !player.state.playlist.isEmpty
        return [
            group(L("Сортировать"), [(L("По названию"), Player.Sorting.title), (L("По исполнителю и альбому"), .artist), (L("По длительности"), .duration), (L("По папке"), .folder), (L("В обратном порядке"), .backwards)]
                .map { n, k in Item(n, enabled: some) { [unowned self] in player.sort(k) } }),
            Item(L("Открыть плейлист…")) { [unowned self] in player.openList() },
            Item(L("Сохранить плейлист…"), enabled: some) { [unowned self] in player.saveList() },
            .separator(),
            Item(L("Убрать пропавшие файлы"), enabled: some) { [unowned self] in player.removeLost() },
            Item(L("Очистить список"), enabled: some) { [unowned self] in player.clear() },
        ]
    }
}

extension ListWindow: NSTextFieldDelegate {
    func controlTextDidChange(_ n: Notification) {
        guard n.object as? NSTextField === search else { return }
        filter = search.stringValue
        changed()
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        guard s == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if c === link { closeLink() } else {
            search.stringValue = ""
            filter = ""
            changed()
            window.makeFirstResponder(rows)
        }
        return true
    }
}

/// Поле ввода с отступами и текстом посередине.
final class Padded: NSTextFieldCell {
    private func inner(_ r: NSRect) -> NSRect {
        let h = ceil(cellSize(forBounds: r).height)
        return NSRect(x: r.minX + 6, y: r.minY + (r.height - h) / 2, width: r.width - 12, height: h)
    }
    override func drawingRect(forBounds r: NSRect) -> NSRect { super.drawingRect(forBounds: inner(r)) }
    override func select(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: inner(r), in: v, editor: editor, delegate: delegate, start: start, length: length)
    }
    override func edit(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: inner(r), in: v, editor: editor, delegate: delegate, event: event)
    }
}

/// Верх плейлиста; пока список пуст, приглашение на всё окно.
private final class BarView: Canvas {
    unowned let player: Player
    weak var owner: ListWindow?
    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func paint(_ p: Painter) {
        guard let owner else { return }
        let list = player.state.playlist
        let total = list.reduce(0) { $0 + player.state.duration($1) }
        let title = list.isEmpty ? L("Плейлист") : L("Плейлист: \(tracks(list.count))") + (total > 0 ? ", \(clock(total))" : "")
        owner.titleBar(self, p, CGRect(x: 0, y: 0, width: bounds.width, height: 28), title)
        if !list.isEmpty { return owner.buttons(self, p, right: P(bounds.maxX - 10, 41), all: true) }
        let zone = CGRect(10, 30, bounds.maxX - 10, bounds.maxY - 10)
        guard zone.height > 60 else { return }
        p.c.saveGState()
        p.c.setLineDash(phase: 0, lengths: [7, 6])
        p.outline(zone, 8, p.look.idle, 1.5)
        p.c.restoreGState()
        p.text(L("Перетащите сюда музыку"), P(zone.midX, zone.midY - 32), p.bold(14.5), p.look.text, .center)
        p.text(L("Файлы, целые папки или ссылка через ⌘V"), P(zone.midX, zone.midY - 10), p.regular(12), p.look.dim, .center, max: zone.width - 20)
        owner.buttons(self, p, right: P(zone.midX + 92, zone.midY + 18), all: false)
    }
}

private final class RowsView: Canvas {
    unowned let player: Player
    weak var owner: ListWindow?
    private var moving = false
    private var target: Int?
    private var press: CGPoint?

    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    var high: CGFloat { player.state.settings.twoLines ? 39 : 25 }

    override func paint(_ p: Painter) {
        guard let owner else { return }
        let l = p.look, st = player.state
        let rows = owner.showing
        if rows.isEmpty {
            if !st.playlist.isEmpty { p.text(L("Ничего не найдено"), P(bounds.midX, 14), p.regular(12), l.dim, .center) }
            return
        }
        let seen = visibleRect
        let from = max(Int(seen.minY / high), 0), to = min(Int(seen.maxY / high) + 1, rows.count)
        guard from < to else { return }
        let playing = player.playing, time = now()
        for k in from..<to {
            let i = rows[k]
            guard st.playlist.indices.contains(i) else { continue } // список уже сменился
            let path = st.playlist[i]
            let r = CGRect(x: 10, y: CGFloat(k) * high, width: bounds.width - 20, height: high - 1)
            let title = st.title(path), meta = st.meta[path], link = isLink(path)
            let mine = player.current == i, picked = player.marked.contains(i)
            let id = "row \(i)", cross = "remove \(i)"
            let over = hover(id) || hover(cross)
            if picked { p.fill(r, 5, l.raised) } else if over { p.fill(r, 5, l.raised.fade(0.55)) }
            let numbers = st.settings.numbers
            if mine { p.beats(P(r.minX + 16, r.midY), time, playing) } else if numbers {
                p.text("\(i + 1)", P(r.minX + 16, r.midY), p.digits(i >= 999 ? 8.5 : 10.5), l.dim, .center)
            }
            let left = r.minX + (numbers || mine ? 34 : 10)
            let width = r.maxX - 92 - left
            let color = mine ? l.accent : l.text
            let by = meta?.by
            if st.settings.twoLines {
                p.text(title, P(left, r.minY + 12), p.regular(12.5), color, max: width)
                let under = by ?? (link ? path : ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent)
                p.text(under, P(left, r.minY + 27), p.regular(10.5), l.dim, max: width)
            } else {
                let used = p.text(title, P(left, r.midY), p.regular(12.5), color, max: width).width
                // в одну строку исполнитель стоит за названием
                if let by, width - used > 50 { p.text(by, P(left + used + 8, r.midY), p.regular(10.5), l.dim, max: width - used - 8) }
            }
            if let n = player.place(inQueue: path) {
                let c = P(r.maxX - 82, r.midY)
                p.dot(c, 7, l.accent)
                p.text("\(n)", c, p.bold(9), l.onAccent, .center)
            }
            let long = meta.map { $0.duration > 0 ? clock($0.duration) : link ? L("эфир") : "—" } ?? (link ? L("ссылка") : "…")
            p.text(long, P(r.maxX - 28, r.midY), p.digits(11), mine ? l.accent : l.dim, .right)
            area(Area(id: id, rect: r.insetBy(dx: 0, dy: -0.5), label: title, value: picked ? L("выделено") : long, press: { [unowned self] e in pick(i, e) },
                      double: { [unowned self] in player.play(i) },
                      drag: { [unowned self] phase, at, e in drag(phase, at, e, i) },
                      menu: { [unowned self] in rowMenu(i, path) }))
            if over {
                let c = P(r.maxX - 14, r.midY)
                p.icon(.remove, c, 3.5, hover(cross) ? l.accent : l.dim)
                area(Area(id: cross, rect: CGRect(center: c, 22, 22), label: L("Убрать \(title)"), hint: L("Убрать из плейлиста"), click: { [unowned self] in player.remove([i]) }))
            }
        }
        if moving, let target {
            let k = rows.firstIndex { $0 >= target } ?? rows.count
            p.fill(CGRect(x: 10, y: CGFloat(k) * high - 1.75, width: bounds.width - 20, height: 2.5), 1, l.accent)
        }
    }

    private func pick(_ i: Int, _ e: NSEvent) {
        defer { player.ui.refresh() }
        if e.type == .rightMouseDown || e.modifierFlags.contains(.control) {
            if !player.marked.contains(i) { (player.marked, player.selected) = ([i], i) }
        } else if e.modifierFlags.contains(.shift) {
            let from = player.selected ?? i
            player.marked = IndexSet(min(from, i)...max(from, i))
        } else if e.modifierFlags.contains(.command) {
            if player.marked.contains(i) { player.marked.remove(i) } else { player.marked.insert(i) }
            player.selected = i
        } else if !player.marked.contains(i) {
            (player.marked, player.selected) = ([i], i)
        }
    }

    private func drag(_ phase: Phase, _ at: CGPoint, _ e: NSEvent, _ i: Int) {
        switch phase {
        case .began: press = at
        case .moved:
            // при поиске видна только часть строк, порядок не меняем
            guard let press, owner?.filter.isEmpty == true, player.state.playlist.count > 1 else { return }
            if !moving && abs(at.y - press.y) < 5 { return }
            moving = true
            NSCursor.closedHand.set()
            target = min(max(Int((at.y / high).rounded()), 0), player.state.playlist.count)
            autoscroll(with: e)
        case .ended:
            if moving, let target {
                player.rearrange(reorder(player.state.playlist.count, marked: player.marked, to: target))
                NSCursor.arrow.set()
            } else if e.clickCount == 1, !e.modifierFlags.contains(.command), !e.modifierFlags.contains(.shift) {
                // щелчок по одной из выделенных оставляет только её
                (player.marked, player.selected) = ([i], i)
            }
            (moving, target, press) = (false, nil, nil)
            player.ui.refresh()
        }
    }

    private func rowMenu(_ i: Int, _ path: String) -> NSMenu {
        let many = player.marked.count > 1
        var items: [NSMenuItem] = [
            Item(L("Играть")) { [unowned self] in player.play(i) },
            Item(L("Играть следующим")) { [unowned self] in
                for k in player.marked where player.state.playlist.indices.contains(k) { player.enqueue(player.state.playlist[k]) }
            },
        ]
        if isLink(path) {
            items.append(Item(L("Скопировать ссылку")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            })
        } else {
            items.append(Item(L("Показать в Finder"), enabled: exists(path)) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) })
        }
        items.append(Item(many ? L("Убрать выделенные: \(player.marked.count)") : L("Убрать из плейлиста")) { [unowned self] in player.remove(player.marked) })
        return popup(items)
    }

    override func scrollWheel(with e: NSEvent) {
        enclosingScrollView?.scrollWheel(with: e)
        if let m = mouse { mouse = m; needsDisplay = true }
    }
}
