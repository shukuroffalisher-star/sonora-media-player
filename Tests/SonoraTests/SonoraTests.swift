import AVFoundation
import AppKit
import CSonora
import Testing
@testable import Sonora

/// Тесты не трогают настоящий профиль: у них своя домашняя папка.
/// Удаляется системой вместе с временными файлами.
private let home: URL = {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("sonora-tests-\(getpid())")
    try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
    setenv("HOME", f.path, 1)
    return f
}()

@Suite struct Sound {
    /// Во сколько раз, в дБ, меняется синус заданной частоты.
    private func gain(_ tone: Tone, _ frequency: Float) -> Float {
        var x = (0..<48000).flatMap { i -> [Float] in let v = sin(2 * .pi * frequency * Float(i) / 48000) * 0.1; return [v, v] }
        let before = x[48000...].reduce(0) { $0 + $1 * $1 }
        Filter().run(&x, frames: 48000, tone: tone)
        return 10 * log10(x[48000...].reduce(0) { $0 + $1 * $1 } / before)
    }

    @Test func bandsChangeOnlyTheirSound() {
        var t = Tone()
        t.equalizer.on = true
        t.equalizer.bands[5] = 6
        #expect(abs(gain(t, 1000) - 6) < 0.2)
        #expect(abs(gain(t, 62)) < 0.3)
        t.equalizer.pre = -6
        #expect(abs(gain(t, 1000)) < 0.2)
        t.equalizer.on = false
        #expect(gain(t, 1000) == 0)
    }

    @Test func neverClips() {
        var t = Tone()
        t.equalizer = Equalizer(on: true, pre: 12, bands: [Double](repeating: 12, count: 10))
        var x = (0..<20000).flatMap { i -> [Float] in i / 50 % 2 == 0 ? [1, -1] : [-1, 1] }
        Filter().run(&x, frames: 20000, tone: t)
        #expect(x.allSatisfy { abs($0) <= 1 })
    }

    @Test func balanceQuietsTheOtherSide() {
        var x = [Float](repeating: 0.5, count: 256)
        Filter().run(&x, frames: 128, tone: Tone(balance: 0.25))
        #expect(abs(x[254] - 0.375) < 1e-5 && abs(x[255] - 0.5) < 1e-5)
        var y: [Float] = [1, 0, 0.4, 0.2]
        Filter().run(&y, frames: 2, tone: Tone(mono: true))
        #expect(y[0] == y[1] && abs(y[2] - 0.3) < 1e-5)
    }

    @Test func resampleKeepsPeaks() {
        #expect(resample([0.1, 0.9, 0.2, 0.3], 2) == [0.9, 0.3])
        #expect(resample([0.5, 1], 4) == [0.5, 0.5, 1, 1])
        #expect(resample([], 2) == [0, 0])
        #expect(resample([1], 0) == [])
    }

    @Test func toneLandsInItsBand() {
        let bars = { (f: Float) in analyze((0..<2048).map { sin(2 * .pi * f * Float($0) / 48000) * 0.5 }) }
        let low = bars(100), high = bars(6000)
        #expect(low.firstIndex(of: low.max()!)! < high.firstIndex(of: high.max()!)!)
        #expect(analyze([Float](repeating: 0, count: 2048)).allSatisfy { $0 == 0 })
    }

    @Test func meterFallsToZero() {
        var m = Meter()
        m.update([Float](repeating: 1, count: bandCount), 0.016)
        #expect(!m.still && m.bars[0] == 1)
        for _ in 0..<300 { m.update(nil, 0.016) }
        #expect(m.still)
    }
}

@Suite struct Lists {
    @Test func playlists() {
        let m3u = "\u{feff}#EXTM3U\n#EXTINF:5,Имя\nsub/a=b.mp3\r\n/abs/b.flac\nhttps://radio.example/live\nnotes.txt\n"
        let files = parseList(m3u, folder: "/music")
        #expect(files == ["/music/sub/a=b.mp3", "/abs/b.flac", "https://radio.example/live"])
        #expect(parseList("[playlist]\nFile1=a.mp3\nTitle1=A\nLength1=5\nNumberOfEntries=1\nVersion=2\n", folder: "/music") == ["/music/a.mp3"])
        #expect(parseList(writeList(files.map { ($0, "Имя", 5) }), folder: "/music") == files)
    }

