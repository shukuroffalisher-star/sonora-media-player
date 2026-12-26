import AppKit
import CryptoKit

/// Полки с видео: порядок и названия.
let shelves: [(id: String, name: String)] = [("art", L("Уютные вечера")), ("space", L("Космос")), ("earth", L("Земля с орбиты")), ("sky", L("Ночное небо")), ("nature", L("Природа"))]

/// Сцены Ambient mode: видео по кругу и фотоальбомы. Они не лежат в приложении: человек выбирает сцену,
/// и она скачивается со страницы проекта на GitHub.
struct Scene: Codable, Equatable {
    struct File: Codable, Equatable {
        var name: String
        /// Высота кадра; у звука ноль.
        var height: Int?
        var size: Int
        var sha256: String
        /// Название снимка, автор и лицензия.
        var by: String?
    }
    var id: String
    var title: String
    /// Автор и лицензия.
    var credit: String?
    var videos: [File]
    var sound: File?
    var preview: File?
    /// Полка в списке видео.
    var group: String?
    /// Снимки фотоальбома; видео у него нет.
    var photos: [File]?
    /// Названия на других языках.
    var names: [String: String]?

    var album: Bool { photos?.isEmpty == false }
    func name(_ language: String = Words.language) -> String { language == "ru" ? title : names?[language] ?? Words.table[title] ?? names?["en"] ?? title }

    static var folder: URL { State.folder.appendingPathComponent("Ambient") }
    private static func here(_ f: File) -> String? {
        // другой размер значит, что сцену с тех пор переделали
        let p = folder.appendingPathComponent(f.name).path
        return (try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? Int == f.size ? p : nil
    }

    /// Самое маленькое видео, которого хватает, иначе самое большое.
    static func choose(_ videos: [File], _ height: Int) -> File? {
        videos.filter { ($0.height ?? 0) >= height }.min { $0.height ?? 0 < $1.height ?? 0 } ?? videos.max { $0.height ?? 0 < $1.height ?? 0 }
    }
    /// Скачанное видео, лучшее из тех, что есть на диске.
    var file: String? { album ? photoFiles.first : videos.sorted { $0.height ?? 0 > $1.height ?? 0 }.lazy.compactMap(Self.here).first }
    /// Все снимки альбома или ничего, если скачались не все.
    var photoFiles: [String] {
        let all = (photos ?? []).map(Self.here)
        return all.contains(nil) ? [] : all.compactMap { $0 }
    }
    var soundFile: String? { sound.flatMap(Self.here) }
    var previewFile: String? { preview.flatMap(Self.here) }
    /// Что скачать для этого качества; `nil`, когда всё уже есть.
    func wanted(_ quality: Int) -> File? {
        let f = Self.choose(videos, quality == 0 ? bestHeight : quality)
        return f.flatMap { Self.here($0) == nil ? $0 : nil }
    }

    /// Всё, что ещё надо скачать, и сколько это байт.
    func missing(_ quality: Int) -> [File] {
        let main = album ? (photos ?? []).filter { Self.here($0) == nil } : wanted(quality).map { [$0] } ?? []
        return main.isEmpty ? [] : (sound.map { Self.here($0) == nil ? [$0] : [] } ?? []) + main
    }

    /// Имя пришло из интернета, поэтому только простые буквы: никаких путей.
    static func safe(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "-_.".unicodeScalars.contains($0)) }
    }
    /// Убранные сцены: в списке из интернета они могут ещё быть.
    static let retired = ["river", "fireplace", "blackhole", "aurora", "snow", "fireflies", "candle", "campfire", "milkyway", "moon", "rain", "sea", "stars"]
    static func parse(_ data: Data) -> [Scene]? {
        guard let list = try? JSONDecoder().decode([Scene].self, from: data) else { return nil }
        return list.filter { s in !retired.contains(s.id) && (!s.videos.isEmpty || s.album) && (s.videos + (s.photos ?? []) + [s.sound, s.preview].compactMap { $0 }).allSatisfy { safe($0.name) } }
    }
}

final class Scenes {
    private(set) var list: [Scene] = []
    private(set) var previews: [String: CGImage] = [:]
    /// Что скачивается и какая часть готова.
    private(set) var loading: (id: String, part: Double)?
    private(set) var error: String?
    private(set) var asking = false
    private var asked = false
    private var fetch: Fetch?
    var changed: (() -> Void)?
    /// Сцена только что скачалась.
    var ready: ((String) -> Void)?

    init() {
        // скачанное раньше места на диске не занимает
        for id in Scene.retired { for end in ["-1080.mp4", "-2160.mp4", ".flac", ".jpg"] { try? FileManager.default.removeItem(at: Scene.folder.appendingPathComponent(id + end)) } }
        if let d = try? Data(contentsOf: Scene.folder.appendingPathComponent("scenes.json")) { list = Scene.parse(d) ?? [] }
    }

    // для проверки сцен до публикации
    private lazy var base: String = {
        if let own = ProcessInfo.processInfo.environment["SONORA_SCENES"] { return own }
        let near = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Ambient Scenes")
        if exists(near.appendingPathComponent("scenes.json").path) { return near.absoluteString.trimmingCharacters(in: ["/"]) }
        return Updater.home + "/releases/download/ambient"
    }()

    func get(_ id: String) -> Scene? { list.first { $0.id == id } }

