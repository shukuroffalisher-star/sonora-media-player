import AppKit

final class App: NSObject, NSApplicationDelegate {
    private lazy var player = Player()
    private var ui: Windows { player.ui }
    private var started = false
    private var files: [String] = []

    func applicationWillFinishLaunching(_ n: Notification) {
        UserDefaults.standard.register(defaults: ["NSDisabledDictationMenuItem": true, "NSDisabledCharacterPaletteMenuItem": true])
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = mainMenu()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        ui.start()
        started = true
        player.begin(opening: files + CommandLine.arguments.dropFirst().filter { $0.hasPrefix("/") && exists($0) })
        files = []
        MediaKeys.listen { [unowned self] in player.command($0) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [unowned self] e in ui.key(e) ? nil : e }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Файлы из Finder; первый приходит ещё до появления окна.
    func application(_ a: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        if !started { return files += paths }
        if !paths.isEmpty { player.open(paths) }
        for u in urls where !u.isFileURL { player.addLinks(u.absoluteString) }
    }

    func applicationDidBecomeActive(_ n: Notification) {
        guard started else { return }
        ui.raise()
        // в папку с фотографиями или к заставкам Apple могли что-то добавить
        if ui.visual.open { ui.visual.rescan() }
    }
    func applicationWillTerminate(_ n: Notification) { player.quit() }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if ui.main.isMiniaturized { ui.main.deminiaturize(nil) }
        ui.main.makeKeyAndOrderFront(nil)
        return false
    }
    func applicationDockMenu(_ a: NSApplication) -> NSMenu? {
        popup([Item(player.playing ? L("Пауза") : L("Играть")) { [unowned self] in player.toggle() },
              Item(L("Следующий")) { [unowned self] in player.next(manual: true) },
              Item(L("Предыдущий")) { [unowned self] in player.previous() }])
    }

    // MARK: меню вверху экрана

    /// Правка в текстовых полях и на страницах, а где текста нет, своё действие.
    private func edit(_ s: String, _ own: (() -> Void)? = nil) {
        let r = NSApp.keyWindow?.firstResponder
        let ours = NSApp.keyWindow is Window && !(r is NSText) && !(player.web.map { w in (r as? NSView)?.isDescendant(of: w.view) == true } ?? false)
        if ours { own?() } else { NSApp.sendAction(Selector(s), to: nil, from: nil) }
    }
    private func undo() {
        if let t = NSApp.keyWindow?.firstResponder as? NSText { t.undoManager?.undo() } else { player.undo() }
    }

