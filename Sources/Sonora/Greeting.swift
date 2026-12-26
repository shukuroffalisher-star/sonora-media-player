import AVFoundation
import AppKit

/// Приветствие при входе в Ambient mode: что это такое и с чего начать.
final class GreetingView: Canvas {
    unowned let player: Player
    var done: (() -> Void)?
    private let voice = Voiceover()

    init(_ p: Player) {
        player = p
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    func begin() {
        let a = CABasicAnimation(keyPath: "opacity")
        (a.fromValue, a.toValue, a.duration) = (0, 1, 1.6)
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(a, forKey: "come")
        // выплывает снизу
        let up = CABasicAnimation(keyPath: "transform.translation.y")
        (up.fromValue, up.toValue, up.duration) = (-46, 0, 1.8)
        up.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(up, forKey: "up")
        needsDisplay = true
        if player.state.settings.greetingVoice && player.state.volume > 0 { voice.speak(player.engine, player.state.volume) }
    }
    func end() { voice.stop(player.engine) }

    static func hello(_ hour: Int) -> String {
        switch hour {
        case 5..<12: L("Доброе утро")
        case 12..<18: L("Добрый день")
        case 18..<23: L("Добрый вечер")
        default: L("Доброй ночи")
        }
    }

    override func paint(_ p: Painter) {
        let w = bounds.width, wide = min(w - 48, 560), x = (w - wide) / 2
        let white = NSColor(white: 1, alpha: 0.95), soft = NSColor(white: 1, alpha: 0.68)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 3
        let lines: [(String, NSFont, NSColor, CGFloat)] = [
            (Self.hello(Calendar.current.component(.hour, from: Date())), .systemFont(ofSize: 34, weight: .thin), white, 10),
            (L("Это Ambient mode"), .systemFont(ofSize: 15, weight: .medium), white, 14),
            (L("Место, где можно расслабиться или целиком уйти в свою задачу. Для работы, медитации, отдыха и сна."), .systemFont(ofSize: 13.5), soft, 20),
            (L("1. Выберите картину: видео, фотографии или заставку Apple\n2. Включите свою музыку или фоновые звуки, их можно смешивать\n3. Разверните на весь экран и ни о чём не думайте"), .systemFont(ofSize: 13), white, 24),
        ]
        func attributes(_ f: NSFont, _ c: NSColor) -> [NSAttributedString.Key: Any] { [.font: f, .foregroundColor: c, .paragraphStyle: style] }
        let heights = lines.map { ceil(($0.0 as NSString).boundingRect(with: NSSize(width: wide, height: 1000), options: .usesLineFragmentOrigin, attributes: attributes($0.1, $0.2)).height) }
        let all = heights.reduce(0, +) + lines.reduce(0) { $0 + $1.3 } + 26
        var y = max((bounds.height - all) / 2, 38)
        p.fill(bounds, 0, NSColor(white: 0, alpha: 0.35))
        let card = CGRect(x: x - 34, y: y - 30, width: wide + 68, height: all + 60).intersection(bounds.insetBy(dx: 8, dy: 8))
        p.fill(card, 22, NSColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 0.9))
        p.outline(card, 22, NSColor(white: 1, alpha: 0.14), 1)
        for (line, h) in zip(lines, heights) {
            (line.0 as NSString).draw(with: CGRect(x: x, y: y, width: wide, height: h), options: .usesLineFragmentOrigin, attributes: attributes(line.1, line.2))
            y += h + line.3
        }
        let buttons: [(String, String, Bool, () -> Void)] = [
            (L("Начать"), L("Можно и клавишей Enter"), true, { [unowned self] in done?() }),
            (L("Выбрать картину"), L("Видео, фотографии, заставки Apple и своё видео"), false, { [unowned self] in
                done?()
                if !player.ui.visual.picking { player.ui.visual.toggleGallery() }
            }),
            (L("Фоновые звуки"), L("Дождь, прибой, космос и тихая музыка: 25 звуков (⌘6)"), false, { [unowned self] in
                done?()
                player.ui.calm.show()
            }),
            (L("Больше не показывать"), L("Вернуть можно в настройках, раздел «Ambient mode»"), false, { [unowned self] in
                player.state.settings.greeting = false
                player.save()
                done?()
            }),
        ]
        let sizes = buttons.map { ($0.0 as NSString).size(withAttributes: [.font: p.bold(11)]).width + 16 }
        var bx = (w - sizes.reduce(0, +) - 8 * CGFloat(buttons.count - 1)) / 2
        for (b, s) in zip(buttons, sizes) {
            pill(p, right: P(bx + s, y + 13), nil, b.0, b.1, lit: b.2, height: 26, b.3)
            bx += s + 8
        }
    }
}

/// Голос приветствия: системный английский голос, ниже и медленнее обычного, в большом зале.
final class Voiceover {
    private let speaker = AVSpeechSynthesizer()
    private var ticket = 0

