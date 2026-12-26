import AppKit

private let colors: [([Int], String)] = [
    ([0xff, 0x5c, 0x5c], L("Красный")), ([0xff, 0xc8, 0x3d], L("Жёлтый")), ([0x5f, 0xd6, 0x7a], L("Зелёный")), ([0x3d, 0xd6, 0xc4], L("Бирюзовый")),
    ([0x5a, 0xa9, 0xff], L("Синий")), ([0xa9, 0x8b, 0xff], L("Сиреневый")), ([0xff, 0x7a, 0xc0], L("Розовый")),
]

final class SettingsWindow: SideWindow {
    static let pages = [L("Вид"), L("Запуск"), L("Звук"), L("Видео"), L("Субтитры"), L("Плейлист"), L("Управление"), L("Клавиши"), "Ambient", L("Сеть"), L("Обновления")]
    private let root = Flipped()
    private let side: SideList
    private var scroll: NSScrollView?
    private var gallery: GalleryView?
    fileprivate(set) var page = 0
    private var binding: Action?
    private var shownLook: Look?

    init(_ player: Player) {
        side = SideList(player)
        super.init(player, L("Настройки"), NSSize(width: 640, height: 470), least: NSSize(width: 560, height: 300))
        window.contentView = root
        side.owner = self
        side.frame = NSRect(x: 0, y: 34, width: 134, height: root.bounds.height - 34)
        side.autoresizingMask = [.height]
        root.addSubview(side)
        player.updater.changed = { [weak self] in
            guard let self else { return }
            player.ui.face.needsDisplay = true
            if page == Self.pages.count - 1 { refresh() }
            player.ui.about.refreshUpdate()
        }
    }

    func show(page: Int) {
        self.page = page
        build()
        show()
    }
    override func show() {
        if !open { build() }
        super.show()
    }
    override func hide() {
        binding = nil
        window.makeFirstResponder(nil)
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
        super.hide()
    }
    override func restyle() {
        super.restyle()
        side.look = look
        side.needsDisplay = true
        if open, shownLook != look { build() }
    }
    /// Перечитать значения: их могли сменить из меню.
    func refresh() { if open { build() } }
    func scenesChanged() {
        guard open, let g = gallery else { return }
        g.needsDisplay = true
        fitGallery()
    }

    fileprivate func turn(to i: Int) {
        (page, binding) = (i, nil)
        window.makeFirstResponder(nil)
        build()
        scroll?.documentView?.scroll(.zero)
    }

    /// Поле назначения клавиши забирает нажатие себе.
    func catching(_ e: NSEvent) -> Bool {
        guard let a = binding, open, window.isKeyWindow else { return false }
        if e.keyCode == 53 { binding = nil } else if let k = Key.code(e.keyCode), e.modifierFlags.intersection([.command, .control]).isEmpty {
            player.state.settings.bind(a, k)
            binding = nil
            player.save()
        } else { return e.modifierFlags.intersection([.command, .control]).isEmpty }
        build()
        return true
    }

    private var height: NSLayoutConstraint?
    private func fitGallery() {
        guard let g = gallery else { return }
        let h = g.height(max(root.bounds.width - 134 - 36, 100))
        if height?.constant != h { height?.constant = h }
    }

    private func build() {
        let place = scroll?.contentView.bounds.origin
        scroll?.removeFromSuperview()
        (gallery, height) = (nil, nil)
        let l = look
        shownLook = l
        let p = Page(l)
        switch page {
        case 0: looks(p)
        case 1: start(p)
        case 2: sound(p)
        case 3: video(p)
        case 4: subtitles(p)
        case 5: list(p)
        case 6: control(p)
        case 7: keys(p)
        case 8: ambient(p)
        case 9: network(p)
        default: update(p)
        }
        let s = scrolling(p, insets: NSEdgeInsets(top: 6, left: 14, bottom: 16, right: 22))
        s.frame = NSRect(x: 134, y: 34, width: root.bounds.width - 134, height: root.bounds.height - 34)
        s.autoresizingMask = [.width, .height]
        root.addSubview(s)
        scroll = s
        root.layoutSubtreeIfNeeded()
        if let place { s.contentView.scroll(to: place) }
        side.needsDisplay = true
    }