    private func mainMenu() -> NSMenu {
        func plain(_ title: String, _ s: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: s, keyEquivalent: key)
            i.keyEquivalentModifierMask = flags
            return i
        }
        let line = { NSMenuItem.separator() }
        let bigger = Item(L("Крупнее"), "=") { [unowned self] in ui.step(zoom: true) }
        bigger.isHidden = true
        bigger.allowsKeyEquivalentWhenHidden = true
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!), left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        return popup([
            group("Sonora Media Player", [
                Item(L("О программе Sonora Media Player")) { [unowned self] in ui.about.show() },
                Item(L("Настройки…"), ",") { [unowned self] in ui.settings.show() },
                Item(L("Проверить обновления…")) { [unowned self] in
                    player.updater.check()
                    ui.settings.show(page: SettingsWindow.pages.count - 1)
                },
                line(),
                plain(L("Скрыть Sonora"), #selector(NSApplication.hide(_:)), "h"),
                plain(L("Скрыть остальные"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                plain(L("Показать все"), #selector(NSApplication.unhideAllApplications(_:))),
                line(),
                plain(L("Завершить Sonora"), #selector(NSApplication.terminate(_:)), "q"),
            ]),
            group(L("Файл"), [
                Item(L("Открыть файлы…"), "o") { [unowned self] in player.pickFiles() },
                Item(L("Открыть папку…"), "o", [.command, .shift]) { [unowned self] in player.pickFolder() },
                Item(L("Открыть ссылку…"), "u") { [unowned self] in ui.list.askLink() },
                line(),
                Item(L("Открыть плейлист…")) { [unowned self] in player.openList() },
                Item(L("Сохранить плейлист…"), "s") { [unowned self] in player.saveList() },
                line(),
                Item(L("Закрыть окно"), "w") { NSApp.keyWindow?.performClose(nil) },
            ]),
            group(L("Правка"), [
                Item(L("Отменить"), "z") { [unowned self] in undo() },
                line(),
                Item(L("Вырезать"), "x") { [unowned self] in edit("cut:") },
                Item(L("Скопировать"), "c") { [unowned self] in edit("copy:") { [unowned self] in copyLink() } },
                Item(L("Вставить"), "v") { [unowned self] in edit("paste:") { [unowned self] in paste() } },
                Item(L("Выбрать все"), "a") { [unowned self] in edit("selectAll:") { [unowned self] in
                    player.marked = IndexSet(ui.list.showing)
                    ui.refresh()
                } },
                line(),
                Item(L("Найти в плейлисте"), "f") { [unowned self] in ui.list.find() },
            ]),
            group(L("Воспроизведение"), [
                Item(L("Играть или пауза"), "p") { [unowned self] in player.toggle() },
                Item(L("Следующий"), right) { [unowned self] in player.next(manual: true) },
                Item(L("Предыдущий"), left) { [unowned self] in player.previous() },
                Item(L("Стоп"), ".") { [unowned self] in player.stop() },
                line(),
                Item(L("Быстрее"), "]") { [unowned self] in player.step(speed: true) },
                Item(L("Медленнее"), "[") { [unowned self] in player.step(speed: false) },
                Item(L("Обычная скорость"), "0") { [unowned self] in player.set(speed: 1) },
                line(),
                Item(L("Перемешать")) { [unowned self] in player.toggleShuffle() },
                Item(L("Повтор")) { [unowned self] in player.nextRepeat() },
                Item(L("Выключить или включить звук")) { [unowned self] in player.mute() },
            ]),
            group(L("Видео"), [
                Item(L("На весь экран"), "f", [.command, .control]) { [unowned self] in
                    NSApp.keyWindow === ui.visual.window ? ui.visual.toggleFull() : ui.toggleFull()
                },
                Item(L("Показать или скрыть субтитры")) { [unowned self] in player.toggleSubtitles() },
                Item(L("Загрузить субтитры…")) { [unowned self] in player.pickSubtitles() },
                Item(L("Снимок кадра"), "s", [.command, .shift]) { [unowned self] in player.snapshot() },
            ]),
            group(L("Окно"), [
                Item(L("Плейлист"), "1") { [unowned self] in ui.list.toggle() },
                Item(L("Эквалайзер"), "2") { [unowned self] in ui.equalizer.toggle() },
                Item(L("Видео"), "3") { [unowned self] in ui.video.toggle() },
                Item(L("Визуализация"), "4") { [unowned self] in ui.visual.toggle(ambient: false) },
                Item("Ambient mode", "5") { [unowned self] in ui.visual.toggle(ambient: true) },
                Item(L("Фоновые звуки"), "6") { [unowned self] in ui.calm.toggle() },
                line(),
                Item(L("Крупнее"), "+") { [unowned self] in ui.step(zoom: true) },
                bigger,
                Item(L("Мельче"), "-") { [unowned self] in ui.step(zoom: false) },
                Item(L("Поверх других окон"), "t") { [unowned self] in player.togglePin() },
                Item(L("Свернуть"), "m") { [unowned self] in ui.main.miniaturize(nil) },
            ]),
            group(L("Справка"), [Item(L("Знакомство с Sonora")) { [unowned self] in ui.welcome.show() }, Item(L("Подсказки и клавиши")) { [unowned self] in ui.tips.show() }]),
        ])
    }

    /// Вставляет скопированные файлы или ссылки.
    private func paste() {
        let b = NSPasteboard.general
        if let f = b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !f.isEmpty { return player.add(f.map(\.path)) }
        if !player.addLinks(b.string(forType: .string) ?? "") {
            player.message = L("В буфере нет ссылки")
            ui.refresh()
        }
    }
    private func copyLink() {
        let list = player.marked.filter { player.state.playlist.indices.contains($0) }.map { player.state.playlist[$0] }
        if list.isEmpty { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(list.joined(separator: "\n"), forType: .string)
    }
}
