import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Всё состояние программы и действия. Окна только показывают его и зовут отсюда.
final class Player {
    var state: State
    let engine = Engine()
    let scenes = Scenes()
    let updater = Updater()
    private(set) lazy var ui = Windows(self)
    private let work = DispatchQueue(label: "sonora.open", qos: .userInitiated, attributes: .concurrent)

    // что играет
    private(set) var current: Int?
    var selected: Int?
    var marked = IndexSet()
    private(set) var web: Web?
    private(set) var shape: Shape?
    private(set) var duration = 0.0
    private(set) var levels: [Float] = []
    private(set) var cover: NSImage?
    private var loudness: Double?
    private var opening: Media?
    private var ticket = 0 // номер открытия: ответы на старые не нужны
    private var resume: Double?
    private(set) var ab = AbLoop.off
    private var wave = Cancel()
    /// Полоса перемотки под пальцем.
    var seeking: Double?
    var message = "" { didSet { if message != oldValue { (since, stuck) = (now(), false) } } }
    /// Сообщение о неудаче: само не гаснет, пока ничего не играет.
    private var stuck = false
    private func complain(_ text: String) {
        message = text
        stuck = true
    }
    private var since = 0.0

    // видео
    var turn = 0, mirror = false, crop = 1.0
    var aspect: Double?
    private(set) var subtitles: [Subtitle] = []
    private(set) var source = SubtitleSource.auto
    private var subtitleWork = Cancel()
    var delay = 0.0
    private(set) var stills: Stills?
    var osd: (text: String, since: Double)?

    // список
    private var queue: [String] = []
    private var ready: (path: String, queued: Bool)?
    private var played = Set<String>()
    private var history: [String] = []
    private var undos: [(list: [String], current: String?)] = []
    private var muted: Double?
    var sleep: Date?
    private(set) var sleepAfterTrack = false
    private var failures = 0

    var meter = Meter()
    private var metered = 0.0
    private var scanning = Set<String>()
    private var scanLeft = 0
    private var saver: Timer?
    private var awake: NSObjectProtocol?

    init() {
        state = State.load()
        if let v = state.settings.startVolume { state.volume = v }
        engine.volume = state.volume
        engine.trouble = { [weak self] in self?.message = $0 }
    }

    /// После того как окна готовы.
    func begin(opening files: [String]) {
        usePrefs()
        if let d = state.settings.device, !engine.use(device: d) {
            message = L("«\(d)» не подключено, играю как в macOS")
            state.settings.device = nil
        }
        if files.isEmpty && state.settings.resume { restore() }
        scan()
        if state.autoUpdate && Int(Date().timeIntervalSince1970) - state.checked > 86400 {
            state.checked = Int(Date().timeIntervalSince1970)
            updater.check()
        }
        if !files.isEmpty { open(files) } else if !state.introduced {
            ui.welcome.show()
            state.introduced = true
        }
        state.welcomed = true
    }

    /// Возвращает последний трек на паузе, там же, где его оставили.
    private func restore() {
        guard let last = state.last, let i = state.playlist.firstIndex(of: last.path), isLink(last.path) || exists(last.path) else { return }
        if isVideo(last.path) || isLink(last.path) {
            // окно видео само не выскакивает
            selected = i
            marked = [i]
        } else {
            let whole = state.duration(last.path)
            // доигранный до конца трек начинаем сначала
            start(i, paused: !state.settings.autoplay, at: whole > 0 && last.position > whole - 1 ? 0 : last.position)
        }
    }

    // MARK: сохранение