    @Test func draggingRows() {
        #expect(reorder(5, marked: [1, 3], to: 0) == [1, 3, 0, 2, 4])
        #expect(reorder(5, marked: [1, 3], to: 5) == [0, 2, 4, 1, 3])
        #expect(reorder(5, marked: [1, 3], to: 3) == [0, 2, 1, 3, 4])
    }

    @Test func abLoop() {
        let start = AbLoop.off.press(10)
        #expect(start.press(9) == .off.press(10))
        let l = start.press(20)
        #expect(l.jump(19.9) == nil && l.jump(20) == 10)
        #expect(l.press(1) == .off)
    }

    @Test func nextTrack() {
        #expect(nextIndex(0, 3, .off, manual: false) == 1)
        #expect(nextIndex(2, 3, .off, manual: false) == nil)
        #expect(nextIndex(2, 3, .all, manual: false) == 0)
        #expect(nextIndex(1, 3, .one, manual: false) == 1)
        #expect(nextIndex(1, 3, .one, manual: true) == 2)
        #expect(nextIndex(0, 0, .all, manual: false) == nil)
    }

    @Test func resumeOnlyLongRecordings() {
        #expect(resumePoint(100, 240) == nil)
        #expect(resumePoint(1000, 5400) == 1000)
        #expect(resumePoint(5390, 5400) == nil)
        #expect(resumePoint(5, 5400) == nil)
    }

    @Test func fileTypes() {
        #expect(isMedia("a/Песня.MP3") && !isVideo("a/b.mp3"))
        #expect(isMedia("a/Кино.MKV") && isVideo("a/Кино.MKV"))
        #expect(!isMedia("a/cover.jpg"))
    }
}

@Suite struct LinksFromTheWeb {
    @Test func youTube() {
        for link in ["https://www.youtube.com/watch?v=aqz-KE-bpKQ", "https://youtu.be/aqz-KE-bpKQ?si=abc", "https://m.youtube.com/watch?app=desktop&v=aqz-KE-bpKQ",
                     "https://youtube.com/shorts/aqz-KE-bpKQ", "https://www.youtube.com/live/aqz-KE-bpKQ?feature=share", "https://music.youtube.com/watch?v=aqz-KE-bpKQ"] {
            #expect(embed(link) == .youTube(video: "aqz-KE-bpKQ", list: "", start: 0), "\(link)")
        }
        #expect(embed("https://youtu.be/aqz-KE-bpKQ?t=1m30s") == .youTube(video: "aqz-KE-bpKQ", list: "", start: 90))
        #expect(embed("https://www.youtube.com/playlist?list=PL123") == .youTube(video: "", list: "PL123", start: 0))
        // чужой код в номере ролика не проходит
        #expect(embed("https://youtu.be/a';alert(1)//") == nil)
        #expect(embed("https://www.youtube.com/@channel") == nil)
    }

    @Test func otherServices() {
        #expect(embed("https://vimeo.com/76979871") == .vimeo("76979871"))
        #expect(embed("https://vimeo.com/76979871/abc123") == .vimeo("76979871?h=abc123"))
        #expect(embed("https://www.twitch.tv/nasa") == .twitch("channel:\"nasa\""))
        for (link, part) in [("https://rutube.ru/video/0123456789abcdef0123456789abcdef/", "embed/0123456789abcdef"), ("https://vk.com/video-123_456", "oid=-123&id=456"),
                             ("https://vkvideo.ru/video-123_456?list=1", "oid=-123&id=456"), ("https://vk.com/feed?z=video-123_456%2Fabc", "oid=-123&id=456"),
                             ("https://www.dailymotion.com/video/x8abcd", "video=x8abcd")] {
            guard case .frame(_, let url)? = embed(link) else { Issue.record("\(link)"); continue }
            #expect(url.contains(part), "\(url)")
        }
        #expect(embed("https://example.com/video.mp4") == nil)
    }

    /// Обрывки адресов не должны ронять разбор.
    @Test func brokenLinks() {
        for link in ["https://", "https:///", "https://?", "https://vk.com", "https://vk.com/video", "https://vk.com/video%", "https://vk.com/?z=%", "https://vk.com/clip_",
                     "https://youtu.be/", "https://youtu.be/?t=99999999999999999999", "https://soundcloud.com/a/%zz", "https://vimeo.com/", "https://twitch.tv/videos", "https://#", "https://:80/"] {
            _ = embed(link)
            _ = linkTitle(link)
            _ = linkHost(link)
        }
        #expect(secondsIn("1h2m3s") == 3723 && secondsIn("99999999999999999999") > 0)
    }

