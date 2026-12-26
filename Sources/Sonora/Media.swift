import AppKit
import CSonora

struct Trouble: Error { let text: String }
/// Ссылка рабочая, но это страница, а не сам файл.
let isPage = L("это страница сайта")

/// Настройки, которые нужны декодеру.
struct Prefs: Equatable {
    var hardware = true
    var deinterlace = false
    var agent = ""
    var proxy = ""
    var timeout = 15
    var soundLanguage = ""
    var encoding = ""

    private static let lock = NSLock()
    private static var value = Prefs()
    static var now: Prefs {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Номер дорожки на выбранном языке. Названия выглядят как «1. Дубляж, rus».
func trackIn(_ names: [String], _ language: String) -> Int? {
    guard let codes = languages.first(where: { $0.name == language })?.codes else { return nil }
    return names.firstIndex { name in
        let code = name.split(whereSeparator: { ",.".contains($0) }).last?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return codes.contains(code)
    }
}

struct Shape: Equatable {
    /// Размер на экране без поворота.
    var size: CGSize
    var turn: Double
    var fps: Double
    /// Уже повёрнутый размер.
    var shown: CGSize { turn.truncatingRemainder(dividingBy: 180) == 90 ? CGSize(width: size.height, height: size.width) : size }
}

/// Открытый файл или ссылка.
final class Media: @unchecked Sendable {
    let raw: OpaquePointer
    let path: String
    private(set) var duration = 0.0
    private(set) var sounds: [String] = []
    private(set) var subtitles: [String] = []
    private(set) var shape: Shape?
    private(set) var videoTrack = -1
    private(set) var opened = false

    /// Создаёт пустой файл: так его открытие можно прервать.
    init(_ path: String) {
        self.path = path
        raw = sn_new()
    }
    deinit { sn_free(raw) }

    func cancel() { sn_cancel(raw) }

    func open(hardware: Bool = false, deinterlace: Bool = false) throws {
        let p = Prefs.now
        var error = [CChar](repeating: 0, count: 256)
        // имя файла, похожее на протокол, FFmpeg понял бы неверно
        let url = isLink(path) ? bestStream(path) : "file:" + path
        let code = p.agent.withCString { agent in
            p.proxy.withCString { proxy in
                sn_open(raw, url, SNOptions(hardware: hardware, deinterlace: deinterlace, timeout: Int32(p.timeout), agent: agent, proxy: proxy), &error, 256)
            }
        }
        if code < 0 { throw Trouble(text: isLink(path) ? linkProblem(String(cString: error)) : fileProblem) }
        opened = true
        duration = sn_duration(raw)
        // у сырого AAC FFmpeg угадывает длину по битрейту и ошибается
        if !isLink(path), ending(path) == "aac" { duration = sn_measure(raw) }
        sounds = names(SN_AUDIO)
        subtitles = names(SN_SUBTITLE)
        let playlist = sn_is_playlist(raw)
        var best = -1
        for i in 0..<Int(sn_count(raw, SN_VIDEO)) {
            guard let s = stream(SN_VIDEO, i), !s.cover, s.width > 0, s.height > 0 else { continue }
            // в потоке одно и то же лежит в разном качестве: берём лучшее до 1080p
            let rank = playlist && s.height <= 1080 ? Int(s.height) : 0
            if rank > best {
                best = rank
                videoTrack = i
                shape = Shape(size: CGSize(width: Double(s.width), height: Double(s.height)), turn: s.rotation, fps: s.fps)
            }
        }
        if sounds.isEmpty && shape == nil { throw Trouble(text: isLink(path) ? isPage : L("в файле нет звука и видео")) }
    }

    private var fileProblem: String {
        if !exists(path) { return L("файла больше нет на месте") }
        if !FileManager.default.isReadableFile(atPath: path) { return L("нет прав прочитать этот файл") }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
        return size == 0 ? L("файл пустой") : L("файл повреждён или это не музыка и не видео")
    }

    private func linkProblem(_ log: String) -> String {
        let has = { (words: [String]) in words.contains { log.localizedCaseInsensitiveContains($0) } }
        if has(["404", "not found"]) { return L("по этой ссылке ничего нет") }
        if has(["resolve", "nodename", "Network is", "No route", "Input/output"]) { return L("сайт не отвечает, проверьте ссылку и интернет") }
        if has(["timed out", "refused", "reset"]) { return L("сайт не отвечает") }
        if has(["Immediate exit"]) { return L("отменено") }
        return isPage
    }

    private func stream(_ kind: SNKind, _ i: Int) -> SNStream? {
        var s = SNStream()
        return sn_stream(raw, kind, Int32(i), &s) ? s : nil
    }

    private func names(_ kind: SNKind) -> [String] {
        (0..<Int(sn_count(raw, kind))).map { i in
            guard let s = stream(kind, i) else { return L("Дорожка \(i + 1)") }
            let parts = [text(s.title), text(s.language)].filter { !$0.isEmpty && $0 != "und" }
            return parts.isEmpty ? L("Дорожка \(i + 1)") : "\(i + 1). \(parts.joined(separator: ", "))"
        }
    }

    private func text<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func tag(_ names: String...) -> String {
        for n in names {
            if let t = sn_tag(raw, n) {
                // старые подписи MP3 часто в кириллице Windows
                let text = String(cString: t).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return repaired(text) }
            }
        }
        return ""
    }

    var cover: NSImage? {
        var size: Int32 = 0
        guard let data = sn_cover(raw, &size) else { return nil }
        return NSImage(data: Data(bytes: data, count: Int(size)))
    }

    static func meta(_ path: String) -> Meta {
        let m = Media(path)
        guard (try? m.open()) != nil else { return Meta() }
        return Meta(duration: m.duration, title: m.tag("title"), artist: m.tag("artist", "album_artist"), album: m.tag("album"))
    }

    /// Обложка из самого файла или картинка из его папки.
    static func cover(_ path: String) -> NSImage? {
        let m = Media(path)
        if (try? m.open()) != nil, let c = m.cover { return c }
        let folder = (path as NSString).deletingLastPathComponent as NSString
        for name in ["cover.jpg", "folder.jpg", "cover.png", "front.jpg"] {
            if let i = NSImage(contentsOfFile: folder.appendingPathComponent(name)) { return i }
        }
        return nil
    }

    /// Громкость по времени для волны и средняя громкость.
    static func levels(_ path: String, _ cancel: Cancel) -> (levels: [Float], loudness: Double)? {
        let m = Media(path)
        guard (try? m.open()) != nil, sn_select(m.raw, SN_AUDIO, 0) >= 0 else { return nil }
        cancel.media = m
        var out: [Float] = [], sum: Float = 0, count = 0
        var buffer = [Float](repeating: 0, count: 2 * 8192)
        var ended = false
        while !cancel.on {
            var time = 0.0
            let n = Int(sn_audio(m.raw, &buffer, 8192, &time))
            if n > 0 {
                for i in 0..<n {
                    let x = (buffer[2 * i] + buffer[2 * i + 1]) / 2
                    sum += x * x
                    count += 1
                    if count == 4096 {
                        out.append((sum / 4096).squareRoot())
                        (sum, count) = (0, 0)
                    }
                }
            } else if n == SN_MORE && !ended {
                var p: OpaquePointer?
                let kind = sn_read(m.raw, &p)
                ended = kind < 0
                _ = sn_send(m.raw, SN_AUDIO, p)
                sn_packet_free(p)
            } else if n != 0 && (n != SN_FAIL || ended) {
                break
            }
        }
        if cancel.on || out.isEmpty { return nil }
        let loud = loudness(out)
        let small = resample(out, min(1200, out.count)), top = small.max()!
        return (top > 0 ? small.map { $0 / top } : small, loud)
    }
}

/// Кириллица Windows, прочитанная как латиница: «Ïåñíÿ» это «Песня».
func repaired(_ text: String) -> String {
    let odd = text.unicodeScalars.filter { $0.value >= 0xc0 && $0.value <= 0xff }.count
    let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }.count
    guard odd >= 3, odd * 10 >= letters * 7, let data = text.data(using: .isoLatin1) ?? text.data(using: .windowsCP1252) else { return text }
    return String(data: data, encoding: .windowsCP1251) ?? text
}