    // MARK: части

    private typealias Path<T> = WritableKeyPath<Settings, T>

    /// `again` перестраивает страницу, если от настройки зависят другие строки.
    private func change(again: Bool = false, _ edit: (inout Settings) -> Void) {
        edit(&player.state.settings)
        player.ui.applySettings()
        if again { build() }
    }
    private func check(_ p: Page, _ name: String, _ path: Path<Bool>, hint: String? = nil, again: Bool = false) {
        p.add(Push.check(name, player.state.settings[keyPath: path], hint: hint) { [unowned self] on in change(again: again) { $0[keyPath: path] = on } })
    }
    private func choose<T: Equatable>(_ p: Page, _ name: String, _ path: Path<T>, _ list: [(T, String)], more: [NSView] = []) {
        let now = player.state.settings[keyPath: path]
        p.row(name, [Choice.make(list.map(\.1), list.firstIndex { $0.0 == now }) { [unowned self] i in change { $0[keyPath: path] = list[i].0 } }] + more)
    }
    private func pick<T: Equatable>(_ p: Page, _ name: String, _ path: Path<T>, _ list: [(T, String)], more: [NSView] = []) {
        let now = player.state.settings[keyPath: path]
        p.row(name, [Pick.make(list.map(\.1), list.firstIndex { $0.0 == now }) { [unowned self] i in change { $0[keyPath: path] = list[i].0 } }] + more)
    }
    private func language(_ p: Page, _ name: String, _ path: Path<String>) {
        pick(p, name, path, [("", L("Как в файле"))] + languages.map { ($0.codes[0], $0.name) })
    }

    // MARK: страницы

    private func looks(_ p: Page) {
        let s = player.state.settings
        let cards = Cards(player)
        cards.look = p.look
        p.wide(cards, height: 78)
        let codes = [""] + Words.all.map(\.code)
        p.row(L("Язык"), [Pick.make([L("Как в macOS")] + Words.all.map(\.name), codes.firstIndex(of: s.language)) { [unowned self] i in
            if codes[i] == player.state.settings.language { return }
            player.state.settings.language = codes[i]
            player.save()
            askRestart()
        }])
        choose(p, L("Фон"), \.mode, [(.dark, L("Тёмный")), (.light, L("Светлый")), (.system, L("Как в macOS"))])
        pick(p, L("Размер"), \.zoom, zooms.map { ($0, "\(Int(($0 * 100).rounded()))%") }, more: [p.text(L("или ⌘+ и ⌘-"))])
        let swatches = Swatches(player)
        swatches.look = p.look
        swatches.widthAnchor.constraint(equalToConstant: 194).isActive = true
        swatches.heightAnchor.constraint(equalToConstant: 24).isActive = true
        p.row(L("Цвет"), [swatches, Well.make(player.state.settings.accent.map(color) ?? p.look.accent) { [unowned self] c in
            // страницу не перестраиваем: палитра ещё открыта
            shownLook = nil
            player.state.settings.accent = c
            shownLook = look
            player.ui.applySettings()
            swatches.look = look
        }])
        pick(p, L("Спектр"), \.spectrum, Spectrum.allCases.map { ($0, $0.name) })
        check(p, L("Спектр от зелёного к красному"), \.rainbow)
        check(p, L("Падающие пики над спектром"), \.peaks)
        check(p, L("Подсказки при наведении мыши"), \.hints)
        p.add(Push.check(L("Держать поверх других окон"), player.state.onTop) { [unowned self] _ in player.togglePin() })
        p.add(Push.check(L("Показывать оставшееся время"), player.state.remaining) { [unowned self] on in
            player.state.remaining = on
            player.save()
        })
        _ = s
        p.add(Push.make(L("Вернуть всё как было"), hint: L("Все настройки, кроме клавиш и своих сцен")) { [unowned self] in
            change(again: true) { s in
                var new = Settings()
                (new.keys, new.width, new.scenes, new.ambient) = (s.keys, s.width, s.scenes, s.ambient)
                s = new
            }
            player.useDevice()
        })
    }

