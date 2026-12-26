import Foundation

let audioTypes: Set<String> = ["mp3", "flac", "wav", "ogg", "oga", "m4a", "m4b", "aac", "opus", "wma", "aif", "aiff", "ape", "mka", "ac3", "dts", "wv", "caf"]
let videoTypes: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "ts", "m2ts", "mts", "3gp", "ogv", "vob"]
let listTypes: Set<String> = ["m3u", "m3u8", "pls"]
let subtitleTypes = ["srt", "ass", "ssa", "vtt"]

func ending(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }
func isVideo(_ path: String) -> Bool { !isLink(path) && videoTypes.contains(ending(path)) }
func isMedia(_ path: String) -> Bool { audioTypes.contains(ending(path)) || videoTypes.contains(ending(path)) }
func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

/// Разворачивает файлы и папки в список музыки и видео.
func collect(_ paths: [String]) -> [String] {
    var found: [String] = []
    for path in paths {
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder) else {
            if isLink(path) { found.append(path) }
            continue
        }
        if folder.boolValue {
            let url = URL(fileURLWithPath: path)
            let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            var inside: [String] = []
            while let file = all?.nextObject() as? URL {
                let regular = (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
                if regular && isMedia(file.path) { inside.append(file.path) }
            }
            // «2» раньше «10», как в Finder
            found += inside.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } else if listTypes.contains(ending(path)) {
            let data = FileManager.default.contents(atPath: path) ?? Data()
            found += parseList(readText(data), folder: (path as NSString).deletingLastPathComponent)
        } else if isMedia(path) {
            found.append(path)
        }
    }
    return found
}

/// Старые файлы часто не в UTF-8.
func readText(_ data: Data) -> String {
    String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251) ?? String(decoding: data, as: UTF8.self)
}

/// Плейлисты M3U и PLS. Пути в них бывают относительными.
func parseList(_ text: String, folder: String) -> [String] {
    var text = text
    if text.hasPrefix("\u{feff}") { text.removeFirst() }
    return text.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("[") || line.hasPrefix("#") { return nil }
        if let cut = line.firstIndex(of: "=") {
            let key = line[..<cut]
            let service = { (name: String) in key.hasPrefix(name) && key.dropFirst(name.count).allSatisfy(\.isNumber) }
            if service("File") {
                line = String(line[line.index(after: cut)...])
            } else if service("Title") || service("Length") || key == "NumberOfEntries" || key == "Version" {
                return nil
            }
        }
        if isLink(line) { return line }
        if line.hasPrefix("file://"), let url = URL(string: line) { line = url.path }
        let path = line.hasPrefix("/") ? line : ((folder as NSString).appendingPathComponent(line) as NSString).standardizingPath
        return isMedia(path) ? path : nil
    }
}

func writeList(_ items: [(path: String, title: String, duration: Double)]) -> String {
    items.reduce("#EXTM3U\n") { out, i in
        let seconds = i.duration > 0 ? Int(i.duration.rounded()) : -1
        return out + "#EXTINF:\(seconds),\(i.title.replacingOccurrences(of: "\n", with: " "))\n\(i.path)\n"
    }
}

/// Новый порядок, если выделенные строки перетащить на место `to`.
func reorder(_ count: Int, marked: IndexSet, to: Int) -> [Int] {
    let to = min(max(to, 0), count)
    let rest = { (r: Range<Int>) in r.filter { !marked.contains($0) } }
    return rest(0..<to) + marked.filter { $0 < count } + rest(to..<count)
}

/// Повтор отрезка: первое нажатие ставит начало, второе конец, третье сбрасывает.
enum AbLoop: Equatable {
    case off, start(Double), range(Double, Double)

    func press(_ at: Double) -> AbLoop {
        switch self {
        case .off: .start(at)
        // слишком короткий или обратный отрезок не принимаем
        case .start(let a): at - a >= 0.5 ? .range(a, at) : .start(a)
        case .range: .off
        }
    }