/// Просьба остановиться, понятная из любого потока.
final class Cancel: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private weak var file: Media?
    var on: Bool { lock.withLock { stopped } }
    var media: Media? {
        get { lock.withLock { file } }
        set { lock.withLock { file = newValue; if stopped { newValue?.cancel() } } }
    }
    func stop() { lock.withLock { stopped = true; file?.cancel() } }
}

struct Subtitle: Equatable {
    var from: Double
    var to: Double
    var text: String
}

/// Откуда брать субтитры.
enum SubtitleSource: Equatable {
    /// Файл рядом с фильмом, а если его нет, первая дорожка фильма.
    case auto
    case track(Int)
    case file(String)
}

func besideSubtitles(_ path: String) -> String? {
    let base = (path as NSString).deletingPathExtension
    return subtitleTypes.map { base + "." + $0 }.first(where: exists)
}

func readSubtitles(_ path: String, _ source: SubtitleSource, _ cancel: Cancel) -> [Subtitle] {
    var file = path, track = 0
    switch source {
    case .auto:
        if isLink(path) { return [] } // пришлось бы скачать весь фильм
        file = besideSubtitles(path) ?? path
    case .track(let i): track = i
    case .file(let f): file = f
    }
    var encoding = "", temporary: URL?
    defer { temporary.map { try? FileManager.default.removeItem(at: $0) } }
    if file != path {
        encoding = Prefs.now.encoding
        let bytes = FileManager.default.contents(atPath: file) ?? Data()
        let marked = bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff])
        // старые субтитры часто не в UTF-8
        if encoding.isEmpty && !marked && String(data: bytes, encoding: .utf8) == nil { encoding = "CP1251" }
        // UTF-16 сам FFmpeg режет на байт короче, и русские строки пропадают: переводим раньше него
        if marked, let text = String(data: bytes, encoding: .utf16) {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("sonora-\(UUID().uuidString)." + ending(file))
            if (try? Data(text.utf8).write(to: copy)) != nil { (file, temporary, encoding) = (copy.path, copy, "") }
        }
    }
    let m = Media(file)
    cancel.media = m
    // у файла субтитров нет ни звука, ни видео, это не ошибка
    try? m.open()
    guard m.opened else { return [] }
    final class Box { var list: [Subtitle] = [] }
    let box = Box()
    sn_subtitles(m.raw, Int32(track), encoding, { context, from, to, text in
        let line = plainSubtitle(String(cString: text))
        if !line.isEmpty { Unmanaged<Box>.fromOpaque(context!).takeUnretainedValue().list.append(Subtitle(from: from, to: to, text: line)) }
    }, Unmanaged.passUnretained(box).toOpaque())
    return cancel.on ? [] : box.list.sorted { $0.from < $1.from }
}