    /// Тексты читаются один раз при запуске.
    private func askRestart() {
        let a = NSAlert()
        a.messageText = L("Язык сменится после перезапуска")
        a.informativeText = L("Перезапустить Sonora сейчас?")
        a.addButton(withTitle: L("Перезапустить"))
        a.addButton(withTitle: L("Позже"))
        a.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { Updater.relaunch() } }
    }

    private func start(_ p: Page) {
        let s = player.state.settings
        check(p, L("Открывать последний трек при запуске"), \.resume, again: true)
        let auto = Push.check(L("И сразу его включать"), s.autoplay) { [unowned self] on in change { $0.autoplay = on } }
        auto.isEnabled = s.resume
        p.add(auto)
        check(p, L("Помнить место в длинных записях"), \.places)
        check(p, L("Открывать файлы на паузе"), \.openPaused)
        check(p, L("Сам переходить к следующему"), \.autoNext)
        check(p, L("Клавиши музыки на клавиатуре и наушниках"), \.mediaKeys)
        var volume: [NSView] = [Push.check(L("При запуске всегда"), s.startVolume != nil) { [unowned self] on in change(again: true) { $0.startVolume = on ? 0.8 : nil } }]
        if let v = s.startVolume {
            let shown = p.text("\(Int((v * 100).rounded()))%")
            volume += [Slide.make(v, 0...1, width: 130, name: L("Громкость при запуске")) { [unowned self] v in
                shown.stringValue = "\(Int((v * 100).rounded()))%"
                change { $0.startVolume = v }
            }, shown]
        }
        p.row(L("Громкость"), volume)
        p.add(Push.make(L("Забыть историю"), hint: L("Последний трек и места в длинных записях. Плейлист и закладки останутся")) { [unowned self] in player.forgetHistory() })
    }

    private func sound(_ p: Page) {
        let s = player.state.settings
        let devices = Engine.devices().map(\.name)
        var names = [L("Как в macOS")] + devices
        // выбранное устройство могли отключить
        if let d = s.device, !devices.contains(d) { names.append(d) }
        p.row(L("Куда играть"), [Pick.make(names, s.device.flatMap(names.firstIndex) ?? 0) { [unowned self] i in
            player.state.settings.device = i == 0 ? nil : names[i]
            player.useDevice()
            player.save()
            build()
        }])
        language(p, L("Язык дорожки"), \.soundLanguage)
        choose(p, L("Усиление"), \.boost, [0.0, 3, 6, 10].map { ($0, $0 == 0 ? L("Нет") : L("+\(short($0)) дБ")) })
        let balance = Slide.make(s.balance, -1...1, width: 130, name: L("Баланс")) { [unowned self] v in change { $0.balance = abs(v) < 0.06 ? 0 : v } }
        p.row(L("Баланс"), [p.text(L("Л")), balance, p.text(L("П")), Push.make(L("По центру")) { [unowned self] in
            balance.doubleValue = 0
            change { $0.balance = 0 }
        }])
        check(p, L("Моно: одно и то же в оба уха"), \.mono)
        p.add(Push.check(L("Одинаковая громкость треков"), player.state.leveling, hint: L("Тихие треки станут громче, громкие тише")) { [unowned self] on in
            player.state.leveling = on
            player.applyLeveling()
            player.save()
        })
        let repeats: [Repeat] = [.off, .all, .one]
        p.row(L("Повтор"), [Choice.make([L("Выключен"), L("Список"), L("Трек")], repeats.firstIndex(of: player.state.repeat)) { [unowned self] i in player.set(repeat: repeats[i]) }])
        p.add(Push.make(L("Эквалайзер…")) { [unowned self] in player.ui.equalizer.show() })
    }

    private func video(_ p: Page) {
        let s = player.state.settings
        check(p, L("Открывать видео сразу на весь экран"), \.autoFull)
        check(p, L("Декодировать на видеочипе"), \.hardware, hint: L("Меньше греет и бережёт батарею. Выключите, если картинка искажена"))
        check(p, L("Убирать гребёнку у старых записей"), \.deinterlace, hint: L("Для чересстрочного видео с DVD и телевидения"))
        check(p, L("Показывать громкость и время поверх видео"), \.osd)
        check(p, L("Кадры при наведении на полосу перемотки"), \.thumbnails)
        for (i, (name, range)) in [(L("Яркость"), -0.5...0.5), (L("Контраст"), 0.5...1.8), (L("Насыщенность"), 0.0...2.0), (L("Гамма"), 0.5...2.0)].enumerated() {
            let shown = p.text(String(format: "%.2f", s.picture[i]))
            p.row(name, [Slide.make(s.picture[i], range, name: name) { [unowned self] v in
                let v = (v * 20).rounded() / 20
                shown.stringValue = String(format: "%.2f", v)
                if player.state.settings.picture[i] != v { change { $0.picture[i] = v } }
            }, shown])
        }
        p.add(Push.make(L("Обычная картинка")) { [unowned self] in change(again: true) { $0.picture = Settings().picture } })
        choose(p, L("Прятать кнопки"), \.hideAfter, [1.0, 2, 4].map { ($0, L("через \(short($0)) с")) })
        let folder = s.snapshots.map { ($0 as NSString).lastPathComponent } ?? L("Изображения, Sonora")
        p.row(L("Снимки кадров"), [Push.make(folder, hint: L("Выбрать папку")) { [unowned self] in
            let d = NSOpenPanel()
            d.canChooseFiles = false
            d.canChooseDirectories = true
            d.canCreateDirectories = true
            if d.runModal() == .OK, let f = d.url?.path { change(again: true) { $0.snapshots = f } }
        }])
    }

    private func subtitles(_ p: Page) {
        let s = player.state.settings
        p.add(Push.check(L("Показывать субтитры"), player.state.subtitles) { [unowned self] on in
            player.state.subtitles = on
            player.save()
        })
        check(p, L("Находить их самому рядом с фильмом и внутри него"), \.subtitleAuto)
        language(p, L("Язык"), \.subtitleLanguage)
        pick(p, L("Кодировка"), \.subtitleEncoding, [("", L("Определять самой")), ("UTF-8", "UTF-8"), ("CP1251", L("Кириллица, Windows")), ("KOI8-R", L("Кириллица, KOI8")),
                                                 ("CP1252", L("Западная Европа")), ("CP1254", L("Турецкая")), ("GB18030", L("Китайская")), ("SHIFT-JIS", L("Японская"))])
        choose(p, L("Размер"), \.subtitleSize, [(0.8, L("Мелкие")), (1, L("Обычные")), (1.4, L("Крупные")), (1.9, L("Огромные"))])
        let list: [([Int], String)] = [([255, 255, 255], L("Белый")), ([255, 226, 80], L("Жёлтый"))]
        p.row(L("Цвет"), [Choice.make(list.map(\.1), list.firstIndex { $0.0 == s.subtitleColor }) { [unowned self] i in change(again: true) { $0.subtitleColor = list[i].0 } },
                       Well.make(color(s.subtitleColor)) { [unowned self] c in change { $0.subtitleColor = c } }])
        check(p, L("Чёрная обводка"), \.subtitleOutline)
        check(p, L("Тёмная подложка"), \.subtitleBack)
        choose(p, L("Место"), \.subtitleTop, [(false, L("Внизу")), (true, L("Вверху"))])
        p.row(L("Отступ"), [Slide.make(s.subtitleMargin, 4...160, name: L("Отступ")) { [unowned self] v in change { $0.subtitleMargin = v } }])
        p.note(L("Новый язык и кодировка подействуют на следующий открытый фильм."))
    }

    private func list(_ p: Page) {
        choose(p, L("Строки"), \.twoLines, [(false, L("Плотные")), (true, L("В две линии"))])
        check(p, L("Номера треков"), \.numbers)
        check(p, L("Сразу играть то, что добавлено"), \.playAdded)
        choose(p, L("Файл из Finder"), \.replaceList, [(false, L("Добавить к списку")), (true, L("Начать новый список"))])
    }

    private func control(_ p: Page) {
        choose(p, L("Прокрутка"), \.wheel, [(.volume, L("Громкость")), (.seek, L("Перемотка")), (.nothing, L("Ничего"))])
        check(p, L("Щелчок по видео ставит на паузу"), \.clickPause)
        check(p, L("Двойной щелчок раскрывает видео на весь экран"), \.doubleFull)
        choose(p, L("Шаг перемотки"), \.step, [3.0, 5, 10, 15, 30].map { ($0, L("\(short($0)) с")) })
        choose(p, L("Шаг громкости"), \.volumeStep, [0.02, 0.05, 0.1].map { ($0, "\(Int(($0 * 100).rounded()))%") })
    }

    private func keys(_ p: Page) {
        p.note(L("Щёлкните по клавише и нажмите новую. Занятые меняются местами."))
        p.spacing = 4
        for a in Action.allCases {
            let waiting = binding == a
            let b = Push.make(waiting ? L("Нажмите клавишу…") : player.state.settings.key(a).label) { [unowned self] in
                binding = waiting ? nil : a
                build()
            }
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
            if waiting { b.bezelColor = .controlAccentColor }
            b.setAccessibilityLabel("\(a.usual.name): \(b.title)")
            p.row(a.usual.name, [b], left: 160)
        }
        p.space(12)
        p.add(Push.make(L("Вернуть обычные клавиши")) { [unowned self] in
            binding = nil
            change(again: true) { $0.keys = [:] }
        })
    }

    private func ambient(_ p: Page) {
        let v = player.ui.visual, s = player.state.settings
        p.row(L("Визуализация"), [Pick.make(visualNames, s.visual) { [unowned self] i in
            change { $0.visual = i }
            v.play()
        }, Push.make(L("Открыть")) { v.show(ambient: false) }])
        p.row(L("Плавность"), [Choice.make([L("30 кадров, экономно"), L("60 кадров")], s.visualFps == 30 ? 0 : s.visualFps == 60 ? 1 : nil) { [unowned self] i in
            change { $0.visualFps = i == 0 ? 30 : 60 }
            v.play()
        }])
        p.space(16)
        p.row("Ambient mode", [Push.make(L("Открыть")) { v.show(ambient: true) }, Push.make(L("Своё видео…")) { v.addScene() }, Push.make(L("Папка с фото…")) { v.addPhotos(folder: true) }])
        let q = [0, 1080, 1440, 2160]
        p.row(L("Качество"), [Pick.make([L("Авто, для этого Mac \(heightName(bestHeight))"), L("1080p, экономно"), "1440p", "4K"], q.firstIndex(of: s.quality)) { [unowned self] i in
            change { $0.quality = q[i] }
            gallery?.needsDisplay = true
        }])
        p.row(L("Темнее"), [Slide.make(s.dim, 0...0.8, name: L("Темнее")) { [unowned self] x in change { $0.dim = x } }])
        p.row(L("Фоновые звуки"), [Push.make(L("Настроить…")) { [unowned self] in player.ui.calm.show() }])
        p.row(L("Звук сцены"), [Slide.make(s.nature, 0...1, name: L("Звук сцены")) { [unowned self] x in
            change { $0.nature = x }
            v.play()
        }])
        p.row(L("Снимки меняются"), [Pick.make(paces.map(paceName), paces.firstIndex(of: s.photoPace)) { [unowned self] i in
            change { $0.photoPace = paces[i] }
            v.play()
        }])
        check(p, L("Приветствие при входе"), \.greeting)
        check(p, L("Приветствие голосом, на английском"), \.greetingVoice)
        p.note(L("Сцены скачиваются из интернета и хранятся на этом Mac."))
        let g = GalleryView(player)
        g.look = p.look
        g.hints = s.hints
        gallery = g
        g.changedSize = { [unowned self] in fitGallery() }
        p.wide(g)
        height = g.heightAnchor.constraint(equalToConstant: 100)
        height?.isActive = true
        fitGallery()
        player.scenes.refresh()
    }

    func windowDidResize(_ n: Notification) { fitGallery() }

    private func network(_ p: Page) {
        let s = player.state.settings
        choose(p, L("Ждать ответа"), \.timeout, [5, 15, 30, 60].map { ($0, L("\($0) с")) })
        p.row(L("Прокси"), [Field.make(s.proxy, L("http://адрес:порт")) { [unowned self] t in change { $0.proxy = t } }])
        p.row("User-Agent", [Field.make(s.agent, L("Обычный")) { [unowned self] t in change { $0.agent = t } }])
        p.note(L("Действует на радио и прямые ссылки. YouTube и другие сервисы играют в своём плеере."))
    }

    private func update(_ p: Page) {
        p.title("Sonora Media Player \(Updater.version)", 17)
        updateRows(player, p)
        p.add(NSStackView(views: [Push.make(L("Что нового")) { [unowned self] in player.ui.about.show() }, Push.make(L("Подсказки и клавиши")) { [unowned self] in player.ui.tips.show() }]))
    }
}

