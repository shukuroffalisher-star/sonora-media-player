import AppKit

/// Цвета выбранного вида.
struct Look: Equatable {
    var kind = Kind.classic
    var light = false
    var body = rgb(0x1b1d21), display = rgb(0x101114), raised = rgb(0x2a2d33), hover = rgb(0x363a42), edge = rgb(0x33363d)
    var text = rgb(0xf1efea), dim = rgb(0x9b9da3), idle = rgb(0x4a4d55)
    var accent = rgb(0xff8a3d)
    /// Второй цвет для переходов.
    var second = rgb(0xff8a3d)
    var onAccent = rgb(0x101114)
    var spectrum = Spectrum.blocks
    var rainbow = true
    var peaks = true

    /// Цвета вида, как он выглядит сам по себе.
    static func sample(_ kind: Kind, light: Bool) -> Look {
        var l = Look(kind: kind, light: light)
        func set(_ c: [Int]) {
            (l.body, l.display, l.raised, l.hover, l.edge) = (rgb(c[0]), rgb(c[1]), rgb(c[2]), rgb(c[3]), rgb(c[4]))
            (l.text, l.dim, l.idle, l.accent, l.second, l.onAccent) = (rgb(c[5]), rgb(c[6]), rgb(c[7]), rgb(c[8]), rgb(c[9]), rgb(c[10]))
        }
        switch (kind, light) {
        case (.classic, false): break
        case (.classic, true): set([0xe9e7e2, 0xf8f7f4, 0xd9d6cf, 0xcbc7be, 0xcfccc4, 0x23242a, 0x666870, 0xb3b0a8, 0xe2621a, 0xe2621a, 0xffffff])
        case (.future, false): set([0x080a1c, 0x0c1030, 0x151a42, 0x212a66, 0x2a3580, 0xe9f6ff, 0x8d9bd0, 0x39457f, 0x29e6ff, 0xff3dc8, 0x080a1c])
        case (.future, true): set([0xe6ecfb, 0xf5f8ff, 0xd3ddf6, 0xbfcdf0, 0xaebfe8, 0x141a3c, 0x55618f, 0xa7b4d9, 0x0084c7, 0xd0219c, 0xffffff])
        case (.minimal, false): set([0x202022, 0x161617, 0x2f2f32, 0x3c3c40, 0x38383b, 0xf5f5f7, 0x98989d, 0x505054, 0xf5f5f7, 0xf5f5f7, 0x161617])
        case (.minimal, true): set([0xf6f6f7, 0xffffff, 0xe5e5e8, 0xd8d8dc, 0xdcdce0, 0x1d1d1f, 0x6e6e73, 0xc2c2c7, 0x1d1d1f, 0x1d1d1f, 0xffffff])
        }
        return l
    }

    init(kind: Kind = .classic, light: Bool = false) { (self.kind, self.light) = (kind, light) }

    init(_ s: Settings) {
        let light = switch s.mode {
        case .dark: false
        case .light: true
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        }
        self = .sample(s.kind, light: light)
        if let c = s.accent {
            own = c
            paint(c)
        }
        (spectrum, rainbow, peaks) = (s.spectrum, s.rainbow, s.peaks)
    }

    /// Цвет, который выбрал человек, до подгонки.
    private var own: [Int]?

    /// Слишком тёмный или светлый цвет слился бы с фоном: оттенок оставляем, яркость подгоняем.
    private mutating func paint(_ c: [Int]) {
        accent = color(c).readable(on: [body, display, raised], light: light)
        if kind != .future { second = accent }
        onAccent = accent.contrast(rgb(0x101114)) > accent.contrast(.white) ? rgb(0x101114) : .white
    }

    /// Окно видео и визуализации остаётся тёмным и в светлом цвете.
    var darkly: Look {
        guard light else { return self }
        var d = Look.sample(kind, light: false)
        if let own { d.paint(own) } else if kind != .minimal { (d.accent, d.second, d.onAccent) = (accent, second, onAccent) }
        return d
    }
}

func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func color(_ c: [Int]) -> NSColor { rgb((c[0] & 255) << 16 | (c[1] & 255) << 8 | c[2] & 255) }