    /// Записывает не чаще раза в секунду: список бывает на тысячи строк.
    func save() {
        saver?.invalidate()
        saver = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in self?.write() }
        ui.refresh()
    }

    func write() {
        saver?.invalidate()
        guard let data = try? state.json() else { return }
        try? FileManager.default.createDirectory(at: State.folder, withIntermediateDirectories: true)
        try? data.write(to: State.file, options: .atomic)
    }

    func quit() {
        if let muted { state.volume = muted }
        rememberPlace()
        ui.rememberPlaces()
        write()
        engine.stop()
    }

    // MARK: файлы

    var path: String? { current.flatMap { state.playlist.indices.contains($0) ? state.playlist[$0] : nil } }
    func index(_ path: String) -> Int? { state.playlist.firstIndex(of: path) }

    /// Просит прочитать длительность и теги у новых файлов.
    private func scan() {
        for path in state.playlist where state.meta[path] == nil && !isLink(path) && !scanning.contains(path) {
            scanning.insert(path)
            scanLeft += 1
            Self.scanner.addOperation { [weak self] in
                let meta = Media.meta(path)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.scanning.remove(path)
                    self.scanLeft -= 1
                    self.state.meta[path] = meta
                    self.ui.list.changed()
                    if self.scanLeft == 0 { self.save() }
                }
            }
        }
    }
    private static let scanner: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        return q
    }()

    /// Файлы и папки, брошенные в окно или выбранные в диалоге.
    func add(_ paths: [String]) {
        read(paths) { [self] found in
            if found.isEmpty {
                message = L("Здесь нет музыки и видео, которые умеет Sonora")
                return
            }
            let before = state.playlist.count
            let first = append(found)
            let added = state.playlist.count - before
            message = added == 0 ? L("Это уже есть в списке") : L("Добавлено: \(tracks(added))")
            // пустой плеер сразу играет то, что в него бросили
            if state.settings.playAdded || (before == 0 && !loaded), let first { playOpened(first) }
        }
    }

    /// Файлы из Finder: добавить и сразу включить первый.
    func open(_ paths: [String]) {
        read(paths) { [self] found in
            guard !found.isEmpty else {
                message = L("Этот файл Sonora не играет")
                return
            }
            if state.settings.replaceList && !state.playlist.isEmpty { clear() }
            if let i = append(found) { playOpened(i) }
        }
    }

    /// Большую папку читаем в стороне, чтобы окно не замирало.
    private func read(_ paths: [String], _ done: @escaping ([String]) -> Void) {
        work.async {
            let found = collect(paths)
            DispatchQueue.main.async {
                done(found)
                self.ui.refresh()
            }
        }
    }

    /// Добавляет новое и возвращает место первого.
    private func append(_ found: [String]) -> Int? {
        var have = Set(state.playlist)
        let new = found.filter { have.insert($0).inserted }
        if !new.isEmpty {
            forgetReady()
            state.playlist += new
        }
        scan()
        save()
        return found.first.flatMap(index)
    }

    /// Добавляет ссылки из текста и сразу включает первую.
    @discardableResult
    func addLinks(_ text: String) -> Bool {
        let links = findLinks(text)
        guard let i = links.isEmpty ? nil : append(links) else { return false }
        play(i)
        return true
    }

    private func playOpened(_ i: Int) { play(i, paused: state.settings.openPaused) }

    // MARK: воспроизведение

    var loaded: Bool { engine.deck != nil || web != nil || opening != nil }
    var playing: Bool { web?.status.playing ?? (engine.playing && !engine.finished) }
    var busy: Bool { opening != nil || (engine.playing && engine.deck?.waiting == true) }
    var position: Double { web?.status.time ?? (engine.deck == nil ? resume ?? 0 : engine.position) }
    var hasPicture: Bool { shape != nil || web != nil }
    var live: Bool { loaded && opening == nil && duration <= 0 }
    var sounds: [String] { engine.deck?.media.sounds ?? [] }
    var inner: [String] { engine.deck?.media.subtitles ?? [] }

    func play(_ i: Int, paused: Bool = false) {
        guard state.playlist.indices.contains(i) else { return }
        let place = state.settings.places ? state.positions[state.playlist[i]] : nil
        start(i, paused: paused, at: place ?? 0)
        if let place, message.isEmpty { message = L("Продолжаем с \(clock(place))") }
    }

    private func start(_ i: Int, paused: Bool, at: Double, track: Int? = nil, quiet: Bool = false) {
        rememberPlace()
        silence()
        guard state.playlist.indices.contains(i) else { return }
        let path = state.playlist[i]
        ticket += 1
        let mine = ticket
        resume = at > 0 ? at : nil
        if !quiet { message = "" }
        nowCurrent(i, path)
        if isLink(path) && embed(path) != nil { return showWeb(path, asPage: false) }
        if isLink(path) { message = L("Открываю ссылку…") }
        let media = Media(path)
        opening = media
        let s = state.settings
        engine.playing = false
        work.async { [self] in
            let result = Result { () throws -> (Deck, Int) in
                try media.open(hardware: s.hardware, deinterlace: s.deinterlace)
                let sound = track ?? trackIn(media.sounds, s.soundLanguage) ?? 0
                return (try Deck(media, sound: sound, at: at), sound)
            }
            DispatchQueue.main.async { [self] in
                guard mine == ticket else {
                    if case .success(let (deck, _)) = result { deck.stop() }
                    return
                }
                opening = nil
                switch result {
                case .success(let (deck, sound)):
                    failures = 0
                    resume = nil
                    if !quiet && isLink(path) { message = "" }
                    let title = media.tag("icy-name", "title")
                    if isLink(path) && !title.isEmpty { state.titles[path] = title }
                    engine.load(deck, path: path, track: sound, paused: paused)
                    opened(path)
                case .failure(let e):
                    let text = (e as? Trouble)?.text ?? L("неизвестная ошибка")
                    if text == isPage && isLink(path) { return showWeb(path, asPage: true) }
                    failed(text)
                }
                ui.refresh()
            }
        }
    }

    /// Сломанный файл не должен останавливать весь список.
    private func failed(_ text: String) {
        complain(L("Не открывается: \(text)"))
        failures += 1
        guard failures < state.playlist.count, failures < 20, state.settings.autoNext, let i = current, i + 1 < state.playlist.count else { return ui.pictureGone() }
        let mine = ticket, name = state.title(state.playlist[i])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
            guard mine == ticket && !loaded else { return }
            // дальше на экране уже другой трек, поэтому называем виновника
            message = L("Пропущен «\(name)»: \(text)")
            next(manual: false, keep: true)
        }
    }

    /// Файл открыт: длительность, волна, картинка, субтитры.
    private func opened(_ path: String) {
        guard let deck = engine.deck else { return }
        duration = deck.media.duration
        if duration > 0 {
            var m = state.meta[path] ?? Meta()
            m.duration = duration
            state.meta[path] = m
        }
        makeWave(path)
        let had = hasPicture
        shape = deck.media.shape
        (subtitles, source, delay) = ([], .auto, 0)
        subtitleWork.stop()
        stills = nil
        if shape != nil {
            if !isLink(path) { stills = Stills(path) }
            let track = trackIn(inner, state.settings.subtitleLanguage)
            if state.settings.subtitleAuto {
                loadSubtitles(besideSubtitles(path) == nil ? track.map(SubtitleSource.track) ?? .auto : .auto)
            }
        }
        ui.picture(had: had)
    }

    private func makeWave(_ path: String) {
        wave.stop()
        wave = Cancel()
        (levels, loudness) = ([], nil)
        applyLeveling()
        // волну ссылки не строим: пришлось бы скачать её целиком
        if isLink(path) { return }
        let mine = wave
        work.async { [weak self] in
            let found = Media.levels(path, mine)
            DispatchQueue.main.async {
                guard let self, let found, !mine.on else { return }
                (self.levels, self.loudness) = (found.levels, found.loudness)
                self.applyLeveling()
                self.ui.refresh()
            }
        }
    }

    /// Открывает плеер сервиса или, если `asPage`, саму страницу.
    private func showWeb(_ link: String, asPage: Bool) {
        let e = asPage ? nil : embed(link)
        silence()
        guard let page = e.map({ Web($0, volume: state.volume, start: resume ?? 0) }) ?? Web(page: link) else {
            complain(L("Не удалось открыть страницу"))
            return
        }
        page.failed = { [weak self, weak page] text in
            guard let self, page === self.web else { return }
            self.complain(L("Не открывается: \(text)"))
        }
        web = page
        if case .frame = e { message = L("Управление в окне видео") } else { message = e == nil ? L("Управление в окне видео") : "" }
        ui.picture(had: false)
    }

    /// Обрывает то, что играло, но список и окна не трогает.
    private func silence() {
        forgetReady()
        opening?.cancel()
        opening = nil
        wave.stop()
        subtitleWork.stop()
        web?.close()
        web = nil
        engine.stop()
        (shape, duration, stills, subtitles) = (nil, 0, nil, [])
    }

    /// Общее для обычного запуска и перехода встык.
    private func nowCurrent(_ i: Int, _ path: String) {
        (ab, seeking) = (.off, nil)
        (current, selected, marked) = (i, i, [i])
        (cover, levels) = (nil, [])
        (turn, mirror, crop) = (0, false, 1)
        duration = state.duration(path)
        if !isLink(path) && !isVideo(path) {
            work.async { [weak self] in
                let image = Media.cover(path)
                DispatchQueue.main.async {
                    guard let self, self.path == path else { return }
                    self.cover = image
                    self.ui.refresh()
                }
            }
        }
        played.insert(path)
        if history.last != path { history.append(path) }
        if history.count > 500 { history.removeFirst(100) }
        ui.list.reveal(i)
        ui.refresh()
    }

    /// Запоминает место в длинной записи и последний трек.
    func rememberPlace() {
        guard let path, engine.deck != nil || (web?.status.known == true && duration > 0) else { return }
        let at = position
        state.positions[path] = resumePoint(at, duration)
        state.last = Last(path: path, position: at)
    }

    func stop() {
        rememberPlace()
        ticket += 1
        silence()
        (ab, resume) = (.off, nil)
        ui.pictureGone()
        ui.refresh()
    }

    func toggle() {
        if let web {
            web.status.playing ? web.pause() : web.play()
            ui.showVideoIfHidden()
        } else if engine.deck != nil {
            if engine.finished { seek(0) }
            engine.playing.toggle()
            rememberPlace()
            save()
        } else if opening != nil {
            stop()
        } else {
            play(selected ?? current ?? 0)
        }
        ui.refresh()
    }

    func seek(_ to: Double) {
        guard duration > 0 else { return } // прямой эфир не перематывается
        let to = min(max(to, 0), max(duration - 0.05, 0))
        if let web { web.seek(to) } else if engine.deck != nil {
            engine.seek(to)
        } else if opening != nil { resume = to }
        // подготовленный следующий трек остаётся годным
        shown = nil
        ui.refresh()
    }

    func jump(by step: Double) {
        guard duration > 0 else { return }
        let to = min(max(position + step, 0), duration)
        // за концом ждёт следующий трек, а не последняя доля секунды
        seek(to)
        say(clock(to))
    }

    // MARK: следующий и предыдущий

    /// Что играть дальше, и пришло ли это из очереди.
    private func pickNext(manual: Bool) -> (Int, Bool)? {
        while !queue.isEmpty {
            if let i = index(queue.removeFirst()) { return (i, true) }
        }
        let count = state.playlist.count
        if !state.shuffle || (state.repeat == .one && !manual) {
            guard let current else { return count > 0 ? (0, false) : nil }
            return nextIndex(current, count, state.repeat, manual: manual).map { ($0, false) }
        }
        let pick = { [self] in state.playlist.indices.filter { !played.contains(state.playlist[$0]) }.randomElement() }
        if let i = pick() { return (i, false) }
        // всё сыграно: новый круг только с повтором или по кнопке
        if state.repeat == .off && !manual { return nil }
        played = count > 1 ? Set([path].compactMap { $0 }) : []
        return pick().map { ($0, false) }
    }

    /// Незадолго до конца готовит следующий трек, чтобы не было паузы.
    private func prepareNext() {
        let left = duration - position
        guard engine.deck != nil, playing, duration > 0, left < 8, left > 0.3, ready == nil, !sleepAfterTrack, state.settings.autoNext, ab == .off, shape == nil else { return }
        guard let (i, queued) = pickNext(manual: false) else { return }
        let path = state.playlist[i]
        ready = (path, queued)
        // место в длинной записи и картинка открываются обычным путём
        if isLink(path) || isVideo(path) || (state.settings.places && state.positions[path] != nil) { return }
        let mine = ticket, s = state.settings
        work.async { [weak self] in
            let media = Media(path)
            let deck = (try? media.open()).flatMap { media.shape == nil ? try? Deck(media, sound: trackIn(media.sounds, s.soundLanguage) ?? 0) : nil }
            DispatchQueue.main.async {
                guard let self, let deck, mine == self.ticket, self.ready?.path == path else { deck?.stop(); return }
                self.engine.prepare(deck)
            }
        }
    }

    /// План изменился: подготовленный трек больше не нужен.
    func forgetReady() {
        if let r = ready, r.queued { queue.insert(r.path, at: 0) }
        ready = nil
        engine.forget()
    }

    func next(manual: Bool, keep: Bool = false) {
        let text = message
        let planned = manual ? nil : ready.flatMap { index($0.path) }
        if manual { forgetReady() }
        ready = nil
        if let i = planned ?? pickNext(manual: manual)?.0 {
            play(i)
            if keep { message = text }
        } else {
            stop()
            played.removeAll()
        }
    }

    func previous() {
        // после 3 секунд «назад» возвращает в начало трека
        if loaded && duration > 0 && position > 3 { return seek(0) }
        if state.shuffle {
            guard history.count > 1 else { return seek(0) }
            history.removeLast()
            if let i = index(history.removeLast()) { play(i) }
        } else if let current {
            play(current > 0 ? current - 1 : state.repeat == .all ? state.playlist.count - 1 : 0)
        }
    }

    func enqueue(_ path: String) {
        forgetReady()
        if !queue.contains(path) { queue.append(path) }
        ui.refresh()
    }
    func place(inQueue path: String) -> Int? { queue.firstIndex(of: path).map { $0 + 1 } }

    // MARK: список

    private func keepForUndo() {
        undos.append((state.playlist, path))
        if undos.count > 20 { undos.removeFirst() }
    }

    func undo() {
        guard let last = undos.popLast() else { return }
        let now = path ?? last.current
        forgetReady()
        state.playlist = last.list
        current = loaded ? now.flatMap(index) : nil
        selected = current
        marked = []
        message = L("Плейлист восстановлен")
        save()
    }

    func remove(_ rows: IndexSet) {
        let rows = rows.filteredIndexSet { state.playlist.indices.contains($0) }
        guard let first = rows.first else { return }
        keepForUndo()
        forgetReady()
        if let c = current, rows.contains(c) {
            stop()
            current = nil
        }
        apply(state.playlist.indices.filter { !rows.contains($0) })
        // выделение встаёт на соседнюю строку, чтобы удалять подряд
        selected = state.playlist.isEmpty ? nil : min(first, state.playlist.count - 1)
        marked = selected.map { [$0] } ?? []
        message = L("Убрано: \(tracks(rows.count)). Вернуть: ⌘Z")
        save()
    }

    func removeLost() {
        let lost = IndexSet(state.playlist.indices.filter { !isLink(state.playlist[$0]) && !exists(state.playlist[$0]) })
        lost.isEmpty ? (message = L("Все файлы на месте")) : remove(lost)
        ui.refresh()
    }

    /// Переставляет плейлист; `order` перечисляет старые номера.
    private func apply(_ order: [Int]) {
        var new: [Int: Int] = [:]
        for (i, old) in order.enumerated() { new[old] = i }
        current = current.flatMap { new[$0] }
        selected = selected.flatMap { new[$0] }
        marked = IndexSet(marked.compactMap { new[$0] })
        let list = state.playlist
        state.playlist = order.map { list[$0] }
    }

    func rearrange(_ order: [Int]) {
        guard order != Array(order.indices) else { return }
        keepForUndo()
        forgetReady()
        apply(order)
        save()
    }

    enum Sorting { case title, artist, duration, folder, backwards }
    func sort(_ by: Sorting) {
        let all = Array(state.playlist.indices)
        let list = state.playlist
        let less = { (a: String, b: String) in a.localizedStandardCompare(b) == .orderedAscending }
        let same = { (a: String, b: String) in a.localizedStandardCompare(b) == .orderedSame }
        switch by {
        case .backwards: rearrange(all.reversed())
        case .title:
            let t = list.map(state.title)
            rearrange(all.sorted { less(t[$0], t[$1]) })
        case .folder: rearrange(all.sorted { less(list[$0], list[$1]) })
        case .duration:
            let d = list.map(state.duration)
            rearrange(all.sorted { d[$0] == d[$1] ? $0 < $1 : d[$0] < d[$1] })
        case .artist:
            let m = list.map { state.meta[$0] ?? Meta() }
            rearrange(all.sorted { a, b in
                if !same(m[a].artist, m[b].artist) { return less(m[a].artist, m[b].artist) }
                if !same(m[a].album, m[b].album) { return less(m[a].album, m[b].album) }
                return less(list[a], list[b])
            })
        }
    }

    func clear() {
        if state.playlist.isEmpty { return }
        keepForUndo()
        stop()
        (current, selected, marked) = (nil, nil, [])
        state.playlist = []
        queue = []
        message = L("Список очищен. Вернуть: ⌘Z")
        save()
    }

    func forgetHistory() {
        state.positions = [:]
        state.last = nil
        history = []
        message = L("История очищена")
        save()
    }

    // MARK: звук

    func set(volume: Double) {
        muted = nil
        state.volume = min(max(volume, 0), 1)
        engine.volume = state.volume
        web?.volume(state.volume)
        ui.refresh()
    }

    func change(volume by: Double) {
        set(volume: state.volume + by)
        say(L("Громкость \(Int((state.volume * 100).rounded()))%"))
        save()
    }

    var silent: Bool { muted != nil }
    func mute() {
        let before = muted, was = state.volume
        set(volume: before ?? 0)
        if before == nil { muted = max(was, 0.05) }
        say(before == nil ? L("Звук выключен") : L("Громкость \(Int((state.volume * 100).rounded()))%"))
    }

    var speed: Double { engine.speed }
    func set(speed: Double) {
        engine.speed = speed
        web?.speed(speed)
        say(speed == 1 ? L("Обычная скорость") : L("Скорость \(short(speed))×"))
        shown = nil
        ui.refresh()
    }
    func step(speed up: Bool) {
        if let s = up ? speeds.first(where: { $0 > speed }) : speeds.last(where: { $0 < speed }) { set(speed: s) }
    }

    func applyTone() { engine.tone = tone }
    private var tone: Tone {
        let s = state.settings
        let level = s.boost + (state.leveling ? loudness.map(Sonora.leveling) ?? 0 : 0)
        return Tone(equalizer: state.equalizer, level: level, balance: s.balance, mono: s.mono)
    }
    func applyLeveling() { applyTone() }

    func set(track: Int) {
        guard engine.deck != nil, let current, track != engine.track else { return }
        reopen(current, track: track)
    }

    /// Открывает тот же файл заново с того же места.
    private func reopen(_ i: Int, track: Int? = nil) {
        let (at, paused, loop, view) = (position, !engine.playing, ab, (turn, mirror, crop, delay, source))
        start(i, paused: paused, at: at, track: track ?? engine.track, quiet: true)
        ab = loop
        (turn, mirror, crop) = (view.0, view.1, view.2)
    }

    func useDevice() {
        if engine.use(device: state.settings.device) { return }
        complain(L("Не удалось сменить устройство"))
        state.settings.device = nil
        _ = engine.use(device: nil)
    }

    /// Передаёт настройки звуку и декодеру.
    func usePrefs() {
        let s = state.settings, old = Prefs.now
        Prefs.now = Prefs(hardware: s.hardware, deinterlace: s.deinterlace, agent: s.agent.trimmingCharacters(in: .whitespaces),
                          proxy: s.proxy.trimmingCharacters(in: .whitespaces), timeout: s.timeout, soundLanguage: s.soundLanguage, encoding: s.subtitleEncoding)
        let picture = Paint.settings != s.picture
        Paint.settings = s.picture
        applyTone()
        guard shape != nil, let current, engine.deck != nil else { return }
        if old.hardware != s.hardware || old.deinterlace != s.deinterlace {
            reopen(current)
        } else if picture && !engine.playing {
            engine.seek(engine.position)
        }
    }

    // MARK: разное

    func say(_ text: String) {
        if state.settings.osd {
            osd = (text, now())
            ui.video.refresh()
        }
    }

    func pressAB() {
        guard loaded else { return }
        ab = ab.press(position)
        forgetReady()
        ui.refresh()
    }

    func addBookmark() {
        guard let path, loaded, duration > 0 else { return }
        let at = position
        var marks = state.bookmarks[path] ?? []
        if marks.contains(where: { abs($0 - at) < 0.5 }) { return }
        marks.append(at)
        state.bookmarks[path] = marks.sorted()
        message = L("Закладка: \(clock(at))")
        save()
    }

    func removeBookmark(_ t: Double) {
        guard let path else { return }
        state.bookmarks[path]?.removeAll { $0 == t }
        if state.bookmarks[path]?.isEmpty == true { state.bookmarks[path] = nil }
        save()
    }

    func toggleShuffle() {
        state.shuffle.toggle()
        played = Set([path].compactMap { $0 })
        forgetReady()
        save()
    }

    func set(repeat r: Repeat) {
        state.repeat = r
        forgetReady()
        save()
    }
    func nextRepeat() { set(repeat: state.repeat == .off ? .all : state.repeat == .all ? .one : .off) }

    func set(sleep minutes: Int?, afterTrack: Bool = false) {
        if afterTrack { forgetReady() }
        sleep = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        sleepAfterTrack = afterTrack
        ui.refresh()
    }

    func toggleSubtitles() {
        state.subtitles.toggle()
        say(state.subtitles ? (subtitles.isEmpty ? L("Субтитров нет") : L("Субтитры включены")) : L("Субтитры выключены"))
        save()
    }

    func loadSubtitles(_ s: SubtitleSource) {
        guard let path = engine.deck?.media.path else { return }
        subtitleWork.stop()
        subtitleWork = Cancel()
        (source, subtitles) = (s, [])
        let mine = subtitleWork
        work.async { [weak self] in
            let list = readSubtitles(path, s, mine)
            DispatchQueue.main.async {
                guard let self, !mine.on else { return }
                self.subtitles = list
                if case .file = s, list.isEmpty { self.message = L("В этом файле нет субтитров") }
                self.ui.video.refresh()
            }
        }
    }

    func subtitle(at time: Double) -> String? {
        guard state.subtitles else { return nil }
        let t = time - delay
        let now = subtitles.filter { $0.from <= t && t < $0.to }
        return now.isEmpty ? nil : now.map(\.text).joined(separator: "\n")
    }

    func snapshot() {
        guard let shape, let deck = engine.deck, let b = deck.picture(at: position) else {
            if web != nil { message = L("Снимок страницы сервиса сделать нельзя") }
            return
        }
        let folder = state.settings.snapshots.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sonora")
        let title = state.title(deck.media.path).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let base = "\(title.prefix(80)) \(clock(position).replacingOccurrences(of: ":", with: "."))"
        let turns = turn
        work.async { [weak self] in
            let ok = Self.save(b, shape, turns, folder, base)
            DispatchQueue.main.async {
                self?.message = ok ? L("Снимок кадра в папке «\(folder.lastPathComponent)»") : L("Снимок не сохранился, проверьте папку")
                self?.say(ok ? L("Снимок сохранён") : L("Снимок не сохранился"))
            }
        }
    }

    private static func save(_ b: CVPixelBuffer, _ shape: Shape, _ turns: Int, _ folder: URL, _ base: String) -> Bool {
        guard let image = Paint.image(b) else { return false }
        let angle = shape.turn + Double(turns) * 90, size = shape.size
        let side = angle.truncatingRemainder(dividingBy: 180) == 90
        let whole = side ? CGSize(width: size.height, height: size.width) : size
        guard let c = CGContext(data: nil, width: Int(whole.width), height: Int(whole.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        c.translateBy(x: whole.width / 2, y: whole.height / 2)
        c.rotate(by: -angle * .pi / 180)
        c.draw(image, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        guard let out = c.makeImage(), let data = NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:]) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // два снимка одной секунды не затирают друг друга
        var file = folder.appendingPathComponent(base + ".png"), n = 2
        while exists(file.path) {
            file = folder.appendingPathComponent("\(base) \(n).png")
            n += 1
        }
        return (try? data.write(to: file)) != nil
    }

    // MARK: диалоги

    func pickFiles() {
        let d = NSOpenPanel()
        d.allowsMultipleSelection = true
        d.canChooseDirectories = true
        d.message = L("Музыка, видео, папки или плейлисты")
        if d.runModal() == .OK { add(d.urls.map(\.path)) }
    }
    func pickFolder() {
        let d = NSOpenPanel()
        d.canChooseFiles = false
        d.canChooseDirectories = true
        d.allowsMultipleSelection = true
        if d.runModal() == .OK { add(d.urls.map(\.path)) }
    }
    static func pick(_ types: [String]) -> String? {
        let d = NSOpenPanel()
        d.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        return d.runModal() == .OK ? d.url?.path : nil
    }
    /// Несколько файлов сразу, а если можно, то и папки.
    static func pickMany(_ types: [UTType], folders: Bool) -> [String] {
        let d = NSOpenPanel()
        if !types.isEmpty { d.allowedContentTypes = types }
        d.canChooseFiles = !folders
        d.allowsMultipleSelection = true
        d.canChooseDirectories = folders
        return d.runModal() == .OK ? d.urls.map(\.path) : []
    }
    func openList() { if let f = Self.pick(["m3u", "m3u8", "pls"]) { add([f]) } }
    func pickSubtitles() {
        guard engine.deck != nil, shape != nil else { return message = L("Сначала откройте видео") }
        if let f = Self.pick(subtitleTypes) {
            state.subtitles = true
            loadSubtitles(.file(f))
        }
    }
    func saveList() {
        let d = NSSavePanel()
        d.nameFieldStringValue = L("Плейлист.m3u8")
        guard d.runModal() == .OK, let url = d.url else { return }
        let text = writeList(state.playlist.map { ($0, state.title($0), state.duration($0)) })
        message = (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil ? L("Плейлист сохранён") : L("Не удалось сохранить плейлист")
        ui.refresh()
    }

    // MARK: ход времени

    private var shown: String?
    private var asked = 0.0

    /// Двигает всё, что идёт само. Зовётся часто, пока играет, и редко, когда тихо.
    func tick() {
        if engine.movedOn() {
            let next = ready?.path ?? engine.path
            ready = nil
            message = ""
            if let i = index(next) {
                nowCurrent(i, next)
                opened(next)
            }
            save()
        }
        prepareNext()
        if let to = ab.jump(position) { seek(to) }
        if let web, now() - asked > 0.33 {
            asked = now()
            web.refresh { [weak self] in self?.pageChanged() }
        }
        if engine.finished || web?.status.ended == true { ended() }
        if let sleep, sleep <= Date() {
            self.sleep = nil
            if playing { toggle() }
            set(calm: false)
            message = L("Таймер сна: пауза")
        }
        // сообщения не висят вечно; ошибка остаётся, пока ничего не играет
        if !message.isEmpty && now() - since > 6 && (playing || !stuck) && opening == nil { message = "" }
        if let o = osd, now() - o.since > 1.3 { osd = nil; ui.video.refresh() }
        controlCenter()
        keepAwake()
    }

    var radio: String { live ? engine.deck?.radio ?? "" : "" }

    private func ended() {
        if case .range(let a, _) = ab {
            // конец отрезка совпал с концом файла
            engine.seek(a)
            return
        }
        if engine.deck?.failed == true && isLink(path ?? "") {
            stop()
            message = L("Связь прервалась")
        } else if sleepAfterTrack {
            sleepAfterTrack = false
            stop()
            set(calm: false)
            message = L("Таймер сна: пауза")
        } else if !state.settings.autoNext && state.repeat != .one {
            stop()
        } else {
            next(manual: false)
        }
    }

    private func pageChanged() {
        guard let web, let path else { return }
        let s = web.status
        duration = s.duration
        if s.playing && s.known && message != "" && !stuck { message = "" }
        if duration > 0 && state.meta[path] == nil { state.meta[path] = Meta(duration: duration) }
        if !s.title.isEmpty && state.titles[path] != s.title {
            state.titles[path] = s.title
            save()
        }
        if s.error == -1 {
            message = L("Сервис не отвечает, проверьте интернет")
        } else if [101, 150, 152, 153].contains(s.error) {
            // автор не разрешил показ вне сайта: открываем сам сайт
            showWeb(path, asPage: true)
        } else if s.error != 0 {
            message = L("Видео недоступно")
        }
        ui.refresh()
    }

    /// Пункт управления, клавиши музыки, наушники.
    private func controlCenter() {
        let key = path.flatMap { loaded ? "\(state.title($0))|\(playing)|\(speed)|\(Int(duration))|\(cover != nil)" : nil }
        if key == shown { return }
        shown = key
        MediaKeys.show(key == nil ? nil : (state.title(path!), state.meta[path!]?.artist ?? "", duration, position, playing ? speed : 0, cover))
    }

    /// Пока идёт видео, экран не гаснет.
    private func keepAwake() {
        let want = (playing && hasPicture && ui.video.visible) || ui.visual.keepsScreen
        if want && awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: L("Идёт видео"))
        } else if !want, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }

    /// Обновляет столбики спектра.
    func measure() {
        let dt = Float(min(now() - metered, 0.1))
        metered = now()
        let on = playing && web == nil
        meter.update(on ? analyze(engine.tap.samples(at: engine.position)) : nil, dt)
    }

    func command(_ c: MediaKeys.Command) {
        if case .toggle = c {} else if !state.settings.mediaKeys { return }
        switch c {
        case .toggle: toggle()
        case .play: if !playing { toggle() }
        case .pause: if playing { toggle() }
        case .next: next(manual: true)
        case .previous: previous()
        case .seek(let t): seek(t)
        }
    }

    /// Клавиши, которые можно переназначить.
    func act(_ a: Action, shift: Bool) {
        let s = state.settings, step = s.step * (shift ? 6 : 1)
        switch a {
        case .toggle: toggle()
        case .next: next(manual: true)
        case .previous: previous()
        case .back: jump(by: -step)
        case .forward: jump(by: step)
        case .louder: change(volume: s.volumeStep)
        case .quieter: change(volume: -s.volumeStep)
        case .mute: mute()
        case .faster: self.step(speed: true)
        case .slower: self.step(speed: false)
        case .full: ui.toggleFull()
        case .subtitles: toggleSubtitles()
        case .visual: ui.visual.toggle(ambient: ui.visual.ambient)
        case .tips: ui.tips.toggle()
        }
    }

    // MARK: общие меню

    func speedItems() -> [NSMenuItem] {
        speeds.map { s in Item(s == 1 ? L("Обычная") : "\(short(s))×", on: s == speed) { [self] in set(speed: s) } }
    }

    func videoItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = [group(L("Скорость"), speedItems())]
        if web == nil {
            if sounds.count > 1 {
                out.append(group(L("Звуковая дорожка"), sounds.enumerated().map { i, n in Item(n, on: i == engine.track) { [self] in set(track: i) } }))
            }
            let on = state.subtitles
            var subs: [NSMenuItem] = [
                Item(L("Выключены"), on: !on) { [self] in state.subtitles = false; save() },
                Item(L("Автоматически"), on: on && source == .auto) { [self] in state.subtitles = true; loadSubtitles(.auto) },
            ]
            subs += inner.enumerated().map { i, n in Item(n, on: on && source == .track(i)) { [self] in state.subtitles = true; loadSubtitles(.track(i)) } }
            subs.append(Item(L("Загрузить из файла…")) { [self] in pickSubtitles() })
            subs.append(.separator())
            subs.append(Item(L("Сдвиг: \(String(format: "%+.1f", delay)) с"), enabled: false) {})
            subs.append(Item(L("Раньше на 0,5 с")) { [self] in delay -= 0.5; ui.video.refresh() })
            subs.append(Item(L("Позже на 0,5 с")) { [self] in delay += 0.5; ui.video.refresh() })
            if delay != 0 { subs.append(Item(L("Без сдвига")) { [self] in delay = 0; ui.video.refresh() }) }
            out.append(group(L("Субтитры"), subs))
            out.append(group(L("Пропорции"), [(L("Как в файле"), nil), ("16:9", 16 / 9.0), ("4:3", 4 / 3.0), ("2.35:1", 2.35)].map { n, v in
                Item(n, on: aspect == v) { [self] in aspect = v; ui.video.reshape() }
            }))
            var look: [NSMenuItem] = [
                Item(L("Повернуть вправо")) { [self] in turn = (turn + 1) % 4; ui.video.reshape() },
                Item(L("Отразить"), on: mirror) { [self] in mirror.toggle(); ui.video.reshape() },
                .separator(),
            ]
            look += [(1.0, L("Обычный размер")), (1.15, L("Крупнее на 15%")), (1.33, L("Крупнее на треть"))].map { v, n in
                Item(n, on: crop == v) { [self] in crop = v; ui.video.reshape() }
            }
            out.append(group(L("Поворот и размер"), look))
            out.append(Item(L("Снимок кадра")) { [self] in snapshot() })
        } else if let path {
            out.append(Item(L("Открыть в браузере")) { if let u = URL(string: path) { NSWorkspace.shared.open(u) } })
            out.append(Item(L("Загрузить заново")) { [self] in if let current { play(current) } })
        }
        out.append(Item(L("Держать поверх окон"), on: state.onTop) { [self] in togglePin() })
        return out
    }

    func togglePin() {
        state.onTop.toggle()
        ui.levels()
        save()
    }

    var calming: Bool { engine.calming }
    func set(calm on: Bool) {
        if !on && !calming { return }
        engine.calm(on ? state.calm : nil)
        ui.calm.refresh()
        ui.visual.refresh()
        save()
    }

    func set(spectrum s: Spectrum) {
        state.settings.spectrum = s
        message = s == .off ? L("Спектр убран. Вернуть: кнопка «…», «Показать спектр»") : ""
        ui.applySettings()
    }

    func spectrumItems() -> [NSMenuItem] {
        let forms = Spectrum.allCases.filter { $0 != .off }
        return forms.map { f in Item(f.name, on: state.settings.spectrum == f) { [self] in set(spectrum: f) } }
            + [.separator(), Item(L("Убрать спектр")) { [self] in set(spectrum: .off) }]
    }

    func moreItems(all: Bool) -> [NSMenuItem] {
        let begun = if case .start = ab { true } else { false }
        var out = [
            group(L("Скорость"), speedItems()),
            Item(ab == .off ? L("Начало отрезка A-B") : begun ? L("Конец отрезка A-B") : L("Убрать отрезок A-B"), enabled: loaded && duration > 0) { [self] in pressAB() },
            Item(L("Поставить закладку"), enabled: loaded && duration > 0) { [self] in addBookmark() },
            NSMenuItem.separator(),
        ]
        // на минималистическом виде спектра нет
        if state.settings.kind != .minimal {
            out += state.settings.spectrum == .off ? [Item(L("Показать спектр")) { [self] in set(spectrum: .blocks) }] : [group(L("Спектр"), spectrumItems())]
        }
        // этого нет на самом плеере
        if all {
            out += [
                Item(L("Перемешать"), on: state.shuffle) { [self] in toggleShuffle() },
                group(L("Повтор"), [(Repeat.off, L("Выключен")), (.all, L("Весь список")), (.one, L("Один трек"))].map { r, n in Item(n, on: state.repeat == r) { [self] in set(repeat: r) } }),
                Item(L("Стоп"), enabled: loaded) { [self] in stop() },
                .separator(),
            ]
        }
        var timer = [Item(L("Выключен"), on: sleep == nil && !sleepAfterTrack) { [self] in set(sleep: nil) }]
        timer += [15, 30, 45, 60, 90].map { (m: Int) in Item(L("Через \(m) минут")) { [self] in set(sleep: m) } }
        timer.append(Item(L("После этого трека"), on: sleepAfterTrack) { [self] in set(sleep: nil, afterTrack: true) })
        let left = sleep.map { L(", осталось \(clock($0.timeIntervalSinceNow))") } ?? ""
        out += [
            group(L("Таймер сна\(left)"), timer),
            Item(L("Фоновые звуки…"), on: calming) { [self] in ui.calm.show() },
            Item(L("Одинаковая громкость"), on: state.leveling, hint: L("Тихие треки станут громче, громкие тише")) { [self] in state.leveling.toggle(); applyLeveling(); save() },
            Item(L("Поверх других окон"), on: state.onTop) { [self] in togglePin() },
            .separator(),
            Item(L("Настройки…")) { [self] in ui.settings.show() },
            Item(L("Подсказки и клавиши")) { [self] in ui.tips.show() },
        ]
        return out
    }
}