/// Проверка и установка новой версии.
func updateRows(_ player: Player, _ p: Page) {
    let u = player.updater
    var row: [NSView]
    switch u.status {
    case .available(let r):
        row = [Push.make(L("Обновить до \(r.version)"), hint: r.notes, primary: true) { u.install() }, p.text(L("Вышла новая версия"))]
    case .loading(let part):
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        (bar.minValue, bar.maxValue, bar.doubleValue) = (0, 1, part)
        bar.widthAnchor.constraint(equalToConstant: 170).isActive = true
        row = [bar, p.text(L("Скачиваю, \(Int(part * 100))%"))]
    case .installing: row = [p.text(L("Проверяю и устанавливаю…"))]
    case .ready: row = [Push.make(L("Перезапустить"), primary: true) { Updater.relaunch() }, p.text(L("Новая версия установлена"))]
    default:
        let b = Push.make(L("Проверить обновления")) { u.check() }
        b.isEnabled = !u.busy
        let text = switch u.status {
        case .checking: L("Проверяю…")
        case .latest: L("У вас последняя версия")
        default: ""
        }
        row = [b, p.text(text)]
    }
    let line = NSStackView(views: row)
    p.add(line)
    if case .failed(let e) = u.status { p.note(L("Не получилось: \(e).")) }
    p.add(NSStackView(views: [
        Push.check(L("Проверять раз в день"), player.state.autoUpdate) { on in
            player.state.autoUpdate = on
            player.save()
        },
        Push.make(L("Исходный код на GitHub")) { NSWorkspace.shared.open(URL(string: Updater.home)!) },
    ]))
}

