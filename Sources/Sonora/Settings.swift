import AppKit

/// Вид плеера.
enum Kind: String, Codable, CaseIterable {
    case classic = "Classic", future = "Future", minimal = "Minimal"

    var name: String {
        switch self {
        case .classic: L("Классический")
        case .future: L("Футуристический")
        case .minimal: L("Минималистический")
        }
    }

    /// Обычная ширина окна, наименьшая ширина, высота.
    var size: (usual: CGFloat, least: CGFloat, height: CGFloat) {
        switch self {
        case .classic: (460, 440, 178)
        case .future: (460, 440, 214)
        case .minimal: (400, 350, 98)
        }
    }
}

/// Форма спектра.
enum Spectrum: String, Codable, CaseIterable {
    case blocks = "Blocks", columns = "Columns", line = "Line", off = "Off"

    var name: String {
        switch self {
        case .blocks: L("Кубики")
        case .columns: L("Столбики")
        case .line: L("Линия")
        case .off: L("Выключен")
        }
    }

    /// Щелчок по спектру меняет форму, но не прячет его: по пустому месту уже не щёлкнуть. Выключается он в настройках.
    var next: Spectrum {
        let all = Self.allCases.filter { $0 != .off }
        return all[((all.firstIndex(of: self) ?? -1) + 1) % all.count]
    }
}

enum Mode: String, Codable { case dark = "Dark", light = "Light", system = "System" }

/// Что делает прокрутка над плеером и видео.
enum Wheel: String, Codable { case volume = "Volume", seek = "Seek", nothing = "Nothing" }

/// Языки дорожек: название и коды, которые встречаются в файлах.
let languages: [(name: String, codes: [String])] = [
    ("Русский", ["rus", "ru"]),
    ("English", ["eng", "en"]),
    ("O‘zbekcha", ["uzb", "uz"]),
    ("Українська", ["ukr", "uk"]),
    ("Türkçe", ["tur", "tr"]),
    ("Deutsch", ["ger", "deu", "de"]),
    ("Français", ["fre", "fra", "fr"]),
    ("Español", ["spa", "es"]),
    ("日本語", ["jpn", "ja"]),
]

let zooms: [Double] = [0.8, 0.9, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0]
let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3]

struct Settings: Codable, Equatable {
    /// Язык приложения; пустая строка значит как в macOS.
    var language = ""
    var kind = Kind.classic
    var zoom = 1.0
    /// Свой цвет вместо цвета вида.
    var accent: [Int]?
    var mode = Mode.dark
    var spectrum = Spectrum.blocks
    /// Спектр от зелёного к красному, иначе в цвет плеера.
    var rainbow = true
    var peaks = true
    var hints = true

    var step = 5.0
    var volumeStep = 0.05
    /// Вернуть последний трек при запуске и сразу играть.
    var resume = true
    var autoplay = false
    /// Помнить место в длинных записях.
    var places = true
    /// Открывать на паузе; переходить ли к следующему самому.
    var openPaused = false
    var autoNext = true
    /// Громкость при запуске, если она должна быть всегда одной.
    var startVolume: Double?
    var mediaKeys = true
    var device: String?
    var soundLanguage = ""
    /// Усиление, дБ, и баланс от -1 до 1.
    var boost = 0.0
    var balance = 0.0
    var mono = false

    var wheel = Wheel.volume
    var doubleFull = true
    var hideAfter = 2.0
    var osd = true
    var thumbnails = true
    var hardware = true
    var deinterlace = false
    /// Яркость, контраст, насыщенность, гамма.
    var picture = [0.0, 1.0, 1.0, 1.0]

    var subtitleAuto = true
    var subtitleLanguage = ""
    var subtitleEncoding = ""
    var subtitleOutline = true
    var subtitleTop = false
    var subtitleMargin = 28.0
    var subtitleSize = 1.0
    var subtitleColor = [255, 255, 255]
    var subtitleBack = true

    var agent = ""
    var proxy = ""
    var timeout = 15

    var visual = 0
    var visualFps = 60
    /// Сцена Ambient mode: её имя или путь к своему видео.
    var ambient = ""
    var scenes: [String] = []
    /// Свои фотографии: файлы и папки.
    var photos: [String] = []
    /// Сколько секунд виден один снимок в фоторежиме.
    var photoPace = 20.0
    /// Приветствие при входе в Ambient mode: надпись и голос.
    var greeting = true
    var greetingVoice = true
    /// Высота кадра Ambient mode; 0 значит по мощности процессора.
    var quality = 0
    /// Громкость звуков природы.
    var nature = 0.0
    /// Затемнение сцены, от 0 до 0.8.
    var dim = 0.0

    var autoFull = false
    var clickPause = true
    var snapshots: String?

    var twoLines = false
    var numbers = true
    var playAdded = false
    /// Файл из Finder заменяет список, а не добавляется к нему.
    var replaceList = false

    /// Только изменённые клавиши: действие и имя клавиши.
    var keys: [String: String] = [:]
    var width = 0.0