    @Test func pastedText() {
        #expect(findLinks("смотри: youtu.be/aqz-KE-bpKQ и <https://example.com/a.mp3>, и/или 1/2") == ["https://youtu.be/aqz-KE-bpKQ", "https://example.com/a.mp3"])
        #expect(!isLink("/Users/me/http.mp3"))
    }

    @Test func pageAnswers() {
        let s = WebStatus(["p": true, "t": 12.5, "d": 60.0, "n": " Имя ", "e": false, "x": 0])
        #expect(s.known && s.playing && s.time == 12.5 && s.title == "Имя")
        #expect(!WebStatus(["u": 1]).known && !WebStatus(nil).known)
        #expect(WebStatus(["t": Double.nan, "d": -5.0]).time == 0)
    }

    @Test func bestStreamUpTo1080() {
        let list = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=640x360\na.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=9,RESOLUTION=3840x2160\nb.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=5,RESOLUTION=1920x1080\nc/c.m3u8\n"
        #expect(pickStream(list, URL(string: "https://x.example/v/main.m3u8")!) == "https://x.example/v/c/c.m3u8")
        #expect(pickStream("#EXTM3U\n#EXTINF:5,\na.ts\n", URL(string: "https://x.example/")!) == nil)
        #expect(pickStream("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1", URL(string: "https://x.example/")!) == nil)
    }
}

