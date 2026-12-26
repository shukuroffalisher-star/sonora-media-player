import AppKit
import WebKit

/// Страница сервиса внутри окна видео.
final class Web: NSObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    private(set) var status = WebStatus()
    private var asking = false
    private var held = Date.distantPast
    /// Страница не открылась: текст для человека.
    var failed: ((String) -> Void)?

    private static let element = "var v=document.querySelector('video,audio');"
    /// Спрашиваем плеер сервиса, а на чужой странице ищем обычное видео.
    private static let ask = """
    window.sonora?sonora():(function(){\(element)
    return v?{p:!v.paused,t:v.currentTime,d:isFinite(v.duration)?v.duration:0,n:document.title,e:false}:{u:1,n:document.title}})()
    """

    private override init() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        // без этого сайты считают окно неизвестным браузером
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 360), configuration: config)
        view.underPageBackgroundColor = .black
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
    }

    convenience init(_ embed: Embed, volume: Double, start: Double) {
        self.init()
        view.loadHTMLString(page(embed, volume: volume, start: start), baseURL: URL(string: "https://local.sonora.player"))
    }

    convenience init?(page link: String) {
        guard let url = URL(string: link) ?? link.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init) else { return nil }
        self.init()
        view.load(URLRequest(url: url, timeoutInterval: 30))
    }

    private func run(_ js: String) { view.evaluateJavaScript(js + ";0") }

    func play() { set { $0.playing = true; $0.ended = false }; run("window.A&&A.play?A.play():(function(){\(Self.element)v&&v.play()})()") }
    func pause() { set { $0.playing = false }; run("window.A&&A.pause?A.pause():(function(){\(Self.element)v&&v.pause()})()") }
    func seek(_ t: Double) { set { $0.time = t; $0.ended = false }; run("window.A&&A.seek?A.seek(\(t)):(function(){\(Self.element)v&&(v.currentTime=\(t))})()") }
    func volume(_ x: Double) { run("V=\(x);window.A&&A.volume?A.volume(\(x)):(function(){\(Self.element)v&&(v.volume=\(x))})()") }
    func speed(_ x: Double) { run("window.A&&A.speed?A.speed(\(x)):(function(){\(Self.element)v&&(v.playbackRate=\(x))})()") }

    /// После команды страница отвечает по-старому ещё миг, ответ не слушаем.
    private func set(_ change: (inout WebStatus) -> Void) {
        change(&status)
        held = Date().addingTimeInterval(0.7)
    }

    func refresh(_ done: @escaping () -> Void) {
        if asking { return }
        asking = true
        view.evaluateJavaScript(Self.ask) { [weak self] answer, _ in
            guard let self else { return }
            asking = false
            guard Date() > held else { return }
            let new = WebStatus(answer as? [String: Any])
            if new != status {
                status = new
                done()
            }
        }
    }

    /// Обрывает звук сразу.
    func close() {
        failed = nil
        view.closeAllMediaPresentations {}
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        view.removeFromSuperview()
    }

    // ссылка «открыть в новом окне» открывается в обычном браузере
    func webView(_ v: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        if (e as NSError).code != NSURLErrorCancelled { failed?(L("страница не открылась, проверьте ссылку и интернет")) }
    }

    func webViewWebContentProcessDidTerminate(_ v: WKWebView) { failed?(L("страница закрылась из-за ошибки, откройте ещё раз")) }
}
