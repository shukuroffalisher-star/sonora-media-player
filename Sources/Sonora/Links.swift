import Foundation

/// Ссылки. YouTube и похожие сервисы показываем их же официальным плеером,
/// остальные страницы открываем как есть.
func isLink(_ path: String) -> Bool {
    let start = path.prefix(8).lowercased()
    return ["http://", "https://", "rtmp://", "rtmps://"].contains { start.hasPrefix($0) }
}

/// Ссылки из вставленного текста; «youtu.be/…» без https тоже годится.
func findLinks(_ text: String) -> [String] {
    text.split(whereSeparator: \.isWhitespace).compactMap { word in
        let word = word.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()«»,;"))
        if isLink(word) { return Url(word)?.host.isEmpty == false ? word : nil }
        guard word.contains("/"), !word.contains(":"), let host = word.split(separator: "/", omittingEmptySubsequences: false).first else { return nil }
        let bare = host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
        return bare ? "https://\(word)" : nil
    }
}

/// Адрес, разобранный на части.
struct Url {
    var host: String
    var path: [String]
    var query: [String: String] = [:]

    init?(_ link: String) {
        guard let cut = link.range(of: "://") else { return nil }
        let rest = link[cut.upperBound...].split(separator: "#", omittingEmptySubsequences: false)[0]
        let halves = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var parts = halves[0].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        host = parts.removeFirst().split(separator: ":").first.map { $0.lowercased() } ?? ""
        for start in ["www.", "m."] where host.hasPrefix(start) { host.removeFirst(start.count) }
        path = parts.filter { !$0.isEmpty }
        for pair in halves.dropFirst().first?.split(separator: "&") ?? [] {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if kv.count == 2, query[String(kv[0])] == nil { query[String(kv[0])] = String(kv[1]) }
        }
    }
}

/// Номер ролика попадает в страницу, поэтому пропускаем только безопасные знаки.
private func id(_ s: String?) -> String? {
    guard let s, !s.isEmpty, s.utf8.count < 80 else { return nil }
    return s.utf8.allSatisfy { ($0 >= 48 && $0 < 58) || ($0 >= 65 && $0 < 91) || ($0 >= 97 && $0 < 123) || $0 == 95 || $0 == 45 } ? s : nil
}

/// «90», «90s», «1h2m3s» в секунды.
func secondsIn(_ s: String) -> Int {
    var total = 0, n = 0
    for c in s {
        if let d = c.wholeNumberValue { n = min(n * 10 + d, 10_000_000) }
        if c == "h" { (total, n) = (total + n * 3600, 0) }
        if c == "m" { (total, n) = (total + n * 60, 0) }
    }
    return total + n
}

enum Embed: Equatable {
    case youTube(video: String, list: String, start: Int)
    case vimeo(String), twitch(String), soundCloud(String)
    /// Плеер без известного нам управления: адрес рамки.
    case frame(String, String)

    var service: String {
        switch self {
        case .youTube: "YouTube"
        case .vimeo: "Vimeo"
        case .twitch: "Twitch"
        case .soundCloud: "SoundCloud"
        case .frame(let name, _): name
        }
    }
}