/// Строка ASS вида «0,0,Default,,0,0,0,,текст» без служебных знаков.
func plainSubtitle(_ ass: String) -> String {
    var text = Substring(ass)
    let parts = ass.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
    if parts.count == 9, Int(parts[0]) != nil { text = parts[8] }
    var out = "", depth = 0
    for c in text {
        if c == "{" || c == "<" { depth += 1 } else if (c == "}" || c == ">") && depth > 0 { depth -= 1 } else if depth == 0 { out.append(c) }
    }
    for mark in ["\\N", "\\n"] { out = out.replacingOccurrences(of: mark, with: "\n") }
    return out.replacingOccurrences(of: "\\h", with: " ").replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// В списке потоков одно видео лежит в разном качестве. Сразу берём лучшее до 1080p:
/// иначе FFmpeg по очереди открывает каждое.
private func bestStream(_ link: String) -> String {
    let p = Prefs.now
    guard Url(link)?.path.last?.lowercased().hasSuffix(".m3u8") == true, p.proxy.isEmpty, let url = URL(string: link) else { return link }
    var ask = URLRequest(url: url, timeoutInterval: Double(p.timeout))
    if !p.agent.isEmpty { ask.setValue(p.agent, forHTTPHeaderField: "User-Agent") }
    var answer: (Data, URL)?
    let done = DispatchSemaphore(value: 0)
    let task = URLSession.shared.dataTask(with: ask) { data, r, _ in
        if let data, let u = r?.url, (r as? HTTPURLResponse)?.statusCode == 200, data.count < 1 << 20 { answer = (data, u) }
        done.signal()
    }
    task.resume()
    if done.wait(timeout: .now() + 5) != .success { task.cancel(); return link }
    guard let (data, base) = answer else { return link }
    return pickStream(String(decoding: data, as: UTF8.self), base) ?? link
}

/// Лучший поток из главного списка HLS. `nil`, если выбирать не из чего или звук лежит отдельно.
func pickStream(_ text: String, _ base: URL) -> String? {
    if text.contains("#EXT-X-MEDIA:") { return nil }
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
    func number(_ line: String, _ pattern: String) -> Int {
        guard let r = line.range(of: pattern, options: .regularExpression) else { return 0 }
        return Int(line[r].split(whereSeparator: { !$0.isNumber }).last ?? "") ?? 0
    }
    var best: (rank: (Int, Int), link: String)?
    for (i, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF:") {
        guard let link = lines[(i + 1)...].first(where: { !$0.hasPrefix("#") }) else { continue }
        let height = number(line, "RESOLUTION=[0-9]+x[0-9]+")
        let rank = (height > 1080 ? 0 : height, number(line, "[:,]BANDWIDTH=[0-9]+"))
        if best == nil || rank > best!.rank { best = (rank, link) }
    }
    return best.flatMap { URL(string: $0.link, relativeTo: base)?.absoluteString }
}