/// Список страниц слева.
private final class SideList: Canvas {
    unowned let player: Player
    weak var owner: SettingsWindow?
    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func paint(_ p: Painter) {
        guard let owner else { return }
        let high = min(28, (bounds.height - 6) / CGFloat(SettingsWindow.pages.count))
        for (i, name) in SettingsWindow.pages.enumerated() {
            let r = CGRect(x: 10, y: CGFloat(i) * high + 2, width: bounds.width - 14, height: high - 2), on = owner.page == i, id = "page \(i)"
            if on { p.fill(r, 5, p.look.raised) }
            p.text(name, P(r.minX + 10, r.midY), p.bold(12), on ? p.look.accent : hover(id) ? p.look.text : p.look.dim, max: r.width - 14)
            if i == SettingsWindow.pages.count - 1 && player.updater.fresh { p.dot(P(r.maxX - 8, r.midY), 3, p.look.accent) }
            area(Area(id: id, rect: r, label: name, value: on ? L("выбрано") : nil, click: { [unowned owner] in owner.turn(to: i) }))
        }
    }
}

/// Три вида маленькими рисунками.
private final class Cards: Canvas {
    unowned let player: Player
    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func paint(_ p: Painter) {
        let w = (bounds.width - 16) / 3
        for (i, kind) in Kind.allCases.enumerated() {
            let r = CGRect(x: CGFloat(i) * (w + 8), y: 0, width: w, height: bounds.height), on = player.state.settings.kind == kind
            card(p, r, kind, on, hover(kind.rawValue))
            area(Area(id: kind.rawValue, rect: r, label: kind.name, value: on ? L("выбрано") : nil, click: { [unowned self] in
                player.state.settings.kind = kind
                player.ui.applySettings()
                needsDisplay = true
            }))
        }
    }

