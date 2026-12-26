import AVFoundation
import AppKit

/// Заставки Apple, которые уже скачаны на этот Mac через Системные настройки.
/// Они принадлежат Apple: Sonora только показывает их с места и никуда не копирует.
enum Aerials {
    static let mark = "apple-"
    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials") }

    struct Film: Equatable {
        var id: String, title: String, file: String, picture: String?
    }

    static func films(in folder: URL = folder, language: String = Words.language) -> [Film] {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent("manifest/entries.json")),
              let list = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["assets"] as? [[String: Any]] else { return [] }
        let names = names(folder, language)
        return list.compactMap { a -> Film? in
            guard let id = a["id"] as? String, UUID(uuidString: id) != nil else { return nil }
            let film = folder.appendingPathComponent("videos/\(id).mov").path, picture = folder.appendingPathComponent("thumbnails/\(id).png").path
            // недокачанный ролик ещё пустой
            guard let size = (try? FileManager.default.attributesOfItem(atPath: film))?[.size] as? Int, size > 0 else { return nil }
            let title = (a["localizedNameKey"] as? String).flatMap { names[$0] } ?? a["accessibilityLabel"] as? String ?? "Apple"
            return Film(id: mark + id, title: title, file: film, picture: exists(picture) ? picture : nil)
        }.sorted { $0.title < $1.title }
    }
    /// Названия Apple на нужном языке.
    private static func names(_ folder: URL, _ language: String) -> [String: String] {
        let f = folder.appendingPathComponent("manifest/TVIdleScreenStrings.bundle/Contents/Resources/Localizable.nocache.loctable")
        guard let d = try? Data(contentsOf: f), let all = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return [:] }
        for code in [language, ["zh": "zh_CN", "pt": "pt_BR"][language] ?? "", "en"] { if let t = all[code] as? [String: String] { return t } }
        return [:]
    }
    /// Зовёт, когда macOS докачала или удалила заставку.
    static func watch(_ folder: URL = folder, _ changed: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let f = Darwin.open(folder.appendingPathComponent("videos").path, O_EVTONLY)
        if f < 0 { return nil }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: f, eventMask: [.write, .delete, .rename], queue: .main)
        // файл может ещё дописываться
        s.setEventHandler { for t in [1.0, 5, 30] { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: changed) } }
        s.setCancelHandler { close(f) }
        s.resume()
        return s
    }
    static func openSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") { NSWorkspace.shared.open(u) }
    }
}

/// Заставка Apple по кругу. 240 кадров в секунду плавнее всего играет сам macOS.
final class AerialView: NSView {
    private var player: AVQueuePlayer?, looper: AVPlayerLooper?
    private let film = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .black
        film.videoGravity = .resizeAspectFill
        layer?.addSublayer(film)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        film.frame = bounds
        CATransaction.commit()
    }
    func start(_ file: String) {
        stop()
        let p = AVQueuePlayer()
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: URL(fileURLWithPath: file)))
        film.player = p
        player = p
        p.play()
    }
    func stop() {
        player?.pause()
        looper?.disableLooping()
        (player, looper, film.player) = (nil, nil, nil)
    }
}
