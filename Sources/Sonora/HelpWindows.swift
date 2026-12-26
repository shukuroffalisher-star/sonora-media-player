import AppKit

/// Подсказки: клавиша или место и что от них будет.
private let tipsText: [(String, [(String, String)])] = [
    ("Начать", [
        ("Мышью", "Перетащите файлы или папку в любое окно Sonora"),
        ("⌘O", "Выбрать файлы, ⇧⌘O: целую папку"),
        ("⌘V", "Открыть скопированную ссылку: YouTube, радио, видео"),
        ("Finder", "Правый щелчок по файлу, «Открыть в программе», Sonora"),
    ]),
    ("Играть", [
        ("{toggle}", "Играть или пауза"),
        ("{back} {forward}", "Назад и вперёд на {step} секунд, с ⇧ в шесть раз дальше"),
        ("{louder} {quieter}", "Громкость. {mute} выключает звук"),
        ("{next}, {previous}", "Следующий и предыдущий"),
        ("{slower} {faster}", "Медленнее и быстрее, голос не искажается"),
        ("Волна", "Щёлкните в любом месте, чтобы перейти туда"),
        ("Время", "Щёлкните по цифрам, чтобы видеть, сколько осталось"),
        ("Отрезок A-B", "В кнопке «…»: первый раз начало, второй раз конец"),
        ("Закладка", "В кнопке «…». Правый щелчок по метке удаляет её"),
    ]),
    ("Видео", [
        ("{full}", "На весь экран. Или двойной щелчок по картинке, Esc возвращает"),
        ("{subtitles}", "Показать или скрыть субтитры"),
        ("Правый щелчок", "Звуковая дорожка, субтитры, скорость, пропорции"),
        ("⇧⌘S", "Снимок кадра. Папка выбирается в настройках"),
        ("⌘T", "Держать окна поверх других"),
    ]),
    ("Плейлист", [
        ("Двойной щелчок", "Включить трек. Enter делает то же с выделенным"),
        ("Мышью", "Тащите строки, чтобы поменять порядок"),
        ("⌘ и ⇧", "С щелчком выделяют несколько. ⌘A выделяет всё"),
        ("Delete", "Убрать выделенное. ⌘Z вернёт"),
        ("⌘F", "Поиск"),
        ("Правый щелчок", "«Играть следующим» ставит трек в очередь"),
        ("Список", "Сортировка, сохранение и открытие плейлистов"),
    ]),
    ("Окна", [
        ("Прилипание", "Поднесите плейлист к низу плеера, а видео к верху"),
        ("Двойной щелчок", "По заголовку окна отрывает его или возвращает"),
        ("⌘1 ⌘2 ⌘3", "Плейлист, эквалайзер, видео"),
    ]),
    ("Ещё", [
        ("⌘,", "Настройки: три вида, размер, цвета, свои клавиши"),
        ("{visual}, ⌘4", "Визуализация: восемь картинок"),
        ("⌘5", "Ambient mode: тёмные спокойные сцены под музыку"),
        ("⌘6", "Фоновые звуки: дождь, прибой, огонь, тихая музыка"),
        ("⌘+ ⌘-", "Весь плеер крупнее или мельче"),
        ("Спектр", "Щелчок меняет форму, правый щелчок убирает. Вернуть: кнопка «…»"),
        ("Кнопка «…»", "Скорость, отрезок, закладка, спектр, таймер сна, громкость"),
        ("Эквалайзер", "Двойной щелчок по ползунку возвращает его в ноль"),
    ]),
]