    /// Спрашивает свежий список, один раз за запуск или по просьбе.
    func refresh(again: Bool = false) {
        if asking || (asked && !again) { return }
        (asked, asking, error) = (true, true, nil)
        showPreviews()
        guard let url = URL(string: base + "/scenes.json") else { return }
        URLSession.shared.dataTask(with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)) { data, answer, _ in
            let good = (answer as? HTTPURLResponse).map { $0.statusCode == 200 } ?? (data != nil)
            let fresh = good ? data.flatMap(Scene.parse) : nil
            DispatchQueue.main.async { [self] in
                asking = false
                if let fresh, let data {
                    list = fresh
                    try? FileManager.default.createDirectory(at: Scene.folder, withIntermediateDirectories: true)
                    try? data.write(to: Scene.folder.appendingPathComponent("scenes.json"), options: .atomic)
                    showPreviews()
                    loadPreviews(fresh)
                } else {
                    // без интернета скачанные сцены всё равно работают
                    error = list.isEmpty ? L("список сцен не загрузился, проверьте интернет") : nil
                }
                changed?()
            }
        }.resume()
    }

    private func showPreviews() {
        for s in list where previews[s.id] == nil {
            guard let f = s.previewFile, let i = NSImage(contentsOfFile: f)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            previews[s.id] = i
        }
    }
    private func loadPreviews(_ scenes: [Scene]) {
        guard let s = scenes.first else { return }
        let rest = Array(scenes.dropFirst())
        guard let f = s.preview, s.previewFile == nil, let url = URL(string: base + "/" + f.name) else { return loadPreviews(rest) }
        Fetch.start(url, to: Scene.folder.appendingPathComponent(f.name), size: f.size, sha256: f.sha256, progress: { _ in }) { [self] _ in
            showPreviews()
            changed?()
            loadPreviews(rest)
        }
    }

    /// Скачивает сцену или альбом вместе со звуком, файл за файлом.
    func download(_ id: String, _ quality: Int) {
        guard loading == nil, let s = get(id) else { return }
        let files = s.missing(quality)
        if files.isEmpty { return }
        error = nil
        loading = (id, 0)
        changed?()
        next(s, files, 0, Double(max(files.reduce(0) { $0 + $1.size }, 1)))
    }
    private func next(_ s: Scene, _ files: [Scene.File], _ got: Double, _ all: Double) {
        guard let f = files.first else {
            (loading, fetch) = (nil, nil)
            ready?(s.id)
            changed?()
            return
        }
        guard let url = URL(string: base + "/" + f.name) else { return loading = nil }
        fetch = Fetch.start(url, to: Scene.folder.appendingPathComponent(f.name), size: f.size, sha256: f.sha256, progress: { [weak self] part in
            guard let self, self.loading?.id == s.id else { return }
            self.loading?.part = (got + part * Double(f.size)) / all
            self.changed?()
        }) { [weak self] trouble in
            guard let self else { return }
            // звук необязательный, без него сцена тоже хороша
            if let trouble, trouble.isEmpty || f.name != s.sound?.name {
                (self.loading, self.fetch) = (nil, nil)
                self.error = trouble.isEmpty ? nil : trouble
                self.changed?()
                return
            }
            // то же видео в другом качестве больше не нужно
            if s.videos.contains(f) { for other in s.videos where other.name != f.name { try? FileManager.default.removeItem(at: Scene.folder.appendingPathComponent(other.name)) } }
            self.next(s, Array(files.dropFirst()), got + Double(f.size), all)
        }
    }

    func cancel() { fetch?.cancel() }

    /// Удаляет скачанные файлы сцены. Её можно скачать снова.
    func remove(_ id: String) {
        guard let s = get(id) else { return }
        for f in s.videos + (s.photos ?? []) + [s.sound].compactMap({ $0 }) { try? FileManager.default.removeItem(at: Scene.folder.appendingPathComponent(f.name)) }
        changed?()
    }
}

/// Скачивает файл, сверяет контрольную сумму и ставит на место только целый.
final class Fetch: NSObject, URLSessionDownloadDelegate {
    private let file: URL, size: Int, sha256: String
    private let progress: (Double) -> Void
    private var done: ((String?) -> Void)?
    private var task: URLSessionDownloadTask?
    private var session: URLSession?
    private var told = 0.0

    /// Ответ: `nil`, если всё хорошо, пустая строка, если отменили, иначе ошибка.
    @discardableResult
    static func start(_ url: URL, to file: URL, size: Int, sha256: String, progress: @escaping (Double) -> Void, _ done: @escaping (String?) -> Void) -> Fetch {
        let f = Fetch(file, size, sha256, progress, done)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        f.session = URLSession(configuration: config, delegate: f, delegateQueue: nil)
        f.task = f.session?.downloadTask(with: url)
        f.task?.resume()
        return f
    }
    private init(_ file: URL, _ size: Int, _ sha: String, _ p: @escaping (Double) -> Void, _ d: @escaping (String?) -> Void) {
        (self.file, self.size, sha256, progress, done) = (file, size, sha, p, d)
    }
    func cancel() { task?.cancel() }

    private func finish(_ answer: String?) {
        session?.finishTasksAndInvalidate()
        DispatchQueue.main.async {
            self.done?(answer)
            self.done = nil
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite: Int64) {
        if now() - told < 0.1 { return }
        told = now()
        let part = min(Double(n) / Double(max(size, 1)), 1)
        DispatchQueue.main.async { self.progress(part) }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo temp: URL) {
        if let code = (t.response as? HTTPURLResponse)?.statusCode, code != 200 { return finish(L("файл не скачался, сервер ответил \(code)")) }
        guard Self.sum(temp) == sha256 else { return finish(L("файл повреждён, контрольная сумма не совпала")) }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: temp, to: file)
            finish(nil)
        } catch { finish(L("не удалось сохранить файл, проверьте место на диске")) }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let e else { return }
        finish((e as NSError).code == NSURLErrorCancelled ? "" : L("файл не скачался, проверьте интернет"))
    }

    static func sum(_ file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        while let d = try? h.read(upToCount: 1 << 20), !d.isEmpty { sha.update(data: d) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