func embed(_ link: String) -> Embed? {
    guard isLink(link), let u = Url(link) else { return nil }
    let part = { (i: Int) in i < u.path.count ? id(u.path[i]) : nil }
    switch u.host {
    case "youtube.com", "music.youtube.com", "youtube-nocookie.com", "youtu.be":
        let video: String?
        if u.host == "youtu.be" {
            video = part(0)
        } else if let first = part(0), ["shorts", "live", "embed", "v"].contains(first) {
            video = part(1)
        } else {
            video = id(u.query["v"])
        }
        let list = id(u.query["list"]) ?? ""
        if video == nil && list.isEmpty { return nil }
        return .youTube(video: video ?? "", list: list, start: secondsIn(u.query["t"] ?? u.query["start"] ?? ""))
    case "vimeo.com", "player.vimeo.com":
        guard let at = u.path.firstIndex(where: { $0.count > 4 && $0.utf8.allSatisfy { $0 >= 48 && $0 < 58 } }) else { return nil }
        let secret = part(at + 1) ?? id(u.query["h"])
        return .vimeo(u.path[at] + (secret.map { "?h=\($0)" } ?? ""))
    case "twitch.tv":
        guard let first = part(0) else { return nil }
        if first == "videos", let video = part(1) { return .twitch("video:\"\(video)\"") }
        if ["directory", "videos", "settings"].contains(first) || u.path.count > 1 { return nil }
        return .twitch("channel:\"\(first)\"")
    case "soundcloud.com" where u.path.count >= 2:
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        return link.addingPercentEncoding(withAllowedCharacters: plain).map(Embed.soundCloud)
    case "dailymotion.com", "dai.ly":
        return part(u.host == "dai.ly" ? 0 : 1).map { .frame("Dailymotion", "https://geo.dailymotion.com/player.html?video=\($0)") }
    case "rutube.ru":
        guard let video = u.path.first(where: { $0.utf8.count == 32 }).flatMap(id) else { return nil }
        return .frame("Rutube", "https://rutube.ru/play/embed/\(video)")
    case "vk.com", "vkvideo.ru", "vk.ru":
        for p in u.path + [u.query["z"] ?? ""] {
            guard let start = ["video", "clip"].first(where: p.hasPrefix) else { continue }
            let both = p.dropFirst(start.count).split(separator: "%").first?.split(separator: "_", maxSplits: 1) ?? []
            guard both.count == 2, let owner = id(String(both[0])), let video = id(String(both[1])) else { continue }
            return .frame(L("VK Видео"), "https://vkvideo.ru/video_ext.php?oid=\(owner)&id=\(video)&hd=2&autoplay=1")
        }
        return nil
    default:
        return nil
    }
}

/// Название, пока настоящее не пришло с сайта.
func linkTitle(_ link: String) -> String {
    if let e = embed(link) { return L("Видео с \(e.service)") }
    guard let u = Url(link) else { return link }
    guard let last = u.path.last else { return u.host }
    return (last.removingPercentEncoding ?? last).replacingOccurrences(of: "_", with: " ")
}

func linkHost(_ link: String) -> String { embed(link)?.service ?? Url(link)?.host ?? "" }