@Suite struct Saved {
    @Test func retiredSceneIsGone() throws {
        let one = { (id: String) in #"{"id":"\#(id)","title":"x","videos":[{"name":"\#(id)-1080.mp4","height":1080,"size":1,"sha256":""}]}"# }
        let list = try #require(Scene.parse(Data("[\(one("surf")),\(one("river")),\(one("rain")),\(one("cat"))]".utf8)))
        #expect(list.map(\.id) == ["surf", "cat"])
    }
    @Test func calmMix() throws {
        #expect(calmNames.count == Int(CALM_COUNT) && calmSets.allSatisfy { $0.volumes.count == calmNames.count })
        #expect(calmSets.allSatisfy { s in calmBeats.contains { $0.hz == s.beat } } && calmTones.contains(CalmMix().tone))
        // чужие числа в файле ничего не ломают
        let s = try #require(State.read(Data(#"{"calm":{"volumes":[5,1],"volume":-3,"beat":900,"tone":1}}"#.utf8)))
        #expect(s.calm.volumes == [1, 1] + [Double](repeating: 0, count: calmNames.count - 2) && s.calm.volume == 0 && s.calm.beat == 40 && s.calm.tone == 60)
        #expect(Set(calmGroups.flatMap(\.sounds)) == Set(calmNames.indices) && calmGroups.flatMap(\.sounds).count == calmNames.count)
        // восемь звуков прошлой версии остаются как были, новые молчат
        let old = try #require(State.read(Data(#"{"calm":{"volumes":[0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8],"volume":0.5,"beat":6,"tone":432}}"#.utf8)))
        #expect(old.calm.volumes.prefix(8) == [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8] && old.calm.volumes.dropFirst(8).allSatisfy { $0 == 0 } && old.calm.shape == calmShape)
        #expect((0..<200).allSatisfy { _ in let v = CalmWindow.surprise(); return v.count == calmNames.count && (2...4).contains(v.filter { $0 > 0 }.count) })
        var mine = State()
        mine.calm.volumes[3] = 0.25
        mine.calm.own = [.init(name: "Мой", volumes: mine.calm.volumes, beat: 6, tone: 528, shape: [0.1, 0.9, 0.5, 1])]
        #expect(State.read(try mine.json())?.calm == mine.calm)
    }
    @Test func calmSounds() {
        let source = CalmSource()
        var x = [Float](repeating: 0, count: 2 * 48000)
        var mix = CalmMix()
        func loud(_ seconds: Int) -> Float {
            for _ in 0..<seconds { calm_render(source.calm, &x, 48000) }
            #expect(x.allSatisfy { $0.isFinite && abs($0) <= 1 })
            return x.map(abs).max()!
        }
        #expect(loud(1) < 1e-6)
        for i in calmNames.indices {
            mix.volumes = calmNames.indices.map { $0 == i ? 1 : 0 }
            source.set(mix)
            if i == Int(CALM_ICE) { continue } // без записи молчит
            // капли и колокольчики звучат не каждую секунду
            #expect((0..<8).contains { _ in loud(1) > 0.01 }, "\(calmNames[i])")
        }
        mix.volumes = calmNames.map { _ in 1 }
        mix.volume = 1
        source.set(mix)
        #expect(loud(4) > 0.1)
        source.set(nil)
        #expect(loud(6) < 0.0005)
    }
    /// Записи из папки Sounds: все на месте, слышны и крутятся по кругу без щелчка.
    @Test @MainActor func calmRecords() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sounds")
        for (i, name) in CalmRecords.files {
            let b = try #require(await withCheckedContinuation { c in CalmRecords.load(i, in: folder) { c.resume(returning: $0) } }, "\(name)")
            #expect(b.frameLength > 48000 * 50, "\(name)")
        }
        // весь путь: попросили лёд, файл прочитался, звук пошёл
        let source = CalmSource(records: folder)
        var mix = CalmMix(), heard: Float = 0, second = [Float](repeating: 0, count: 2 * 48000)
        mix.volumes = calmNames.indices.map { $0 == Int(CALM_ICE) ? 1 : 0 }
        source.set(mix)
        calm_render(source.calm, &second, 48000)
        #expect(second.allSatisfy { abs($0) < 1e-6 })
        try await Task.sleep(for: .milliseconds(300))
        for _ in 0..<20 { calm_render(source.calm, &second, 48000); heard = max(heard, second.map(abs).max()!) }
        #expect(heard > 0.02 && heard <= 1)
        // настоящий круг: 12 секунд ровного тона, по 8 секунд между швами
        let c = calm_new(5)!, frames = 12 * 48000
        defer { calm_free(c) }
        let tone = (0..<2 * frames).map { Int16(9000 * sin(Double($0 / 2) * 2 * .pi * 200 / 48000)) }
        var x = [Float](repeating: 0, count: 2 * 48000), step: Float = 0, top: Float = 0
        tone.withUnsafeBufferPointer { p in
            calm_record(c, Int32(CALM_ICE), p.baseAddress, Int32(frames))
            calm_volume(c, Int32(CALM_ICE), 1)
            calm_shape(c, 0.5, 0, 0.5, 0)
            var last: Float = 0
            for _ in 0..<30 {
                calm_render(c, &x, 48000)
                for f in 0..<48000 { step = max(step, abs(x[2 * f] - last)); last = x[2 * f]; top = max(top, abs(last)) }
            }
        }
        #expect(top > 0.05 && step < top * 0.05, "шаг \(step), пик \(top)")
    }
    @Test func clickNeverHidesSpectrum() {
        var s = Spectrum.blocks
        for _ in 0..<7 { s = s.next; #expect(s != .off) }
        #expect(Spectrum.line.next == .blocks && Spectrum.off.next == .blocks)
    }

    @Test func keysSwap() throws {
        var s = Settings()
        s.bind(.next, Key.named("P")!)
        #expect(s.key(.next).name == "P" && s.key(.previous).name == "N")
        s.bind(.mute, Key.named("Q")!)
        #expect(s.fill("Звук ({mute}), {toggle}, {step}") == "Звук (Q), пробел, 5")
        var state = State()
        state.settings = s
        #expect(State.read(try state.json()) == state)
        #expect(Set(Key.all.map(\.code)).count == Key.all.count)
    }

    @Test func nonsenseIsRepaired() {
        let s = State.read(Data(#"{"volume":"громко","playlist":["/a.mp3"],"settings":{"zoom":-5,"kind":"Alien","step":1e308},"equalizer":{"bands":[1]},"repeat":"Never"}"#.utf8))
        #expect(s != nil && s!.equalizer.bands.count == 10 && s!.settings.zoom > 0 && s!.repeat == .off && (0...1).contains(s!.volume))
        #expect(State.read(Data("{обрыв".utf8)) == nil)
    }

    @Test func versions() {
        #expect(Updater.newer("0.10.0", "0.9.9") && Updater.newer("1.0", "0.9.9"))
        #expect(!Updater.newer("0.3.0", "0.3.0") && !Updater.newer("0.2.9", "0.3.0") && !Updater.newer("мусор", "0.3.0"))
    }

    @Test func releaseWithoutChecksumIsRefused() {
        let json = { (digest: String) in Data(#"{"tag_name":"v0.4.0","body":"Новое","assets":[{"name":"S.dmg","size":5,"browser_download_url":"https://example.com/a.dmg","digest":\#(digest)}]}"#.utf8) }
        #expect(Updater.parse(json(#""sha256:abc""#))?.version == "0.4.0")
        #expect(Updater.parse(json("null")) == nil)
    }

    @Test func updateAnswers() {
        let json = Data(#"{"tag_name":"v0.4.1","body":"","assets":[{"name":"latest.json","size":1,"browser_download_url":"https://e.com/l","digest":"sha256:1"},{"name":"S.dmg","size":5,"browser_download_url":"https://e.com/a.dmg","digest":"sha256:abc"}]}"#.utf8)
        guard case .available(let r) = Updater.verdict(json, 200, now: "0.4.0") else { Issue.record("не видно новой версии"); return }
        #expect(r.url.absoluteString == "https://e.com/a.dmg" && r.sha256 == "abc")
        #expect(Updater.verdict(json, 200, now: "0.4.1") == .latest)
        #expect(Updater.verdict(Data("{}".utf8), 403) == .failed("GitHub просит подождать, попробуйте через час"))
        for (data, code) in [(nil, 200), (Data(), 404), (Data("<html>".utf8), 200)] as [(Data?, Int)] {
            guard case .failed = Updater.verdict(data, code) else { Issue.record("\(code)"); continue }
        }
    }

    @Test func scenes() {
        let videos = [Scene.File(name: "a", height: 2160, size: 1, sha256: ""), Scene.File(name: "b", height: 1080, size: 1, sha256: "")]
        #expect(Scene.choose(videos, 720)?.name == "b" && Scene.choose(videos, 1440)?.name == "a" && Scene.choose(videos, 4320)?.name == "a")
        #expect(Scene.choose([], 1080) == nil)
        let json = { (n: String) in Data(#"[{"id":"x","title":"Х","videos":[{"name":"\#(n)","height":1080,"size":1,"sha256":""}]}]"#.utf8) }
        #expect(Scene.parse(json("fire-1080.mp4"))?.count == 1)
        for bad in ["../x.mp4", "/etc/x", ".hidden", ""] { #expect(Scene.parse(json(bad))?.isEmpty == true, "\(bad)") }
        #expect(Scene.parse(Data("<html>".utf8)) == nil)
        #expect(heightFor("Apple M1") == 1440 && heightFor("Apple M4 Pro") == 2160 && heightFor("Intel") == 1080)
    }
}

@Suite struct Speech {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Languages").standardized
    static func table(_ code: String) throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appendingPathComponent(code + ".json")))
    }
    static func holes(_ s: String) -> [String] { s.matches(of: #/\{\w+\}/#).map { String($0.output) }.sorted() }

    /// Ни один язык не отстаёт: те же тексты, те же вставки.
    @Test func everyLanguageIsComplete() throws {
        let english = try Self.table("en")
        #expect(english.count > 700 && Words.all.count == 18)
        for (code, _) in Words.all where code != "ru" {
            let t = try Self.table(code)
            #expect(Set(t.keys) == Set(english.keys), "\(code)")
            for (key, text) in t { #expect(!text.isEmpty && Self.holes(key) == Self.holes(text), "\(code): \(key)") }
        }
    }
    /// Каждый текст из программы переведён.
    @Test func everyTextIsTranslated() throws {
        let english = try Self.table("en"), code = Self.folder.appendingPathComponent("../Sources/Sonora").standardized
        var seen = 0
        for f in try FileManager.default.contentsOfDirectory(at: code, includingPropertiesForKeys: nil) where f.pathExtension == "swift" {
            for m in try String(contentsOf: f, encoding: .utf8).matches(of: #/\bL\("([^"\\]+)"\)/#.wordBoundaryKind(.simple)) {
                seen += 1
                #expect(english[String(m.output.1)] != nil, "\(f.lastPathComponent): \(m.output.1)")
            }
        }
        #expect(seen > 300)
    }
    @Test func inserts() {
        let (n, name) = (7, "a{1}b")
        let p: Phrase = "Скачать \(n) из \(name)"
        #expect(p.key == "Скачать {1} из {2}" && p.text([:]) == "Скачать 7 из a{1}b")
        #expect(p.text([p.key: "{2}: {1} {нет}"]) == "a{1}b: 7 {нет}")
    }
    @Test func choosing() {
        #expect(Words.choose("ja", ["de-DE"]) == "ja" && Words.choose("", ["de-DE", "en"]) == "de")
        #expect(Words.choose("", ["sv-SE", "pt-BR"]) == "pt" && Words.choose("", ["sv"]) == "en" && Words.choose("", ["zh-Hans-CN"]) == "zh")
    }
}

@Suite struct Pictures {
    let box = URL(fileURLWithPath: realpath(NSTemporaryDirectory(), nil).map { String(cString: $0) } ?? "/tmp").appendingPathComponent("sonora-pictures-\(UUID().uuidString)")
    func put(_ name: String, _ text: String = "x") throws -> URL {
        let u = box.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        return u
    }
    /// Папка берётся вместе с вложенными, по порядку, без повторов и чужих файлов.
    @Test func ownPhotos() throws {
        defer { try? FileManager.default.removeItem(at: box) }
        let ten = try put("a10.jpg"), two = try put("a2.JPG"), deep = try put("b/c.heic")
        _ = try put("note.txt"); _ = try put(".hidden.jpg")
        let got = AlbumView.photos([box.path, two.path, "/no/such/file.jpg"])
        #expect(got == [two.path, ten.path, deep.path])
    }
    /// Скачанная заставка появляется в списке, недокачанная нет.
    @Test func appleFilms() throws {
        defer { try? FileManager.default.removeItem(at: box) }
        let ids = (0..<3).map { _ in UUID().uuidString }
        let list = ids.map { #"{"id":"\#($0)","accessibilityLabel":"Film \#($0.prefix(4))"}"# }.joined(separator: ",")
        _ = try put("manifest/entries.json", #"{"assets":[\#(list),{"id":"../../x","accessibilityLabel":"bad"}]}"#)
        _ = try put("videos/\(ids[0]).mov"); _ = try put("videos/\(ids[1]).mov", "")
        #expect(Aerials.films(in: box, language: "ru").map(\.id) == [Aerials.mark + ids[0]])
        _ = try put("videos/\(ids[2]).mov")
        #expect(Set(Aerials.films(in: box, language: "ja").map(\.id)) == [Aerials.mark + ids[0], Aerials.mark + ids[2]])
        #expect(Aerials.films(in: box.appendingPathComponent("none")).isEmpty)
    }
    @Test func albums() throws {
        func album(_ photo: String) -> Data { Data(#"[{"id":"woods","title":"Лес","names":{"en":"Forest"},"videos":[],"photos":[{"name":"\#(photo)","size":1,"sha256":""}]}]"#.utf8) }
        let s = try #require(Scene.parse(album("photo-1.jpg"))?.first)
        #expect(s.album && s.name("ru") == "Лес" && s.name("en") == "Forest" && s.photoFiles.isEmpty && s.missing(0).count == 1)
        #expect(Scene.parse(album("../1.jpg"))?.isEmpty == true)
    }
}

@Suite struct Films {
    @Test func subtitles() throws {
        let file = home.appendingPathComponent("a.srt")
        let text = "1\n00:00:01,000 --> 00:00:02,500\n<i>Привет</i>\nмир\n\n2\n00:01:00,000 --> 00:01:01,000\nДва\n"
        for encoding in [String.Encoding.utf8, .windowsCP1251, .utf16] {
            try text.data(using: encoding)!.write(to: file)
            let s = readSubtitles("/film.mkv", .file(file.path), Cancel())
            #expect(s.first == Subtitle(from: 1, to: 2.5, text: "Привет\nмир") && s.count == 2, "\(encoding)")
        }
        #expect(plainSubtitle(#"0,0,Default,,0,0,0,,{\an8}Раз\NДва, три"#) == "Раз\nДва, три")
    }

    @Test func trackByLanguage() {
        #expect(trackIn(["English", "Русский"], "nonsense") == nil)
        #expect(trackIn([], "rus") == nil)
    }
}

@Suite struct Colors {
    /// Любой выбранный цвет читается в каждом виде, даже чёрный на чёрном.
    @Test func anyAccentIsReadable() {
        for kind in Kind.allCases { for mode in [Mode.dark, .light] {
            for c in [[29, 60, 95], [0, 0, 0], [255, 255, 255], [0, 0, 255], [40, 0, 0], [255, 240, 0], [42, 45, 51], [128, 128, 128]] {
                var s = Settings()
                (s.kind, s.mode, s.accent) = (kind, mode, c)
                for l in [Look(s), Look(s).darkly] {
                    for ground in [l.body, l.display, l.raised] { #expect(l.accent.contrast(ground) >= 4.4, "\(kind) \(mode) \(c)") }
                    #expect(l.accent.contrast(l.onAccent) >= 4.4, "\(kind) \(mode) \(c)")
                }
            }
        } }
        var s = Settings()
        s.accent = [0x5a, 0xa9, 0xff] // хороший цвет не трогаем
        #expect(Look(s).accent.bytes == s.accent)
    }
}

@Suite struct Magnet {
    let main = CGRect(x: 100, y: 400, width: 460, height: 178)

    @Test func list() {
        let home = dockedFrame(.list, main: main, height: 210)
        #expect(home.maxY == main.minY - gap && home.width == main.width)
        #expect(sticks(.list, main: main, window: home.offsetBy(dx: 40, dy: -15)))
        #expect(!sticks(.list, main: main, window: home.offsetBy(dx: 0, dy: -80)))
        #expect(!sticks(.list, main: main, window: home.offsetBy(dx: 1200, dy: 0)))
    }

    @Test func video() {
        let home = dockedFrame(.video, main: main, height: 260)
        #expect(home.minY == main.maxY + gap)
        #expect(sticks(.video, main: main, window: home.offsetBy(dx: 0, dy: 20)))
        #expect(!sticks(.video, main: main, window: home.offsetBy(dx: 0, dy: 40)))
    }
}

/// Настоящие окна и настоящие нажатия, только далеко за краем экрана.
@MainActor @Suite struct Keyboard {
    @Test func spectrumLeavesAndReturns() {
        let player = Player()
        func press(_ m: NSMenu?, _ title: String) -> Bool {
            guard let i = m?.items.first(where: { $0.title == title }) else { return false }
            return NSApplication.shared.sendAction(i.action!, to: i.target, from: i)
        }
        player.set(spectrum: .line)
        #expect(press(popup(player.moreItems(all: false)).item(withTitle: "Спектр")?.submenu, "Убрать спектр"))
        #expect(player.state.settings.spectrum == .off && player.message.contains("Показать спектр"))
        #expect(press(popup(player.moreItems(all: false)), "Показать спектр"))
        #expect(player.state.settings.spectrum == .blocks && player.message.isEmpty)
    }

    @Test func keys() throws {
        let folder = home.path
        try #require(State.folder.path.hasPrefix(folder))
        _ = NSApplication.shared
        let player = Player(), ui = player.ui
        ui.main.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        ui.main.orderBack(nil)
        defer { ui.main.orderOut(nil) }
        let press = { (code: UInt16, flags: NSEvent.ModifierFlags, again: Bool) in
            ui.key(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: ui.main.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: again, keyCode: code)!)
        }
        player.set(volume: 0.5)
        #expect(press(126, [], false) && abs(player.state.volume - 0.55) < 1e-6)
        #expect(press(126, [], true) && abs(player.state.volume - 0.6) < 1e-6) // удержание
        #expect(press(125, [], false) && abs(player.state.volume - 0.55) < 1e-6)
        #expect(press(30, [], false) && player.speed > 1)
        #expect(press(33, [], false) && player.speed == 1)
        // незнакомая клавиша и сочетания с Command уходят системе
        #expect(!press(12, [], false) && !press(45, .command, false))
        // пустой список: ничего не падает
        for code: UInt16 in [49, 45, 35, 124, 123, 46, 46, 3, 1, 51, 117, 36, 76] { #expect(press(code, [], false), "\(code)") }
        player.state.settings.bind(.louder, Key.named("Q")!)
        let before = player.state.volume
        #expect(press(12, [], false) && player.state.volume > before)
    }

    /// Плейлист отрывают за полосу и возвращают обратно; плеер уводит прилипших за собой.
    @Test func tearOffAndReturn() throws {
        let folder = home.path
        try #require(State.folder.path.hasPrefix(folder))
        _ = NSApplication.shared
        let player = Player(), ui = player.ui
        player.state.playlistWindow = Panel()
        // совсем за край система окна не пускает, поэтому они на экране, но прозрачные
        for w in [ui.main, ui.list.window] { (w.alphaValue, w.ignoresMouseEvents) = (0, true) }
        let corner = NSScreen.main?.visibleFrame ?? .zero
        ui.main.setFrameOrigin(NSPoint(x: corner.minX + 200, y: corner.minY + 500))
        ui.main.orderBack(nil)
        ui.list.show()
        defer { ui.list.hide(); ui.main.orderOut(nil) }
        let there = { dockedFrame(.list, main: ui.main.frame, height: ui.list.window.frame.height) }
        let pull = { (x: CGFloat, y: CGFloat) in
            ui.list.drag(.began, mouse: .zero)
            ui.list.drag(.moved, mouse: CGPoint(x: x, y: y))
            ui.list.drag(.ended, mouse: CGPoint(x: x, y: y))
        }
        #expect(ui.list.window.frame == there() && ui.list.window.parent === ui.main)
        pull(10, -12) // чуть-чуть: магнит держит
        #expect(ui.list.panel.docked && ui.list.window.frame == there())
        pull(120, -150)
        #expect(!ui.list.panel.docked && ui.list.window.parent == nil && ui.list.window.frame.origin == CGPoint(x: there().minX + 120, y: there().minY - 150))
        pull(-110, 140) // не ровно, но рядом
        #expect(ui.list.panel.docked && ui.list.window.frame == there() && ui.list.window.parent === ui.main)
        ui.main.setFrameOrigin(NSPoint(x: corner.minX + 320, y: corner.minY + 450))
        #expect(ui.list.window.frame == there())
    }
}

/// Приветствие входит в уже играющий звук; голоса бывают с разной частотой. Ошибка здесь роняла всю программу.
@Suite struct Hall {
    @Test @MainActor func joinsRunningSound() async throws {
        let engine = Engine()
        engine.calm(CalmMix()) // тишина, но звуковая карта работает
        for hz in [22050.0, 24000, 44100, 16000] {
            engine.hall(0)
            let f = AVAudioFormat(standardFormatWithSampleRate: hz, channels: 1)!
            let b = try #require(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 2000))
            b.frameLength = 2000
            memset(b.floatChannelData![0], 0, 8000)
            engine.say(b)
            engine.say(pause: 0.05)
            try await Task.sleep(for: .milliseconds(150))
        }
        engine.leaveHall(after: 0)
        engine.calm(nil)
        engine.hall(0) // без музыки, с хором
        try await Task.sleep(for: .milliseconds(150))
        engine.leaveHall(after: 0)
    }
    /// Уровни для визуализации не зависят от того, видно ли главное окно.
    @Test @MainActor func visualKeepsItsOwnPace() async throws {
        let player = Player()
        player.meter.update([Float](repeating: 1, count: bandCount), 0)
        let source = try #require(player.ui.visual.drawing.source)
        var last = source().0.bars[0]
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(20))
            let next = source().0.bars[0]
            #expect(next < last)
            last = next
        }
    }
}

/// Новая сцена не должна ждать, пока часы дойдут до кадров прежней.
@Suite struct SceneChange {
    @Test @MainActor func nextFilmDoesNotWaitForTheOldOne() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sonora-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("film.mp4").path
        try await film(file, seconds: 8)
        let view = PictureView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 320, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        defer { window.close() }
        func run(_ file: String, _ at: Double, _ wait: Double) async throws -> Double {
            let media = Media(file)
            try media.open(hardware: true)
            let d = try Deck(media, at: at, looped: true), zero = now() + 0.15
            d.clock = { let t = now() - zero; return t < 0 ? (at, 0) : (at + t, 1) }
            view.renew(0.2)
            d.show(on: view.video)
            try await Task.sleep(for: .seconds(wait))
            var got = -1.0
            // яркость кадра говорит, какой он по счёту: верим экрану, а не очереди
            if #available(macOS 14.4, *), let b = view.video.sampleBufferRenderer.displayedPixelBuffer() {
                CVPixelBufferLockBaseAddress(b, .readOnly)
                got = Double((CVPixelBufferGetBaseAddressOfPlane(b, 0) ?? CVPixelBufferGetBaseAddress(b)!).load(as: UInt8.self))
                CVPixelBufferUnlockBaseAddress(b, .readOnly)
            } else { got = d.latest * 30 }
            d.show(on: nil)
            d.stop()
            return got
        }
        #expect(try await run(file, 5, 1) > 160)
        #expect((30...120).contains(try await run(file, 0, 2)))
    }
    private func film(_ path: String, seconds: Int) async throws {
        let w = try AVAssetWriter(outputURL: URL(fileURLWithPath: path), fileType: .mp4)
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180])
        w.add(i)
        #expect(w.startWriting())
        w.startSession(atSourceTime: .zero)
        for n in 0..<seconds * 30 {
            while !i.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var b: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, a.pixelBufferPool!, &b)
            CVPixelBufferLockBaseAddress(b!, [])
            memset(CVPixelBufferGetBaseAddress(b!), Int32(n), CVPixelBufferGetDataSize(b!))
            CVPixelBufferUnlockBaseAddress(b!, [])
            a.append(b!, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
        }
        i.markAsFinished()
        await w.finishWriting()
    }
}
