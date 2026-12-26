import AppKit

/// Подсказки: клавиша или место и что от них будет.
private let tipsText: [(String, [(String, String)])] = [
    (L("Начать"), [
        (L("Мышью"), L("Перетащите файлы или папку в любое окно Sonora")),
        ("⌘O", L("Выбрать файлы, ⇧⌘O: целую папку")),
        ("⌘V", L("Открыть скопированную ссылку: YouTube, радио, видео")),
        ("Finder", L("Правый щелчок по файлу, «Открыть в программе», Sonora")),
    ]),
    (L("Играть"), [
        ("{toggle}", L("Играть или пауза")),
        ("{back} {forward}", L("Назад и вперёд на {step} секунд, с ⇧ в шесть раз дальше")),
        ("{louder} {quieter}", L("Громкость. {mute} выключает звук")),
        ("{next}, {previous}", L("Следующий и предыдущий")),
        ("{slower} {faster}", L("Медленнее и быстрее, голос не искажается")),
        (L("Волна"), L("Щёлкните в любом месте, чтобы перейти туда")),
        (L("Время"), L("Щёлкните по цифрам, чтобы видеть, сколько осталось")),
        (L("Отрезок A-B"), L("В кнопке «…»: первый раз начало, второй раз конец")),
        (L("Закладка"), L("В кнопке «…». Правый щелчок по метке удаляет её")),
    ]),
    (L("Видео"), [
        ("{full}", L("На весь экран. Или двойной щелчок по картинке, Esc возвращает")),
        ("{subtitles}", L("Показать или скрыть субтитры")),
        (L("Правый щелчок"), L("Звуковая дорожка, субтитры, скорость, пропорции")),
        ("⇧⌘S", L("Снимок кадра. Папка выбирается в настройках")),
        ("⌘T", L("Держать окна поверх других")),
    ]),
    (L("Плейлист"), [
        (L("Двойной щелчок"), L("Включить трек. Enter делает то же с выделенным")),
        (L("Мышью"), L("Тащите строки, чтобы поменять порядок")),
        (L("⌘ и ⇧"), L("С щелчком выделяют несколько. ⌘A выделяет всё")),
        ("Delete", L("Убрать выделенное. ⌘Z вернёт")),
        ("⌘F", L("Поиск")),
        (L("Правый щелчок"), L("«Играть следующим» ставит трек в очередь")),
        (L("Список"), L("Сортировка, сохранение и открытие плейлистов")),
    ]),
    (L("Окна"), [
        (L("Прилипание"), L("Поднесите плейлист к низу плеера, а видео к верху")),
        (L("Двойной щелчок"), L("По заголовку окна отрывает его или возвращает")),
        ("⌘1 ⌘2 ⌘3", L("Плейлист, эквалайзер, видео")),
    ]),
    (L("Ещё"), [
        ("⌘,", L("Настройки: три вида, размер, цвета, свои клавиши")),
        ("{visual}, ⌘4", L("Визуализация: восемь картинок")),
        ("⌘5", L("Ambient mode: видео, фотографии и заставки Apple под музыку")),
        ("⌘6", L("Фоновые звуки: дождь, прибой, космос, хор, всего 25")),
        ("⌘+ ⌘-", L("Весь плеер крупнее или мельче")),
        (L("Спектр"), L("Щелчок меняет форму, правый щелчок убирает. Вернуть: кнопка «…»")),
        (L("Кнопка «…»"), L("Скорость, отрезок, закладка, спектр, таймер сна, громкость")),
        (L("Эквалайзер"), L("Двойной щелчок по ползунку возвращает его в ноль")),
    ]),
]

final class TipsWindow: SideWindow {
    private let root = Flipped()
    init(_ player: Player) {
        super.init(player, L("Подсказки"), NSSize(width: 470, height: 480), least: NSSize(width: 380, height: 260))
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
        p.title(L("Что умеет Sonora"), 17)
        p.note(L("Наведите мышь на любую кнопку: появится подсказка и клавиша."))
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
        super.init(player, L("О программе"), NSSize(width: 440, height: 480), least: NSSize(width: 380, height: 280))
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
        let name = NSStackView(views: [Page.label("Sonora Media Player", .systemFont(ofSize: 19, weight: .semibold), l.text), Page.label(L("Версия \(Updater.version)"), .systemFont(ofSize: 13), l.dim)])
        name.orientation = .vertical
        name.alignment = .leading
        let head = NSStackView(views: [disc, name])
        head.spacing = 18
        p.add(head)
        p.space(14)
        if let tune = Self.tune {
            p.add(Push.make(L("Включить мелодию Sonora")) { [unowned self] in player.open([tune]) })
        }
        updateRows(player, p)
        for line in (Self.resource("CHANGELOG", "md") ?? "").split(separator: "\n") {
            if line.hasPrefix("## ") {
                p.space(16)
                p.title(L("Версия \(line.dropFirst(3))"), 15)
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
            (L("Ссылки"), L("YouTube, Vimeo, Twitch и другие сервисы играют в их собственном плеере. Эквалайзер и спектр действуют на файлы и прямые ссылки.")),
            (L("Видео и редкие форматы"), L("Работают через FFmpeg (лицензия LGPL 2.1) и dav1d (BSD). Исходный код и способ сборки лежат на GitHub, лицензии внутри приложения.")),
        ] {
            p.space(16)
            p.title(title, 15)
            p.note(text)
        }
        if let f = Bundle.main.url(forResource: "Licenses", withExtension: "txt") { p.add(Push.make(L("Лицензии")) { NSWorkspace.shared.open(f) }) }
        let v = scrolling(p, insets: NSEdgeInsets(top: 8, left: 20, bottom: 18, right: 20))
        v.frame = NSRect(x: 0, y: 34, width: root.bounds.width, height: root.bounds.height - 34)
        v.autoresizingMask = [.width, .height]
        root.addSubview(v)
    }
}