    private func card(_ p: Painter, _ r: CGRect, _ kind: Kind, _ on: Bool, _ over: Bool) {
        let l = Look.sample(kind, light: p.look.light)
        let v = CGRect(r.minX, r.minY, r.maxX, r.maxY - 20)
        p.fill(v, 6, l.body)
        func bar(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat, _ h: CGFloat, _ color: NSColor) { p.fill(CGRect(v.minX + x0, y - h / 2, v.minX + x1, y + h / 2), 1, color) }
        let w = v.width
        switch kind {
        case .classic:
            p.fill(CGRect(v.minX + 7, v.minY + 6, v.maxX - 7, v.maxY - 20), 3, l.display)
            let n = Int((w - 26) / 4)
            for k in 0..<max(n, 0) {
                let x = 13 + CGFloat(k) * 4
                bar(x, x + 2.4, v.minY + 22, 4 + 12 * abs(sin(CGFloat(k) * 0.9)), k < n / 2 ? l.accent : l.idle)
            }
            p.dot(P(v.midX, v.maxY - 10), 6, l.accent)
        case .future:
            let c = P(v.minX + 28, v.midY)
            p.glow(c, 26, l.accent, 0.25)
            p.ring(c, 13, 2, l.accent)
            for k in 0..<18 {
                let a = CGFloat(k) / 9 * .pi
                let d = P(cos(a), sin(a))
                let long: CGFloat = 17 + 5 * abs(sin(CGFloat(k) * 1.7))
                p.line([c + d * 16, c + d * long], 1.4, l.second)
            }
            bar(58, w - 10, c.y - 9, 5, l.text)
            bar(58, w - 24, c.y + 1, 3, l.dim)
            bar(58, w - 10, c.y + 11, 2, l.second)
        case .minimal:
            p.fill(CGRect(x: v.minX + 9, y: v.midY - 15, width: 20, height: 20), 3, l.idle)
            bar(36, w - 16, v.midY - 10, 4, l.text)
            bar(36, w - 34, v.midY - 1, 3, l.dim)
            bar(9, w - 9, v.midY + 14, 2, l.idle)
            bar(9, w * 0.5, v.midY + 14, 2, l.accent)
        }
        p.outline(v, 6, on ? p.look.accent : over ? p.look.dim : p.look.edge, on ? 2 : 1)
        p.text(kind.name, P(v.midX, r.maxY - 8), p.regular(11.5), on ? p.look.text : p.look.dim, .center, max: w)
    }
}

/// Готовые цвета кружками.
private final class Swatches: Canvas {
    unowned let player: Player
    init(_ p: Player) { player = p; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func paint(_ p: Painter) {
        let s = player.state.settings
        var own: [([Int]?, NSColor, String)] = [(nil, Look.sample(s.kind, light: p.look.light).accent, L("Как в виде"))]
        for (c, name) in colors { own.append((c, color(c), name)) }
        for (i, (value, ink, name)) in own.enumerated() {
            let c = P(12 + CGFloat(i) * 24, 12), on = s.accent == value
            p.dot(c, 6.5, ink)
            if on || hover(name) { p.ring(c, 9, 1.5, on ? p.look.text : p.look.dim) }
            area(Area(id: name, rect: CGRect(center: c, 22, 24), label: name, hint: name, value: on ? L("выбрано") : nil, click: { [unowned self] in
                player.state.settings.accent = value
                player.ui.applySettings()
                needsDisplay = true
            }))
        }
    }
}
