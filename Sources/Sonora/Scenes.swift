import AppKit
import CryptoKit

/// Сцены Ambient mode. Видео не лежат в приложении: человек выбирает сцену,
/// и она скачивается со страницы проекта на GitHub.
struct Scene: Codable, Equatable {
    struct File: Codable, Equatable {
        var name: String
        /// Высота кадра; у звука ноль.
        var height: Int?
        var size: Int
        var sha256: String
    }
    var id: String
    var title: String
    /// Автор и лицензия.
    var credit: String?
    var videos: [File]
    var sound: File?
    var preview: File?

    static var folder: URL { State.folder.appendingPathComponent("Ambient") }
    private static func here(_ f: File) -> String? {
        let p = folder.appendingPathComponent(f.name).path
        return exists(p) ? p : nil
    }

    /// Самое маленькое видео, которого хватает, иначе самое большое.
    static func choose(_ videos: [File], _ height: Int) -> File? {
        videos.filter { ($0.height ?? 0) >= height }.min { $0.height ?? 0 < $1.height ?? 0 } ?? videos.max { $0.height ?? 0 < $1.height ?? 0 }
    }
    /// Скачанное видео, лучшее из тех, что есть на диске.
    var file: String? { videos.sorted { $0.height ?? 0 > $1.height ?? 0 }.lazy.compactMap(Self.here).first }
    var soundFile: String? { sound.flatMap(Self.here) }
    var previewFile: String? { preview.flatMap(Self.here) }
    /// Что скачать для этого качества; `nil`, когда всё уже есть.
    func wanted(_ quality: Int) -> File? {
        let f = Self.choose(videos, quality == 0 ? bestHeight : quality)
        return f.flatMap { Self.here($0) == nil ? $0 : nil }
    }

    /// Имя пришло из интернета, поэтому только простые буквы: никаких путей.
    static func safe(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "-_.".unicodeScalars.contains($0)) }
    }
    /// Убранные сцены: в списке из интернета они могут ещё быть.
    static let retired = ["river"]
    static func parse(_ data: Data) -> [Scene]? {
        guard let list = try? JSONDecoder().decode([Scene].self, from: data) else { return nil }
        return list.filter { s in !retired.contains(s.id) && !s.videos.isEmpty && (s.videos + [s.sound, s.preview].compactMap { $0 }).allSatisfy { safe($0.name) } }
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
    private var base: String { ProcessInfo.processInfo.environment["SONORA_SCENES"] ?? Updater.home + "/releases/download/ambient" }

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
                    error = list.isEmpty ? "список сцен не загрузился, проверьте интернет" : nil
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

    /// Скачивает сцену вместе с её звуком.
    func download(_ id: String, _ quality: Int) {
        guard loading == nil, let s = get(id), let video = s.wanted(quality) else { return }
        error = nil
        loading = (id, 0)
        changed?()
        let get = { [self] in
            guard let url = URL(string: base + "/" + video.name) else { return }
            fetch = Fetch.start(url, to: Scene.folder.appendingPathComponent(video.name), size: video.size, sha256: video.sha256, progress: { [weak self] part in
                guard let self, self.loading?.id == id else { return }
                self.loading?.part = part
                self.changed?()
            }) { [weak self] trouble in
                guard let self else { return }
                (self.loading, self.fetch) = (nil, nil)
                if let trouble { self.error = trouble.isEmpty ? nil : trouble } else {
                    // то же видео в другом качестве больше не нужно
                    for other in s.videos where other.name != video.name { try? FileManager.default.removeItem(at: Scene.folder.appendingPathComponent(other.name)) }
                    self.ready?(id)
                }
                self.changed?()
            }
        }
        // звук маленький и необязательный, поэтому он первым и без ошибок
        if let f = s.sound, s.soundFile == nil, let url = URL(string: base + "/" + f.name) {
            fetch = Fetch.start(url, to: Scene.folder.appendingPathComponent(f.name), size: f.size, sha256: f.sha256, progress: { _ in }) { [weak self] trouble in
                if trouble == "" { self?.loading = nil; self?.changed?() } else { get() }
            }
        } else { get() }
    }

    func cancel() { fetch?.cancel() }

    /// Удаляет скачанные файлы сцены. Её можно скачать снова.
    func remove(_ id: String) {
        guard let s = get(id) else { return }
        for f in s.videos + [s.sound].compactMap({ $0 }) { try? FileManager.default.removeItem(at: Scene.folder.appendingPathComponent(f.name)) }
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
        if let code = (t.response as? HTTPURLResponse)?.statusCode, code != 200 { return finish("файл не скачался, сервер ответил \(code)") }
        guard Self.sum(temp) == sha256 else { return finish("файл повреждён, контрольная сумма не совпала") }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: temp, to: file)
            finish(nil)
        } catch { finish("не удалось сохранить файл, проверьте место на диске") }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let e else { return }
        finish((e as NSError).code == NSURLErrorCancelled ? "" : "файл не скачался, проверьте интернет")
    }

    static func sum(_ file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        while let d = try? h.read(upToCount: 1 << 20), !d.isEmpty { sha.update(data: d) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