extension NSColor {
    func fade(_ a: CGFloat) -> NSColor { withAlphaComponent(alphaComponent * a) }
    func mix(_ other: NSColor, _ t: CGFloat) -> NSColor { blended(withFraction: min(max(t, 0), 1), of: other) ?? self }
    /// Во сколько раз один цвет светлее другого, от 1 до 21, как в правилах доступности.
    func contrast(_ other: NSColor) -> Double {
        let light = { (c: NSColor) in
            zip(c.bytes, [0.2126, 0.7152, 0.0722]).reduce(0.0) { sum, x in
                let v = Double(x.0) / 255
                return sum + x.1 * (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
            }
        }
        let (a, b) = (light(self), light(other))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
    /// Тот же оттенок, но заметный на каждом из этих фонов.
    func readable(on grounds: [NSColor], light: Bool) -> NSColor {
        guard let c = usingColorSpace(.sRGB) else { return self }
        let good = { (x: NSColor) in grounds.allSatisfy { x.contrast($0) >= 4.5 } }
        if good(c) { return self }
        let (h, s, b) = (c.hueComponent, c.saturationComponent, c.brightnessComponent)
        let full = NSColor(colorSpace: .sRGB, hue: h, saturation: s, brightness: 1, alpha: 1)
        // сначала меняем яркость, и только если её мало, разбавляем белым
        for i in 1...40 {
            let t = CGFloat(i) / 40
            let x = light ? c.mix(.black, t) : t <= 0.5 ? NSColor(colorSpace: .sRGB, hue: h, saturation: s, brightness: b + (1 - b) * t * 2, alpha: 1) : full.mix(.white, t * 2 - 1)
            if good(x) { return x }
        }
        return light ? .black : .white
    }
    var bytes: [Int] {
        let c = usingColorSpace(.sRGB) ?? self
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }
}

extension CGRect {
    var mid: CGPoint { CGPoint(x: midX, y: midY) }
    init(center: CGPoint, _ w: CGFloat, _ h: CGFloat) { self.init(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h) }
    init(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) { self.init(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0)) }
}
func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

enum Icon {
    case play, pause, stop, previous, next, repeatAll, repeatOne, shuffle, remove, expand, shrink, pin, bookmark
    case speaker, muted, camera, spark, moon, list, sliders, gear, film
}

enum Anchor { case left, center, right }

/// Рисование в точках интерфейса, ось Y вниз.
struct Painter {
    let c: CGContext
    var look: Look

    // MARK: шрифты