final class TipsWindow: SideWindow {
    private let root = Flipped()
    init(_ player: Player) {
        super.init(player, "Подсказки", NSSize(width: 470, height: 480), least: NSSize(width: 380, height: 260))
        window.contentView = root
    }
    // клавиши могли переназначить
    override func restyle() {
        super.restyle()
        if !open && root.subviews.isEmpty == false { return }
        build()
    }
    override func show() {
        build()
        super.show()
    }
    private func build() {
        root.subviews.forEach { $0.removeFromSuperview() }
        let l = look, s = player.state.settings, p = Page(l, spacing: 5)
        p.title("Что умеет Sonora", 17)
        p.note("Наведите мышь на любую кнопку: появится подсказка и клавиша.")
        for (title, rows) in tipsText {
            p.space(18)
            p.wide(Page.label(title, .systemFont(ofSize: 13, weight: .semibold), l.accent))
            for (key, text) in rows {
                let k = Page.label(s.fill(key), .systemFont(ofSize: 12, weight: .semibold), l.text)
                k.widthAnchor.constraint(equalToConstant: 112).isActive = true
                let t = Page.label(s.fill(text), .systemFont(ofSize: 12), l.dim)
                let row = NSStackView(views: [k, t])
                row.alignment = .top
                row.spacing = 8
                p.wide(row)
            }
        }
        let v = scrolling(p, insets: NSEdgeInsets(top: 8, left: 20, bottom: 18, right: 20))
        v.frame = NSRect(x: 0, y: 34, width: root.bounds.width, height: root.bounds.height - 34)
        v.autoresizingMask = [.width, .height]
        root.addSubview(v)
    }
}

final class AboutWindow: SideWindow {
    private let root = Flipped()
    init(_ player: Player) {
        super.init(player, "О программе", NSSize(width: 440, height: 480), least: NSSize(width: 380, height: 280))
        window.contentView = root
    }
    override func restyle() {
        super.restyle()
        if open, shownLook != look { build() }
    }
    override func show() {
        if !open { build() }
        super.show()
    }
    private var shownLook: Look?
    func refreshUpdate() { if open { build() } }

    private static var tune: String? { Bundle.main.path(forResource: "Sonora Theme", ofType: "m4a") }
    private static func resource(_ name: String, _ type: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: type).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private final class Disc: Canvas {
        override func paint(_ p: Painter) { p.disc(bounds, "Sonora!", 0.6) }
    }

    private func build() {
        root.subviews.forEach { $0.removeFromSuperview() }
        let l = look, p = Page(l, spacing: 6)
        shownLook = l
        let disc = Disc(frame: .zero)
        disc.look = l
        disc.widthAnchor.constraint(equalToConstant: 72).isActive = true
        disc.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let name = NSStackView(views: [Page.label("Sonora Media Player", .systemFont(ofSize: 19, weight: .semibold), l.text), Page.label("Версия \(Updater.version)", .systemFont(ofSize: 13), l.dim)])
        name.orientation = .vertical
        name.alignment = .leading
        let head = NSStackView(views: [disc, name])
        head.spacing = 18
        p.add(head)
        p.space(14)
        if let tune = Self.tune {
            p.add(Push.make("Включить мелодию Sonora") { [unowned self] in player.open([tune]) })
        }
        updateRows(player, p)
        for line in (Self.resource("CHANGELOG", "md") ?? "").split(separator: "\n") {
            if line.hasPrefix("## ") {
                p.space(16)
                p.title("Версия \(line.dropFirst(3))", 15)
            } else if line.hasPrefix("- ") {
                let dot = Page.label("•", .systemFont(ofSize: 12), l.accent)
                dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
                let row = NSStackView(views: [dot, Page.label(String(line.dropFirst(2)), .systemFont(ofSize: 12), l.dim)])
                row.alignment = .top
                row.spacing = 6
                p.wide(row)
            }
        }
        for (title, text) in [
            ("Ссылки", "YouTube, Vimeo, Twitch и другие сервисы играют в их собственном плеере. Эквалайзер и спектр действуют на файлы и прямые ссылки."),
            ("Видео и редкие форматы", "Работают через FFmpeg (лицензия LGPL 2.1) и dav1d (BSD). Исходный код и способ сборки лежат на GitHub, лицензии внутри приложения."),
        ] {
            p.space(16)
            p.title(title, 15)
            p.note(text)
        }
        if let f = Bundle.main.url(forResource: "Licenses", withExtension: "txt") { p.add(Push.make("Лицензии") { NSWorkspace.shared.open(f) }) }
        let v = scrolling(p, insets: NSEdgeInsets(top: 8, left: 20, bottom: 18, right: 20))
        v.frame = NSRect(x: 0, y: 34, width: root.bounds.width, height: root.bounds.height - 34)
        v.autoresizingMask = [.width, .height]
        root.addSubview(v)
    }
}
