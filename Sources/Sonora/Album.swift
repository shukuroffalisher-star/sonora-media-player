import AppKit
import ImageIO

let photoTypes: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "avif", "bmp", "gif"]
/// Как часто меняются снимки, секунды.
let paces: [Double] = [5, 10, 20, 30, 60, 120, 300, 600, 1800]
func paceName(_ s: Double) -> String { s < 60 ? L("раз в \(short(s)) с") : L("раз в \(short(s / 60)) мин") }

/// Фоторежим: снимки медленно сменяют друг друга, каждый чуть заметно плывёт.
final class AlbumView: NSView {
    private var files: [String] = [], ticket = 0
    private(set) var at = 0
    var changed: (() -> Void)?
    private var shown: CALayer?
    private var timer: Timer?
    /// Сколько секунд виден один снимок.
    var pace = 20.0 {
        didSet { if pace != oldValue && timer != nil { wait() } }
    }
    static let fade = 3.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    func start(_ list: [String], from: Int = 0) {
        stop()
        (files, at) = (list, list.isEmpty ? 0 : from % list.count)
        show()
    }
    /// Возвращает номер снимка, чтобы потом продолжить с него.
    @discardableResult
    func stop() -> Int {
        ticket += 1
        timer?.invalidate()
        timer = nil
        shown?.removeFromSuperlayer()
        shown = nil
        files = []
        return at
    }
    func step(_ by: Int) {
        guard files.count > 1 else { return }
        at = (at + by + files.count) % files.count
        show()
    }

    /// Уменьшает сразу при чтении: снимки с телескопов бывают огромными.
    static func load(_ file: String, side: CGFloat) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                                         kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    private static func haze(_ image: CGImage) -> CGImage? {
        let c = CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        c?.interpolationQuality = .high
        c?.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 24))
        c?.setFillColor(CGColor(gray: 0, alpha: 0.6))
        c?.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        return c?.makeImage()
    }

    private func show() {
        guard files.indices.contains(at) else { return }
        timer?.invalidate()
        ticket += 1
        let mine = ticket, file = files[at], n = at
        let side = max(bounds.width, bounds.height, 640) * (window?.backingScaleFactor ?? 2) * 1.15
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = Self.load(file, side: side)
            DispatchQueue.main.async {
                guard let self, mine == self.ticket else { return }
                if let image { self.put(image, n) }
                self.changed?()
                self.wait()
            }
        }
    }

    private func wait() {
        timer?.invalidate()
        let t = Timer(timeInterval: pace, repeats: false) { [weak self] _ in self?.step(1) }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Все снимки из выбранных файлов и папок.
    static func photos(_ paths: [String]) -> [String] {
        var out: [String] = []
        for p in paths {
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &folder) else { continue }
            if !folder.boolValue { out.append(p); continue }
            let inside = FileManager.default.enumerator(at: URL(fileURLWithPath: p), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            var found: [String] = []
            while let u = inside?.nextObject() as? URL, found.count < 5000 { if photoTypes.contains(u.pathExtension.lowercased()) { found.append(u.path) } }
            out += found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private func put(_ image: CGImage, _ n: Int) {
        guard let layer else { return }
        let l = CALayer(), old = shown
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let tall = CGFloat(image.width) < CGFloat(image.height) * 1.2
        l.contentsGravity = .resizeAspectFill
        if tall {
            // вертикальный снимок виден целиком, по бокам он же, размытый и тёмный
            l.contents = Self.haze(image)
            let front = CALayer()
            (front.contents, front.contentsGravity, front.frame) = (image, .resizeAspect, bounds)
            front.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            l.addSublayer(front)
        } else {
            l.contents = image
        }
        l.frame = bounds
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        l.minificationFilter = .trilinear
        layer.addSublayer(l)
        CATransaction.commit()
        shown = l
        // каждый следующий плывёт в другую сторону
        let long = pace + Self.fade + 1, shift = P(n % 2 == 0 ? 0.018 : -0.018, n % 4 < 2 ? 0.012 : -0.012)
        let move = CABasicAnimation(keyPath: "transform")
        func pose(_ k: CGFloat, _ s: CGFloat) -> CATransform3D { CATransform3DTranslate(CATransform3DMakeScale(k, k, 1), shift.x * bounds.width * s, shift.y * bounds.height * s, 0) }
        let (a, b) = (pose(1.05, -1), pose(1.12, 1))
        (move.fromValue, move.toValue) = n % 3 == 1 ? (b, a) : (a, b)
        move.duration = long
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        l.add(move, forKey: "move")
        let come = CABasicAnimation(keyPath: "opacity")
        (come.fromValue, come.toValue, come.duration) = (0, 1, old == nil ? 1.2 : Self.fade)
        come.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { old?.removeFromSuperlayer() }
        l.add(come, forKey: "come")
        CATransaction.commit()
    }
}
