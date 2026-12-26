import AppKit

/// Новые версии: лежат в разделе Releases на GitHub.
final class Updater {
    static let home = "https://github.com/shukuroffalisher-star/sonora-media-player"
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    private static let bundle = "Sonora Media Player.app"

    struct Release: Equatable { var version, notes: String; var url: URL; var size: Int; var sha256: String }
    enum Status: Equatable {
        case unknown, checking, latest, available(Release), loading(Double), installing, ready, failed(String)
    }
    private(set) var status = Status.unknown { didSet { changed?() } }
    var changed: (() -> Void)?

    var fresh: Bool {
        switch status {
        case .available, .ready: true
        default: false
        }
    }
    var busy: Bool {
        switch status {
        case .checking, .loading, .installing: true
        default: false
        }
    }

    func check() {
        // уже поставленную версию проверкой не теряем
        if busy || status == .ready { return }
        status = .checking
        let own = ProcessInfo.processInfo.environment["SONORA_RELEASES"]?.split(separator: " ").map(String.init)
        ask(own ?? Self.sources)
    }

    /// Файл рядом с установщиком отдаётся без ограничений. У API лимит 60 запросов
    /// в час на адрес, поэтому он запасной.
    private static let sources = [
        home + "/releases/latest/download/latest.json",
        home.replacingOccurrences(of: "https://github.com/", with: "https://api.github.com/repos/") + "/releases/latest",
    ]

    private func ask(_ sources: [String]) {
        guard let first = sources.first, let url = URL(string: first) else { return status = .failed(L("нет связи с GitHub, попробуйте позже")) }
        var ask = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        ask.setValue("Sonora", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: ask) { data, answer, _ in
            let result = Self.verdict(data, (answer as? HTTPURLResponse)?.statusCode ?? 200)
            DispatchQueue.main.async { [self] in
                if case .failed = result, sources.count > 1 { return self.ask(Array(sources.dropFirst())) }
                status = result
            }
        }.resume()
    }

    /// Что значит ответ сервера.
    static func verdict(_ data: Data?, _ code: Int, now version: String = version) -> Status {
        guard let data else { return .failed(L("нет связи с GitHub, попробуйте позже")) }
        if code == 403 || code == 429 { return .failed(L("GitHub просит подождать, попробуйте через час")) }
        if code != 200 { return .failed(L("GitHub ответил ошибкой \(code), попробуйте позже")) }
        guard let r = parse(data) else { return .failed(L("ответ GitHub не похож на выпуск, попробуйте позже")) }
        return newer(r.version, version) ? .available(r) : .latest
    }

    func install() {
        guard case .available(let r) = status else { return }
        let app: URL, folder: URL
        do {
            app = try Self.application()
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("sonora-update-\(getpid())")
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch { return status = .failed((error as? Trouble)?.text ?? L("не удалось подготовить папку")) }
        status = .loading(0)
        let dmg = folder.appendingPathComponent("Sonora.dmg")
        Fetch.start(r.url, to: dmg, size: r.size, sha256: r.sha256, progress: { [weak self] part in
            if case .loading = self?.status { self?.status = .loading(part) }
        }) { [weak self] trouble in
            if let trouble {
                try? FileManager.default.removeItem(at: folder)
                self?.status = .failed(trouble)
                return
            }
            self?.status = .installing
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try Self.replace(dmg, folder, app) }
                try? FileManager.default.removeItem(at: folder)
                DispatchQueue.main.async {
                    switch result {
                    case .success: self?.status = .ready
                    case .failure(let e): self?.status = .failed((e as? Trouble)?.text ?? L("не удалось установить"))
                    }
                }
            }
        }
    }

    /// Запускает новую версию, как только закроется эта.
    static func relaunch() {
        guard let app = try? application() else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sonora", "\(getpid())", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    static func parse(_ data: Data) -> Release? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let tag = json["tag_name"] as? String,
              let dmg = (json["assets"] as? [[String: Any]])?.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
              let url = (dmg["browser_download_url"] as? String).flatMap(URL.init), let size = dmg["size"] as? Int,
              let digest = dmg["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
        let notes = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, notes: notes, url: url, size: size, sha256: String(digest.dropFirst(7)))
    }

    static func newer(_ version: String, _ than: String) -> Bool {
        let numbers = { (v: String) in (v.split(whereSeparator: { "-+".contains($0) }).first ?? "").split(separator: ".").map { Int($0) ?? 0 } }
        let (a, b) = (numbers(version), numbers(than))
        for i in 0..<max(a.count, b.count) {
            let (x, y) = (i < a.count ? a[i] : 0, i < b.count ? b[i] : 0)
            if x != y { return x > y }
        }
        return false
    }

    /// Приложение, из которого мы запущены.
    private static func application() throws -> URL {
        let app = Bundle.main.bundleURL
        if app.pathExtension != "app" { throw Trouble(text: L("обновлять можно только собранное приложение")) }
        if app.path.contains("/AppTranslocation/") || app.path.hasPrefix("/Volumes/") { throw Trouble(text: L("сначала перетащите Sonora в папку «Программы»")) }
        return app
    }

    @discardableResult
    private static func run(_ program: String, _ args: [String]) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// Достаёт приложение из образа и ставит на место старого. Старое уходит
    /// только после того, как новое проверено и лежит рядом.
    static func replace(_ dmg: URL, _ folder: URL, _ app: URL) throws {
        let files = FileManager.default
        let mount = folder.appendingPathComponent("disk")
        try? files.createDirectory(at: mount, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", mount.path, dmg.path]) != nil else { throw Trouble(text: L("образ обновления не открылся")) }
        defer { run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }
        let source = mount.appendingPathComponent(bundle)
        guard check(source) else { throw Trouble(text: L("в обновлении нет целого приложения Sonora")) }
        let least = NSDictionary(contentsOf: source.appendingPathComponent("Contents/Info.plist"))?["LSMinimumSystemVersion"] as? String ?? "0"
        let system = ProcessInfo.processInfo.operatingSystemVersion
        if newer(least, "\(system.majorVersion).\(system.minorVersion)") { throw Trouble(text: L("новой версии нужна macOS \(least) или новее")) }
        let denied = Trouble(text: L("нет прав заменить приложение в этой папке"))
        let fresh = app.appendingPathExtension("new"), old = app.appendingPathExtension("old")
        try? files.removeItem(at: fresh)
        try? files.removeItem(at: old)
        defer { try? files.removeItem(at: fresh) }
        guard run("/usr/bin/ditto", [source.path, fresh.path]) != nil else { throw denied }
        do { try files.moveItem(at: app, to: old) } catch { throw denied }
        do { try files.moveItem(at: fresh, to: app) } catch {
            try? files.moveItem(at: old, to: app) // вернуть как было
            throw denied
        }
        try? files.removeItem(at: old)
    }

    /// Это действительно целая Sonora?
    static func check(_ app: URL) -> Bool {
        let id = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String
        return id == "local.sonora.player" && run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) != nil
    }
}