/// Страница с плеером сервиса. Функции `play`, `pause`, `seek`, `volume`
/// лежат в `A`, а `sonora()` отвечает, что сейчас происходит.
func page(_ embed: Embed, volume: Double, start resume: Double = 0) -> String {
    let script: String
    switch embed {
    case .youTube(let video, let list, let start):
        let list = list.isEmpty ? "" : ",listType:'playlist',list:'\(list)'"
        let video = video.isEmpty ? "" : "videoId:'\(video)',"
        script = """
        // параметр start у YouTube иногда зависает на загрузке, поэтому переходим, когда видео уже пошло
        var P,E=0,F=\(resume > 0 ? Int(resume) : start);load('https://www.youtube.com/iframe_api');
        function onYouTubeIframeAPIReady(){P=new YT.Player('p',{width:'100%',height:'100%',\(video)
        playerVars:{autoplay:1,playsinline:1,rel:0\(list)},events:{onError:function(e){E=e.data},
        onStateChange:function(e){if(e.data==1&&F>0){var t=F;F=0;P.seekTo(t,true)}},onReady:function(){
        P.setVolume(V*100);P.playVideo();
        A={play:function(){P.playVideo()},pause:function(){P.pauseVideo()},seek:function(t){F=0;P.seekTo(t,true)},volume:function(v){v>0&&P.unMute();P.setVolume(v*100)},speed:function(v){P.setPlaybackRate(v)}};
        window.sonora=function(){var s=P.getPlayerState(),l=P.getPlaylist&&P.getPlaylist();
        return{p:s==1||s==3,t:F||P.getCurrentTime()||0,d:P.getDuration()||0,n:(P.getVideoData()||{}).title||'',l:!!(P.getVideoData()||{}).isLive,
        e:s==0&&!(l&&P.getPlaylistIndex()<l.length-1),x:E}}}}})}
        window.sonora=function(){return{x:E}};
        """
    case .vimeo(let video):
        script = """
        frame('https://player.vimeo.com/video/\(video)\(video.contains("?") ? "&" : "?")autoplay=1');
        var S={};window.sonora=function(){return S};
        load('https://player.vimeo.com/api/player.js',function(){var P=new Vimeo.Player(document.querySelector('iframe'));
        A={play:function(){P.play()},pause:function(){P.pause()},seek:function(t){P.setCurrentTime(t)},volume:function(v){P.setVolume(v)},speed:function(v){P.setPlaybackRate(v)}};
        P.on('play',function(){S.p=true;S.e=false});P.on('pause',function(){S.p=false});P.on('ended',function(){S.p=false;S.e=true});
        P.on('timeupdate',function(o){S.t=o.seconds;S.d=o.duration});P.on('error',function(){S.x=1});
        P.ready().then(function(){P.setVolume(V);P.getVideoTitle().then(function(n){S.n=n});P.getDuration().then(function(d){S.d=d})},function(){S.x=1})});
        """
    case .twitch(let what):
        script = """
        load('https://player.twitch.tv/js/embed/v1.js',function(){
        var P=new Twitch.Player('p',{width:'100%',height:'100%',\(what),parent:['local.sonora.player'],autoplay:true}),E=false;
        P.addEventListener(Twitch.Player.ENDED,function(){E=true});
        P.addEventListener(Twitch.Player.READY,function(){P.setMuted(false);P.setVolume(V);
        A={play:function(){E=false;P.play()},pause:function(){P.pause()},seek:function(t){P.seek(t)},volume:function(v){P.setVolume(v)}};
        window.sonora=function(){var d=P.getDuration();return{p:!P.isPaused(),t:P.getCurrentTime()||0,d:isFinite(d)?d:0,e:E}}})});
        window.sonora=function(){return{}};
        """
    case .soundCloud(let url):
        script = """
        frame('https://w.soundcloud.com/player/?url=\(url)&auto_play=true&visual=true');
        var S={};window.sonora=function(){return S};
        load('https://w.soundcloud.com/player/api.js',function(){var P=SC.Widget(document.querySelector('iframe')),W=SC.Widget.Events;
        P.bind(W.READY,function(){P.setVolume(V*100);P.play();
        A={play:function(){P.play()},pause:function(){P.pause()},seek:function(t){P.seekTo(t*1000)},volume:function(v){P.setVolume(v*100)}}});
        P.bind(W.PLAY,function(){S.p=true;S.e=false;P.getDuration(function(d){S.d=d/1000});P.getCurrentSound(function(s){S.n=s?s.title:''})});
        P.bind(W.PAUSE,function(){S.p=false});P.bind(W.FINISH,function(){S.p=false;S.e=true});P.bind(W.ERROR,function(){S.x=1});
        P.bind(W.PLAY_PROGRESS,function(o){S.t=o.currentPosition/1000})});
        """
    case .frame(_, let url):
        script = "frame('\(url)');window.sonora=function(){return{u:1}};"
    }
    return """
    <!doctype html><meta charset=utf-8><meta name=referrer content=strict-origin-when-cross-origin>
    <style>html,body,#p,iframe{margin:0;width:100%;height:100%;border:0;background:#000;overflow:hidden}</style>
    <div id=p></div><script>var A={},V=\(volume);
    function load(u,f){var s=document.createElement('script');s.src=u;s.onload=f;s.onerror=function(){window.sonora=function(){return{x:-1}}};document.head.appendChild(s)}
    function frame(u){var f=document.createElement('iframe');f.src=u;f.allow='autoplay; fullscreen; encrypted-media; picture-in-picture';f.allowFullscreen=true;document.getElementById('p').appendChild(f)}
    \(script)</script>
    """
}

/// Что сейчас происходит на странице.
struct WebStatus: Equatable {
    /// Страница отвечает и ею можно управлять.
    var known = false
    var playing = false
    var ended = false
    var live = false
    var time = 0.0
    var duration = 0.0
    var title = ""
    var error = 0

    init() {}
    init(_ v: [String: Any]?) {
        guard let v else { return }
        let number = { (k: String) in max(0, (v[k] as? Double).flatMap { $0.isFinite ? $0 : nil } ?? 0) }
        known = v["u"] == nil
        playing = v["p"] as? Bool ?? false
        ended = v["e"] as? Bool ?? false
        live = v["l"] as? Bool ?? false
        time = number("t")
        duration = live ? 0 : number("d")
        title = (v["n"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        error = v["x"] as? Int ?? 0
    }
}