    static func words(_ hour: Int) -> [(text: String, pause: Double)] {
        let hello = switch hour {
        case 5..<12: "Good morning."
        case 12..<18: "Good afternoon."
        default: "Good evening."
        }
        return [
            (hello, 1.4),
            ("This is Ambient Mode, in Sonora Media Player.", 1.5),
            ("For the next few hours, you will be here, with us.", 1.5),
            ("Relax.", 1.0), ("Breathe slowly.", 1.2),
            ("Tune in, to your work. To meditation. To a quiet evening. Or to sleep.", 1.5),
            ("Let everything else, wait outside.", 1.4),
            ("And enjoy.", 0),
        ]
    }
    /// Самый живой из женских английских голосов, что есть на этом Mac.
    static func pick() -> AVSpeechSynthesisVoice? {
        let liked = ["Ava", "Zoe", "Serena", "Allison", "Samantha", "Moira", "Karen", "Tessa"]
        let all = AVSpeechSynthesisVoice.speechVoices().filter { v in v.language.hasPrefix("en") && liked.contains { v.name.hasPrefix($0) } }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int { v.quality.rawValue * 100 - (liked.firstIndex { v.name.hasPrefix($0) } ?? 99) }
        return all.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    func speak(_ engine: Engine, _ volume: Double) {
        ticket += 1
        let mine = ticket
        engine.hall(volume)
        next(Self.words(Calendar.current.component(.hour, from: Date()))[...], Self.pick(), mine, engine)
    }
    func stop(_ engine: Engine) {
        ticket += 1
        speaker.stopSpeaking(at: .immediate)
        engine.leaveHall(after: 0)
    }

    private func next(_ left: ArraySlice<(text: String, pause: Double)>, _ voice: AVSpeechSynthesisVoice?, _ mine: Int, _ engine: Engine) {
        guard mine == ticket else { return }
        guard let line = left.first else { return engine.leaveHall(after: 7) }
        let u = AVSpeechUtterance(string: line.text)
        u.voice = voice
        u.rate = 0.4
        u.pitchMultiplier = 0.82
        var ended = false
        speaker.write(u) { [weak self, weak engine] b in
            // пустой кусок значит конец фразы
            let sound = (b as? AVAudioPCMBuffer).flatMap { $0.frameLength > 0 ? Self.float($0) : nil }
            DispatchQueue.main.async {
                guard let self, let engine, mine == self.ticket, !ended else { return }
                if let sound { return engine.say(sound) }
                ended = true
                engine.say(pause: line.pause)
                self.next(left.dropFirst(), voice, mine, engine)
            }
        }
    }
    private static func float(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: b.format.sampleRate, channels: 1), let c = AVAudioConverter(from: b.format, to: f),
              let out = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: b.frameLength) else { return nil }
        return (try? c.convert(to: out, from: b)) == nil ? nil : out
    }
}

/// Один раз после установки: чем Sonora отличается от других плееров.
final class WelcomeWindow: SideWindow {
    private let root = Flipped()
    init(_ player: Player) {
        super.init(player, L("Знакомство"), NSSize(width: 520, height: 560), least: NSSize(width: 420, height: 320))
        window.contentView = root
    }
    override func restyle() {
        super.restyle()
        if !root.subviews.isEmpty { build() }
    }
    override func show() {
        build()
        super.show()
    }
    private func build() {
        root.subviews.forEach { $0.removeFromSuperview() }
        let l = look, p = Page(l, spacing: 7)
        func section(_ name: String, _ lines: [String]) {
            p.space(18)
            p.wide(Page.label(name, .systemFont(ofSize: 14, weight: .semibold), l.accent))
            for t in lines { p.wide(Page.label(t, .systemFont(ofSize: 13), l.text)) }
        }
        p.title(L("Добро пожаловать в Sonora"), 22)
        p.wide(Page.label(L("Это обычный плеер, в котором есть ещё и тихое место."), .systemFont(ofSize: 13), l.dim))
        section(L("Всё, что умеют другие плееры"), [
            L("Музыка и видео почти любых форматов: файлы, папки, плейлисты."),
            L("Интернет: YouTube, радио и прямые ссылки."),
            L("Эквалайзер, субтитры, скорость, закладки, визуализация."),
        ])
        section(L("И особый Ambient mode"), [
            L("На экране остаётся одна спокойная картина: Земля с орбиты, туманности, ночное небо, вода, огонь. Это настоящая съёмка."),
            L("Слушайте под неё свои альбомы или фоновые звуки: дождь, прибой, глубокий космос, хор, мягкий шум. Их двадцать пять, и каждый настраивается."),
            L("Звуки рождаются прямо на вашем Mac и не ходят по кругу, поэтому слуху не за что зацепиться. Так проще сосредоточиться, отдохнуть или уснуть."),
        ])
        p.space(20)
        p.add(NSStackView(views: [
            Push.make(L("Начать"), primary: true) { [unowned self] in hide() },
            Push.make(L("Открыть Ambient mode")) { [unowned self] in
                hide()
                player.ui.visual.show(ambient: true)
            },
            Push.make(L("Подсказки и клавиши")) { [unowned self] in
                hide()
                player.ui.tips.show()
            },
        ]))
        let v = scrolling(p, insets: NSEdgeInsets(top: 10, left: 28, bottom: 22, right: 28))
        v.frame = NSRect(x: 0, y: 34, width: root.bounds.width, height: root.bounds.height - 34)
        v.autoresizingMask = [.width, .height]
        root.addSubview(v)
    }
}