    func jump(_ at: Double) -> Double? {
        if case .range(let a, let b) = self, at >= b { return a }
        return nil
    }
}

enum Repeat: String, Codable { case off = "Off", all = "All", one = "One" }

/// Место, с которого стоит продолжить. Для песен это не нужно, а в самом
/// начале и конце записи бессмысленно.
func resumePoint(_ position: Double, _ duration: Double) -> Double? {
    duration >= 600 && position > 30 && position < duration - 30 ? position : nil
}

/// Следующий трек после `current`. `manual`: нажата кнопка «вперёд».
func nextIndex(_ current: Int, _ count: Int, _ again: Repeat, manual: Bool) -> Int? {
    if count == 0 { return nil }
    if again == .one && !manual { return min(current, count - 1) }
    if current + 1 < count { return current + 1 }
    return again == .off ? nil : 0
}

struct Meta: Codable, Equatable {
    var duration = 0.0
    var title = ""
    var artist = ""
    var album = ""

    var by: String? {
        let parts = [artist, album].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// Положение окна, которое сохраняется между запусками. Точка слева сверху.
struct Panel: Codable, Equatable {
    var open = true
    var docked = true
    var pos = [200.0, 200.0]
    var size = [460.0, 210.0]
}

struct Last: Codable, Equatable {
    var path: String
    var position: Double

    init(path: String, position: Double) { (self.path, self.position) = (path, position) }
    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        path = try list.decode(String.self)
        position = try list.decode(Double.self)
    }
    func encode(to encoder: Encoder) throws {
        var list = encoder.unkeyedContainer()
        try list.encode(path)
        try list.encode(position)
    }
}

struct Equalizer: Codable, Equatable {
    var on = false
    var pre = 0.0
    var bands = [Double](repeating: 0, count: 10)
}

/// Всё, что переживает перезапуск. Лежит там же и в том же виде, что и раньше.
struct State: Codable, Equatable {
    var playlist: [String] = []
    var bookmarks: [String: [Double]] = [:]
    var volume = 0.8
    var `repeat` = Repeat.off
    var shuffle = false
    /// Где остановились в длинных записях.
    var positions: [String: Double] = [:]
    var last: Last?
    var subtitles = true
    /// Названия ссылок, которые сообщил сайт.
    var titles: [String: String] = [:]
    var meta: [String: Meta] = [:]
    var settings = Settings()
    var equalizer = Equalizer()
    /// Фоновые звуки. Включены ли они, не запоминается: при запуске плеер молчит.
    var calm = CalmMix()
    /// Показывать, сколько осталось.
    var remaining = false
    var onTop = false
    /// Выравнивать громкость треков.
    var leveling = false
    /// Подсказки при первом запуске уже показаны.
    var welcomed = false
    /// Окно «Знакомство» уже показано.
    var introduced = false
    var autoUpdate = true
    /// Когда последний раз искали новую версию, секунды.
    var checked = 0
    var playlistWindow = Panel()
    var videoWindow = Panel(size: [640, 360])
    /// Где стоял плеер.
    var mainPlace: [Double]?

    func title(_ path: String) -> String {
        if let t = titles[path] ?? meta[path]?.title, !t.isEmpty { return t }
        return isLink(path) ? linkTitle(path) : ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }
    func duration(_ path: String) -> Double { meta[path]?.duration ?? 0 }

    static var folder: URL {
        // через HOME, чтобы проверять можно было на отдельном профиле
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()).appendingPathComponent("Library/Application Support/Sonora")
    }
    static var file: URL { folder.appendingPathComponent("state.json") }