    /// Числа из файла могли быть любыми, поэтому держим их в пределах.
    mutating func repair() {
        func hold(_ x: inout Double, _ from: Double, _ to: Double) { x = x.isFinite ? min(max(x, from), to) : from }
        hold(&zoom, 0.8, 2)
        hold(&step, 1, 120)
        hold(&volumeStep, 0.01, 0.2)
        hold(&boost, 0, 10)
        hold(&balance, -1, 1)
        hold(&hideAfter, 0.5, 30)
        hold(&subtitleMargin, 0, 300)
        hold(&subtitleSize, 0.3, 4)
        hold(&nature, 0, 1)
        hold(&photoPace, 5, 3600)
        hold(&dim, 0, 0.8)
        hold(&width, 0, 4000)
        timeout = min(max(timeout, 2), 300)
        visual = min(max(visual, 0), 7)
        visualFps = min(max(visualFps, 15), 120)
        if picture.count != 4 || picture.contains(where: { !$0.isFinite }) { picture = [0, 1, 1, 1] }
        if subtitleColor.count != 3 { subtitleColor = [255, 255, 255] }
        if accent?.count != 3 { accent = nil }
        if let v = startVolume { startVolume = min(max(v, 0), 1) }
    }
}

/// Клавиша по её месту на клавиатуре: в русской раскладке всё работает так же.
struct Key: Equatable {
    let name: String
    let code: UInt16
    let label: String

    static let all: [Key] = {
        let letters: [(String, UInt16)] = [
            ("A", 0), ("S", 1), ("D", 2), ("F", 3), ("H", 4), ("G", 5), ("Z", 6), ("X", 7), ("C", 8), ("V", 9), ("B", 11),
            ("Q", 12), ("W", 13), ("E", 14), ("R", 15), ("Y", 16), ("T", 17), ("O", 31), ("U", 32), ("I", 34), ("P", 35),
            ("L", 37), ("J", 38), ("K", 40), ("N", 45), ("M", 46),
            ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("9", 25), ("7", 26), ("8", 28), ("0", 29),
            ("F1", 122), ("F2", 120), ("F3", 99), ("F4", 118), ("F5", 96), ("F6", 97), ("F7", 98), ("F8", 100),
            ("F9", 101), ("F10", 109), ("F11", 103), ("F12", 111),
        ]
        let signs: [(String, UInt16, String)] = [
            ("Space", 49, L("пробел")), ("Left", 123, "←"), ("Right", 124, "→"), ("Up", 126, "↑"), ("Down", 125, "↓"),
            ("OpenBracket", 33, "["), ("CloseBracket", 30, "]"), ("Minus", 27, "-"), ("Equals", 24, "="),
            ("Backslash", 42, "\\"), ("Semicolon", 41, ";"), ("Quote", 39, "'"), ("Comma", 43, ","), ("Period", 47, "."),
            ("Slash", 44, "/"), ("Backtick", 50, "`"), ("Home", 115, "Home"), ("End", 119, "End"),
            ("PageUp", 116, "Page Up"), ("PageDown", 121, "Page Down"),
        ]
        return letters.map { Key(name: $0.0, code: $0.1, label: $0.0) } + signs.map { Key(name: $0.0, code: $0.1, label: $0.2) }
    }()

    static func named(_ name: String) -> Key? { all.first { $0.name == name } }
    static func code(_ code: UInt16) -> Key? { all.first { $0.code == code } }
}

enum Action: String, CaseIterable {
    case toggle, next, previous, forward, back, louder, quieter, mute, faster, slower, full, subtitles, visual, tips

    var usual: (name: String, key: String) {
        switch self {
        case .toggle: (L("Играть или пауза"), "Space")
        case .next: (L("Следующий"), "N")
        case .previous: (L("Предыдущий"), "P")
        case .forward: (L("Вперёд"), "Right")
        case .back: (L("Назад"), "Left")
        case .louder: (L("Громче"), "Up")
        case .quieter: (L("Тише"), "Down")
        case .mute: (L("Выключить звук"), "M")
        case .faster: (L("Быстрее"), "CloseBracket")
        case .slower: (L("Медленнее"), "OpenBracket")
        case .full: (L("Видео на весь экран"), "F")
        case .subtitles: (L("Субтитры"), "S")
        case .visual: (L("Визуализация"), "V")
        case .tips: (L("Подсказки"), "F1")
        }
    }
}

extension Settings {
    func key(_ action: Action) -> Key {
        keys[action.rawValue].flatMap(Key.named) ?? Key.named(action.usual.key)!
    }

    func action(_ code: UInt16) -> Action? { Action.allCases.first { key($0).code == code } }

    /// Назначает клавишу. Если она занята, действия меняются клавишами.
    mutating func bind(_ action: Action, _ new: Key) {
        let before = key(action)
        if let busy = Action.allCases.first(where: { $0 != action && key($0) == new }) {
            keys[busy.rawValue] = before.name
        }
        keys[action.rawValue] = new.name
    }

    /// Подставляет клавиши вместо `{действие}`.
    func fill(_ text: String) -> String {
        guard text.contains("{") else { return text }
        var out = text
        for a in Action.allCases { out = out.replacingOccurrences(of: "{\(a.rawValue)}", with: key(a).label) }
        return out.replacingOccurrences(of: "{step}", with: short(step))
    }
}

/// «5», «0.75»: без лишних нулей.
func short(_ x: Double) -> String { String(format: "%g", x) }
