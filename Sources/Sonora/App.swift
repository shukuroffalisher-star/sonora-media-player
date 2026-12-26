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

    func applicationDidBecomeActive(_ n: Notification) { if started { ui.raise() } }
    func applicationWillTerminate(_ n: Notification) { player.quit() }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if ui.main.isMiniaturized { ui.main.deminiaturize(nil) }
        ui.main.makeKeyAndOrderFront(nil)
        return false
    }
    func applicationDockMenu(_ a: NSApplication) -> NSMenu? {
        popup([Item(player.playing ? "Пауза" : "Играть") { [unowned self] in player.toggle() },
              Item("Следующий") { [unowned self] in player.next(manual: true) },
              Item("Предыдущий") { [unowned self] in player.previous() }])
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
        let bigger = Item("Крупнее", "=") { [unowned self] in ui.step(zoom: true) }
        bigger.isHidden = true
        bigger.allowsKeyEquivalentWhenHidden = true
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!), left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        return popup([
            group("Sonora Media Player", [
                Item("О программе Sonora Media Player") { [unowned self] in ui.about.show() },
                Item("Настройки…", ",") { [unowned self] in ui.settings.show() },
                Item("Проверить обновления…") { [unowned self] in
                    player.updater.check()
                    ui.settings.show(page: SettingsWindow.pages.count - 1)
                },
                line(),
                plain("Скрыть Sonora", #selector(NSApplication.hide(_:)), "h"),
                plain("Скрыть остальные", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                plain("Показать все", #selector(NSApplication.unhideAllApplications(_:))),
                line(),
                plain("Завершить Sonora", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            group("Файл", [
                Item("Открыть файлы…", "o") { [unowned self] in player.pickFiles() },
                Item("Открыть папку…", "o", [.command, .shift]) { [unowned self] in player.pickFolder() },
                Item("Открыть ссылку…", "u") { [unowned self] in ui.list.askLink() },
                line(),
                Item("Открыть плейлист…") { [unowned self] in player.openList() },
                Item("Сохранить плейлист…", "s") { [unowned self] in player.saveList() },
                line(),
                Item("Закрыть окно", "w") { NSApp.keyWindow?.performClose(nil) },
            ]),
            group("Правка", [
                Item("Отменить", "z") { [unowned self] in undo() },
                line(),
                Item("Вырезать", "x") { [unowned self] in edit("cut:") },
                Item("Скопировать", "c") { [unowned self] in edit("copy:") { [unowned self] in copyLink() } },
                Item("Вставить", "v") { [unowned self] in edit("paste:") { [unowned self] in paste() } },
                Item("Выбрать все", "a") { [unowned self] in edit("selectAll:") { [unowned self] in
                    player.marked = IndexSet(ui.list.showing)
                    ui.refresh()
                } },
                line(),
                Item("Найти в плейлисте", "f") { [unowned self] in ui.list.find() },
            ]),
            group("Воспроизведение", [
                Item("Играть или пауза", "p") { [unowned self] in player.toggle() },
                Item("Следующий", right) { [unowned self] in player.next(manual: true) },
                Item("Предыдущий", left) { [unowned self] in player.previous() },
                Item("Стоп", ".") { [unowned self] in player.stop() },
                line(),
                Item("Быстрее", "]") { [unowned self] in player.step(speed: true) },
                Item("Медленнее", "[") { [unowned self] in player.step(speed: false) },
                Item("Обычная скорость", "0") { [unowned self] in player.set(speed: 1) },
                line(),
                Item("Перемешать") { [unowned self] in player.toggleShuffle() },
                Item("Повтор") { [unowned self] in player.nextRepeat() },
                Item("Выключить или включить звук") { [unowned self] in player.mute() },
            ]),
            group("Видео", [
                Item("На весь экран", "f", [.command, .control]) { [unowned self] in
                    NSApp.keyWindow === ui.visual.window ? ui.visual.toggleFull() : ui.toggleFull()
                },
                Item("Показать или скрыть субтитры") { [unowned self] in player.toggleSubtitles() },
                Item("Загрузить субтитры…") { [unowned self] in player.pickSubtitles() },
                Item("Снимок кадра", "s", [.command, .shift]) { [unowned self] in player.snapshot() },
            ]),
            group("Окно", [
                Item("Плейлист", "1") { [unowned self] in ui.list.toggle() },
                Item("Эквалайзер", "2") { [unowned self] in ui.equalizer.toggle() },
                Item("Видео", "3") { [unowned self] in ui.video.toggle() },
                Item("Визуализация", "4") { [unowned self] in ui.visual.toggle(ambient: false) },
                Item("Ambient mode", "5") { [unowned self] in ui.visual.toggle(ambient: true) },
                Item("Фоновые звуки", "6") { [unowned self] in ui.calm.toggle() },
                line(),
                Item("Крупнее", "+") { [unowned self] in ui.step(zoom: true) },
                bigger,
                Item("Мельче", "-") { [unowned self] in ui.step(zoom: false) },
                Item("Поверх других окон", "t") { [unowned self] in player.togglePin() },
                Item("Свернуть", "m") { [unowned self] in ui.main.miniaturize(nil) },
            ]),
            group("Справка", [Item("Подсказки и клавиши") { [unowned self] in ui.tips.show() }]),
        ])
    }

    /// Вставляет скопированные файлы или ссылки.
    private func paste() {
        let b = NSPasteboard.general
        if let f = b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !f.isEmpty { return player.add(f.map(\.path)) }
        if !player.addLinks(b.string(forType: .string) ?? "") {
            player.message = "В буфере нет ссылки"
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