    static func load(_ file: URL = file) -> State {
        guard let data = try? Data(contentsOf: file) else { return State() }
        guard let state = read(data) else {
            // не читается совсем: старый файл откладываем, а не затираем
            try? FileManager.default.removeItem(at: file.appendingPathExtension("broken"))
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("broken"))
            return State()
        }
        return state
    }

    /// Недостающее берёт из обычных настроек, непонятное пропускает.
    static func read(_ data: Data) -> State? {
        guard let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.keyEncodingStrategy = .custom { Name(snake($0.last!)) }
        decoder.keyDecodingStrategy = .custom { Name(camel($0.last!)) }
        guard var tree = (try? JSONSerialization.jsonObject(with: encoder.encode(State()))) as? [String: Any] else { return nil }
        let plain = tree
        for (key, value) in saved { tree[key] = merge(plain[key], value) }
        for _ in 0..<60 {
            do {
                var state = try decoder.decode(State.self, from: JSONSerialization.data(withJSONObject: tree))
                state.repair()
                return state
            } catch let e as DecodingError {
                let path: [CodingKey]
                switch e {
                case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): path = c.codingPath
                case .keyNotFound(let k, let c): path = c.codingPath + [k]
                @unknown default: return State()
                }
                guard let first = path.first.map({ snake($0) }) else { return State() }
                if first == "settings", path.count > 1, var s = tree[first] as? [String: Any], let d = plain[first] as? [String: Any] {
                    let key = snake(path[1])
                    s[key] = d[key]
                    tree[first] = s
                } else {
                    tree[first] = plain[first]
                }
            } catch { return State() }
        }
        return State()
    }

    private static func merge(_ usual: Any?, _ saved: Any) -> Any {
        guard var out = usual as? [String: Any], !out.isEmpty, let s = saved as? [String: Any] else { return saved }
        for (k, v) in s { out[k] = v }
        return out
    }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { Name(State.snake($0.last!)) }
        return try encoder.encode(self)
    }

    /// Пути и названия в словарях тоже ключи, их менять нельзя.
    struct Name: CodingKey {
        var stringValue: String
        var intValue: Int?
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    private static let names: [String: String] = {
        var all: [String: String] = [:]
        for object in [State(), Settings(), Panel(), Meta(), Equalizer()] as [Any] {
            for child in Mirror(reflecting: object).children {
                guard let name = child.label else { continue }
                all[name] = name.reduce("") { $0 + ($1.isUppercase ? "_" : "") + $1.lowercased() }
            }
        }
        return all
    }()
    private static let back = Dictionary(uniqueKeysWithValues: names.map { ($1, $0) })
    private static func snake(_ k: CodingKey) -> String { names[k.stringValue] ?? k.stringValue }
    private static func camel(_ k: CodingKey) -> String { back[k.stringValue] ?? k.stringValue }

    private mutating func repair() {
        volume = volume.isFinite ? min(max(volume, 0), 1) : 0.8
        if equalizer.bands.count != 10 { equalizer = Equalizer() }
        equalizer.pre = min(max(equalizer.pre, -12), 12)
        equalizer.bands = equalizer.bands.map { min(max($0, -12), 12) }
        for path in [\State.playlistWindow, \State.videoWindow] {
            var p = self[keyPath: path]
            if p.pos.count != 2 { p.pos = [200, 200] }
            if p.size.count != 2 { p.size = [460, 210] }
            p.size = [max(p.size[0], 300), max(p.size[1], 110)]
            self[keyPath: path] = p
        }
        if mainPlace?.count != 2 { mainPlace = nil }
        settings.repair()
        calm.repair()
    }
}

func clock(_ seconds: Double) -> String {
    let s = seconds.isFinite ? Int(min(max(seconds, 0), 1e8)) : 0
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// «1 трек», «3 трека», «5 треков».
func tracks(_ n: Int) -> String {
    if Words.language != "ru" { return L("Треков: \(n)") }
    let word = switch (n % 10, n % 100) {
    case (_, 11...14): "треков"
    case (1, _): "трек"
    case (2...4, _): "трека"
    default: "треков"
    }
    return "\(n) \(word)"
}