    func regular(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size) }
    func bold(_ size: CGFloat) -> NSFont {
        // в футуристическом виде тот же шрифт, но широкий
        look.kind == .future ? .systemFont(ofSize: size, weight: .bold, width: .expanded) : .systemFont(ofSize: size, weight: .semibold)
    }
    func digits(_ size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    // MARK: фигуры

    func fill(_ r: CGRect, _ radius: CGFloat, _ color: NSColor) {
        c.setFillColor(color.cgColor)
        if radius <= 0 { return c.fill(r) }
        let k = min(radius, r.width / 2, r.height / 2)
        guard k > 0 else { return }
        c.addPath(CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil))
        c.fillPath()
    }
    func outline(_ r: CGRect, _ radius: CGFloat, _ color: NSColor, _ width: CGFloat = 1) {
        let r = r.insetBy(dx: width / 2, dy: width / 2)
        c.setStrokeColor(color.cgColor)
        c.setLineWidth(width)
        c.addPath(CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil))
        c.strokePath()
    }
    func dot(_ at: CGPoint, _ r: CGFloat, _ color: NSColor) {
        c.setFillColor(color.cgColor)
        c.fillEllipse(in: CGRect(center: at, r * 2, r * 2))
    }
    func ring(_ at: CGPoint, _ r: CGFloat, _ width: CGFloat, _ color: NSColor) {
        c.setStrokeColor(color.cgColor)
        c.setLineWidth(width)
        c.strokeEllipse(in: CGRect(center: at, r * 2, r * 2))
    }
    func line(_ points: [CGPoint], _ width: CGFloat, _ color: NSColor, closed: Bool = false) {
        c.setStrokeColor(color.cgColor)
        c.setLineWidth(width)
        c.setLineJoin(.round)
        c.addLines(between: points)
        if closed { c.closePath() }
        c.strokePath()
    }
    func shape(_ points: [CGPoint], _ color: NSColor) {
        c.setFillColor(color.cgColor)
        c.addLines(between: points)
        c.closePath()
        c.fillPath()
    }
    /// Мягкое свечение.
    func glow(_ at: CGPoint, _ r: CGFloat, _ color: NSColor, _ strength: CGFloat) {
        let colors = [color.withAlphaComponent(min(strength * 2, 1)).cgColor, color.withAlphaComponent(0).cgColor]
        guard let g = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1]) else { return }
        c.drawRadialGradient(g, startCenter: at, startRadius: 0, endCenter: at, endRadius: r, options: [])
    }

    // MARK: текст

    /// Рисует строку, при нехватке места с многоточием. `at`: середина по высоте.
    @discardableResult
    func text(_ s: String, _ at: CGPoint, _ font: NSFont, _ color: NSColor, _ anchor: Anchor = .left, max width: CGFloat = 10000) -> CGRect {
        guard width > 4, !s.isEmpty else { return CGRect(origin: at, size: .zero) }
        let t = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        var l = CTLineCreateWithAttributedString(t)
        var w = CTLineGetTypographicBounds(l, nil, nil, nil)
        if w > width {
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: color]))
            guard let cut = CTLineCreateTruncatedLine(l, width, .end, dots) else { return CGRect(origin: at, size: .zero) }
            l = cut
            w = CTLineGetTypographicBounds(l, nil, nil, nil)
        }
        let x = switch anchor {
        case .left: at.x
        case .center: at.x - w / 2
        case .right: at.x - w
        }
        // середина строчных букв и цифр на глаз совпадает с серединой кнопок
        let base = at.y + font.capHeight / 2
        c.saveGState()
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = P(x, base)
        CTLineDraw(l, c)
        c.restoreGState()
        return CGRect(x: x, y: base - font.ascender, width: w, height: font.ascender - font.descender)
    }

    func image(_ i: CGImage, _ r: CGRect, _ radius: CGFloat = 0) {
        c.saveGState()
        if radius > 0 {
            c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.clip()
        }
        c.translateBy(x: r.minX, y: r.maxY)
        c.scaleBy(x: 1, y: -1)
        c.interpolationQuality = .high
        c.draw(i, in: CGRect(origin: .zero, size: r.size))
        c.restoreGState()
    }

    // MARK: значки

    func icon(_ i: Icon, _ c: CGPoint, _ s: CGFloat, _ color: NSColor) {
        let at = { (x: CGFloat, y: CGFloat) in P(c.x + x * s, c.y + y * s) }
        let tri = { (x0: CGFloat, x1: CGFloat) in shape([at(x0, -1), at(x1, 0), at(x0, 1)], color) }
        let bar = { (x: CGFloat, w: CGFloat) in fill(CGRect(center: at(x, 0), w * s, 2 * s), 1, color) }
        let wide: CGFloat = 1.6
        switch i {
        case .play: tri(-0.65, 1.05)
        case .pause: bar(-0.5, 0.55); bar(0.5, 0.55)
        case .stop: fill(CGRect(center: c, 1.7 * s, 1.7 * s), 2, color)
        case .previous: tri(0.9, -0.7); bar(-0.95, 0.32)
        case .next: tri(-0.9, 0.7); bar(0.95, 0.32)
        case .shuffle:
            for d in [1.0, -1.0] {
                line([at(-1.3, -0.7 * d), at(-0.6, -0.7 * d), at(0.4, 0.7 * d), at(0.9, 0.7 * d)], wide, color)
                shape([at(0.75, 0.15 * d), at(1.45, 0.7 * d), at(0.75, 1.25 * d)], color)
            }
        case .expand, .shrink:
            // четыре уголка: наружу или внутрь
            let (edge, arm) = i == .expand ? (1.05, 0.35) : (0.35, 1.05)
            for (dx, dy) in [(1.0, 1.0), (1, -1), (-1, 1), (-1, -1)] {
                line([at(arm * dx, edge * dy), at(edge * dx, edge * dy), at(edge * dx, arm * dy)], wide, color)
            }
        case .pin:
            dot(at(0, -0.45), 0.6 * s, color)
            line([c, at(0, 1.2)], wide, color)
        case .bookmark:
            line([at(-0.7, -1), at(0.7, -1), at(0.7, 1), at(0, 0.4), at(-0.7, 1)], wide, color, closed: true)
        case .camera:
            outline(CGRect(center: at(0, 0.1), 2.4 * s + wide, 1.7 * s + wide), 2.5, color, wide)
            ring(at(0, 0.1), 0.45 * s, wide, color)
        case .speaker, .muted:
            fill(CGRect(at(-1.2, 0).x, at(0, -0.45).y, at(-0.6, 0).x, at(0, 0.45).y), 1, color)
            shape([at(-0.7, -0.4), at(0.1, -1), at(0.1, 1), at(-0.7, 0.4)], color)
            if i == .muted {
                line([at(0.45, -0.45), at(1.3, 0.45)], wide, color)
                line([at(0.45, 0.45), at(1.3, -0.45)], wide, color)
            } else {
                for r in [0.6, 1.15] {
                    line((-4...4).map { k in at(0.1 + r * cos(Double(k) * 0.2), r * sin(Double(k) * 0.2)) }, wide, color)
                }
            }
        case .moon:
            let p = CGMutablePath()
            p.addArc(center: at(0, 0), radius: 0.95 * s, startAngle: -1.25, endAngle: -5.65 + 2 * .pi, clockwise: true)
            let (a, b) = (at(0.95 * cos(-5.65), 0.95 * sin(-5.65)), at(0.95 * cos(-1.25), 0.95 * sin(-1.25)))
            let m = (a + b) * 0.5
            p.addQuadCurve(to: b, control: m + (c - m) * 1.35)
            _ = a
            self.c.setStrokeColor(color.cgColor)
            self.c.setLineWidth(wide)
            self.c.setLineJoin(.round)
            self.c.addPath(p)
            self.c.strokePath()
        case .spark:
            for (x, h) in [(-1.0, 0.45), (-0.5, 1), (0, 0.6), (0.5, 0.95), (1, 0.35)] { line([at(x, -h), at(x, h)], wide, color) }
        case .list:
            for y in [-0.8, 0, 0.8] {
                dot(at(-1, y), 0.2 * s, color)
                line([at(-0.5, y), at(1.1, y)], wide, color)
            }
        case .sliders:
            for (x, y) in [(-0.8, 0.35), (0, -0.4), (0.8, 0.1)] {
                line([at(x, -1), at(x, 1)], wide, color)
                dot(at(x, y), 0.36 * s, color)
            }
        case .gear:
            for k in 0..<8 {
                let a = Double(k) * .pi / 4
                line([at(0.7 * cos(a), 0.7 * sin(a)), at(1.15 * cos(a), 1.15 * sin(a))], 0.42 * s, color)
            }
            ring(c, 0.6 * s, 0.36 * s, color)
        case .film:
            outline(CGRect(center: c, 2.3 * s + wide, 1.8 * s + wide), 2.5, color, wide)
            shape([at(-0.3, -0.45), at(0.5, 0), at(-0.3, 0.45)], color)
        case .remove:
            line([at(-1, -1), at(1, 1)], wide, color)
            line([at(-1, 1), at(1, -1)], wide, color)
        case .repeatAll, .repeatOne:
            // две половины петли и по стрелке на каждой
            for d in [1.0, -1.0] {
                line([at(-1.25 * d, 0.15 * d), at(-1.25 * d, -0.4 * d), at(-0.85 * d, -0.8 * d), at(1.15 * d, -0.8 * d)], wide, color)
                shape([at(0.9 * d, -1.35 * d), at(1.6 * d, -0.8 * d), at(0.9 * d, -0.25 * d)], color)
            }
            if i == .repeatOne {
                let badge = at(1.55, -1.35)
                dot(badge, 5.5, look.accent)
                text("1", badge, .systemFont(ofSize: 8.5, weight: .bold), look.onAccent, .center)
            }
        }
    }

    // MARK: готовые части

    /// Пластинка вместо обложки: цвет зависит от названия, метка идёт по кругу.
    func disc(_ r: CGRect, _ title: String, _ angle: Double) {
        let labels = [0xff8a3d, 0xe85d5d, 0xe9c46a, 0x5fb49c, 0x6a9fd8, 0xd9d3c7]
        let hash = title.utf8.reduce(7) { ($0 &* 31 &+ UInt($1)) }
        let (c, radius) = (r.mid, r.width / 2)
        dot(c, radius, rgb(0x25272c))
        for k in 0..<7 { ring(c, radius * (0.94 - CGFloat(k) * 0.075), 1, rgb(0x17181c)) }
        // блик на дорожках поворачивается вместе с пластинкой
        for base in [0, Double.pi] {
            for k in 0..<6 {
                let at = radius * (0.9 - CGFloat(k) * 0.075)
                line((0...8).map { j in
                    let a = angle + base + Double(j - 4) * 0.07
                    return c + P(cos(a), sin(a)) * at
                }, 1.2, NSColor(white: 1, alpha: 0.15))
            }
        }
        dot(c, radius * 0.38, rgb(labels[Int(hash % UInt(labels.count))]))
        let a = angle + 0.9
        dot(c + P(cos(a), sin(a)) * (radius * 0.25), radius * 0.045, rgb(0x101114))
        dot(c, radius * 0.06, rgb(0x101114))
    }

    /// Цвет спектра на высоте `t` от 0 до 1.
    func heat(_ t: CGFloat) -> NSColor {
        if !look.rainbow { return look.accent.mix(look.second, t) }
        let stops = [0x2fc44f, 0x8fd63a, 0xf4d035, 0xff8a2a, 0xf03a2e]
        let t = min(max(t, 0), 1) * 4, i = min(Int(t), 3)
        return rgb(stops[i]).mix(rgb(stops[i + 1]), t - CGFloat(i))
    }

    /// Спектр: внизу зелёный, вверху красный, пики медленно падают.
    func analyzer(_ r: CGRect, _ m: Meter) {
        let rows = 11
        let w = r.width / CGFloat(bandCount), h = r.height / CGFloat(rows)
        let top = { (v: Float) in r.maxY - CGFloat(v) * r.height }
        switch look.spectrum {
        case .off: return
        case .line:
            let at = { (b: Int) in P(r.minX + (CGFloat(b) + 0.5) * w, top(max(m.bars[b], 0.02))) }
            for b in 1..<bandCount { line([at(b - 1), at(b)], 1.8, heat(CGFloat(m.bars[b - 1] + m.bars[b]) / 2)) }
        case .blocks, .columns:
            let blocks = look.spectrum == .blocks
            // сначала все клетки одного цвета, так рисуется быстрее
            for row in 0..<rows {
                let y = r.maxY - CGFloat(row + 1) * h
                let color = heat(CGFloat(row) / CGFloat(rows - 1))
                for lit in [true, false] where lit || blocks {
                    let cells = (0..<bandCount).filter { (row < Int((m.bars[$0] * Float(rows)).rounded())) == lit }
                    c.setFillColor((lit ? color : color.fade(0.10)).cgColor)
                    c.fill(cells.map { CGRect(x: r.minX + CGFloat($0) * w, y: y, width: w - 1.2, height: h - (blocks ? 1 : 0)) })
                }
            }
        }
        if look.peaks {
            for b in 0..<bandCount where m.peaks[b] > 0.02 {
                fill(CGRect(x: r.minX + CGFloat(b) * w, y: max(top(m.peaks[b]) - 1, r.minY), width: w - 1.2, height: 1.5), 0, look.text)
            }
        }
    }

    /// Фон окна. Обычные виды ровные, футуристический с туманностью и сеткой,
    /// которая уходит к горизонту и едет вместе с музыкой.
    func backdrop(_ r: CGRect, _ position: Double = 0, _ energy: CGFloat = 0) {
        fill(r, 0, look.body)
        guard look.kind == .future else { return }
        let sky = look.light ? [0xdfe9ff, 0xf1e3fb, 0xf3f6ff] : [0x0b0d2a, 0x150a30, 0x05060f]
        if let across = CGGradient(colorsSpace: nil, colors: [rgb(sky[0]).cgColor, rgb(sky[1]).cgColor] as CFArray, locations: nil),
           let down = CGGradient(colorsSpace: nil, colors: [rgb(sky[2]).fade(0).cgColor, rgb(sky[2]).cgColor] as CFArray, locations: nil) {
            c.drawLinearGradient(across, start: P(r.minX, 0), end: P(r.maxX, 0), options: [])
            c.drawLinearGradient(down, start: P(0, r.minY), end: P(0, r.maxY), options: [])
        }
        let far = r.width * 0.45
        glow(P(r.minX + r.width * 0.18, r.midY), far, look.accent, 0.06 + energy * 0.08)
        glow(P(r.maxX - r.width * 0.1, r.minY), far, look.second, 0.06 + energy * 0.06)
        let depth = min(r.height * 0.42, 110), horizon = r.maxY - depth
        for k in -12...12 {
            let k = CGFloat(k)
            line([P(r.midX + k * r.width * 0.03, horizon), P(r.midX + k * r.width * 0.13, r.maxY)], 1, look.second.fade(0.10))
        }
        let run = (position * 0.7).truncatingRemainder(dividingBy: 1)
        for k in 0..<8 {
            let t = (CGFloat(k) + run) / 8, y = horizon + depth * t * t
            line([P(r.minX, y), P(r.maxX, y)], 1, look.second.fade(0.04 + 0.20 * t))
        }
    }

    /// Сердце футуристического вида: кольцо времени, вокруг него спектр.
    func reactor(_ c: CGPoint, _ r: CGFloat, _ m: Meter, _ done: Double, _ turn: Double) {
        let energy = CGFloat(m.energy)
        glow(c, r * (1.7 + energy * 0.7), look.accent, 0.10 + energy * 0.25)
        let at = { (a: Double, r: CGFloat) in c + P(sin(a), -cos(a)) * r }
        // спектр симметричный: басы внизу, верха сверху
        if look.spectrum != .off {
            for band in 0..<bandCount {
                let t = (Double(band) + 0.5) / Double(bandCount)
                let color = look.rainbow ? look.second.mix(look.accent, t) : heat(t)
                let long = 2 + CGFloat(m.bars[band]) * r * 0.42
                for side in [-1.0, 1] {
                    let a = side * .pi * (1 - t)
                    line([at(a, r + 7), at(a, r + 7 + long)], 5, color.fade(0.18))
                    line([at(a, r + 7), at(a, r + 7 + long)], 2, color)
                }
            }
        }
        let arc = { (from: Double, to: Double, r: CGFloat, w: CGFloat, color: NSColor) in
            let n = Int(abs(to - from) * 12) + 2
            line((0...n).map { at(from + (to - from) * Double($0) / Double(n), r) }, w, color)
        }
        ring(c, r, 2, look.idle.fade(0.7))
        // медленные засечки внутри
        for k in 0..<3 {
            let a = (turn * 0.25).truncatingRemainder(dividingBy: 2 * .pi) + Double(k) * 2 * .pi / 3
            arc(a, a + 0.9, r - 6, 1.2, look.second.fade(0.7))
        }
        for k in 0..<48 {
            let a = Double(k) / 48, b = Double(k + 1) / 48
            if a >= done { break }
            let color = look.accent.mix(look.second, a)
            arc(a * 2 * .pi, min(b, done) * 2 * .pi, r, 6, color.fade(0.18))
            arc(a * 2 * .pi, min(b + 0.002, done) * 2 * .pi, r, 2.6, color)
        }
        let head = at(done * 2 * .pi, r)
        glow(head, 9, look.text, 0.3)
        dot(head, 2.8, look.text)
    }

    /// Три столбика у играющего трека.
    func beats(_ c: CGPoint, _ time: Double, _ playing: Bool) {
        for i in 0..<3 {
            let k = Double(i)
            let h = playing ? 3 + 6.75 * abs(sin(time * (5 + k * 1.7) + k * 2)) : 3
            fill(CGRect(x: c.x + (CGFloat(i) - 1) * 4 - 1, y: c.y + 5 - h, width: 2, height: h), 1, look.accent)
        }
    }
}
