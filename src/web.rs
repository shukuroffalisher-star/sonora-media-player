//! Ссылки. YouTube и похожие сервисы показываем их же официальным плеером,
//! остальные страницы открываем как есть.

use std::path::{Path, PathBuf};

const HOME: &str = "https://local.sonora.player";

pub fn is_link(path: &Path) -> bool {
    path.to_str().is_some_and(|s| {
        ["http://", "https://", "rtmp://", "rtmps://"]
            .iter()
            .any(|p| s.starts_with(p))
    })
}

/// Ссылки из вставленного текста; «youtu.be/…» без https тоже годится.
pub fn find_links(text: &str) -> Vec<PathBuf> {
    text.split_whitespace()
        .filter_map(|word| {
            let word = word.trim_matches(|c| "<>\"'()«»,;".contains(c));
            if is_link(Path::new(word)) {
                return Some(PathBuf::from(word));
            }
            let host = word.split('/').next()?;
            let bare = word.contains('/') && !word.contains(':') && host.contains('.');
            let bare = bare && !host.starts_with('.') && !host.ends_with('.');
            bare.then(|| PathBuf::from(format!("https://{word}")))
        })
        .collect()
}

/// Адрес, разобранный на части.
struct Url<'a> {
    host: &'a str,
    path: Vec<&'a str>,
    query: &'a str,
}

impl<'a> Url<'a> {
    fn new(link: &'a str) -> Option<Self> {
        let rest = link.split_once("://")?.1;
        let rest = rest.split('#').next()?;
        let (rest, query) = rest.split_once('?').unwrap_or((rest, ""));
        let mut parts = rest.split('/');
        let host = parts.next()?.split(':').next()?;
        let host = host.strip_prefix("www.").unwrap_or(host);
        let host = host.strip_prefix("m.").unwrap_or(host);
        Some(Url {
            host,
            path: parts.filter(|p| !p.is_empty()).collect(),
            query,
        })
    }

    fn get(&self, key: &str) -> Option<&'a str> {
        self.query
            .split('&')
            .filter_map(|p| p.split_once('='))
            .find(|(k, _)| *k == key)
            .map(|(_, v)| v)
    }
}

/// Номер ролика попадает в страницу, поэтому пропускаем только безопасные знаки.
fn id(s: &str) -> Option<&str> {
    let safe = |c: char| c.is_ascii_alphanumeric() || c == '_' || c == '-';
    (!s.is_empty() && s.len() < 80 && s.chars().all(safe)).then_some(s)
}

/// «90», «90s», «1h2m3s» в секунды.
fn seconds(s: &str) -> u32 {
    let (mut total, mut n) = (0u32, 0u32);
    for c in s.chars() {
        match c {
            '0'..='9' => n = n.saturating_mul(10).saturating_add(c as u32 - 48),
            'h' => (total, n) = (total.saturating_add(n.saturating_mul(3600)), 0),
            'm' => (total, n) = (total.saturating_add(n.saturating_mul(60)), 0),
            _ => {}
        }
    }
    total.saturating_add(n)
}

fn encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'-' | b'_' | b'.' => char::from(b).into(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

#[derive(Debug, PartialEq)]
pub enum Embed {
    YouTube { video: String, list: String, start: u32 },
    Vimeo(String),
    Twitch(String),
    SoundCloud(String),
    /// Плеер без известного нам управления: адрес рамки.
    Frame(&'static str, String),
}

impl Embed {
    pub fn service(&self) -> &'static str {
        match self {
            Embed::YouTube { .. } => "YouTube",
            Embed::Vimeo(_) => "Vimeo",
            Embed::Twitch(_) => "Twitch",
            Embed::SoundCloud(_) => "SoundCloud",
            Embed::Frame(name, _) => name,
        }
    }
}

pub fn embed(link: &Path) -> Option<Embed> {
    let link = link.to_str()?;
    let u = Url::new(link)?;
    let part = |i: usize| u.path.get(i).copied().and_then(id);
    let own = |x: &str| Some(x.to_owned());
    match u.host {
        "youtube.com" | "music.youtube.com" | "youtube-nocookie.com" | "youtu.be" => {
            let video = match part(0) {
                _ if u.host == "youtu.be" => part(0),
                Some("shorts" | "live" | "embed" | "v") => part(1),
                _ => u.get("v").and_then(id),
            };
            let list = u.get("list").and_then(id).unwrap_or_default();
            let start = u.get("t").or(u.get("start")).map_or(0, seconds);
            (video.is_some() || !list.is_empty()).then(|| Embed::YouTube {
                video: video.unwrap_or_default().into(),
                list: list.into(),
                start,
            })
        }
        "vimeo.com" | "player.vimeo.com" => {
            let at = u
                .path
                .iter()
                .position(|p| p.len() > 4 && p.bytes().all(|b| b.is_ascii_digit()))?;
            let secret = part(at + 1).or(u.get("h").and_then(id));
            let secret = secret.map_or(String::new(), |h| format!("?h={h}"));
            Some(Embed::Vimeo(format!("{}{secret}", u.path[at])))
        }
        "twitch.tv" => match (part(0)?, part(1)) {
            ("videos", Some(video)) => Some(Embed::Twitch(format!("video:\"{video}\""))),
            ("directory" | "videos" | "settings", _) => None,
            (channel, None) => Some(Embed::Twitch(format!("channel:\"{channel}\""))),
            _ => None,
        },
        "soundcloud.com" if u.path.len() >= 2 => Some(Embed::SoundCloud(encode(link))),
        "dailymotion.com" | "dai.ly" => {
            let video = part(usize::from(u.host != "dai.ly"))?;
            let url = format!("https://geo.dailymotion.com/player.html?video={video}");
            Some(Embed::Frame("Dailymotion", url))
        }
        "rutube.ru" => {
            let at = u.path.iter().position(|p| p.len() == 32)?;
            let url = format!("https://rutube.ru/play/embed/{}", part(at)?);
            Some(Embed::Frame("Rutube", url))
        }
        "vk.com" | "vkvideo.ru" | "vk.ru" => {
            let name = u.path.iter().chain(&u.get("z"))
                .find_map(|p| p.strip_prefix("video").or(p.strip_prefix("clip")))?;
            let (owner, video) = name.split('%').next()?.split_once('_')?;
            let url = format!(
                "https://vkvideo.ru/video_ext.php?oid={}&id={}&hd=2&autoplay=1",
                id(owner)?,
                id(video)?
            );
            Some(Embed::Frame("VK Видео", own(&url)?))
        }
        _ => None,
    }
}

/// Название, пока настоящее не пришло с сайта.
pub fn link_title(link: &Path) -> String {
    let text = link.to_string_lossy();
    if let Some(e) = embed(link) {
        return format!("Видео с {}", e.service());
    }
    let Some(u) = Url::new(&text) else {
        return text.into_owned();
    };
    match u.path.last() {
        Some(name) => name.replace("%20", " ").replace('_', " "),
        None => u.host.into(),
    }
}

pub fn link_host(link: &Path) -> String {
    let text = link.to_string_lossy();
    match embed(link) {
        Some(e) => e.service().into(),
        None => Url::new(&text).map_or(String::new(), |u| u.host.into()),
    }
}

/// Страница с плеером сервиса. Функции `play`, `pause`, `seek`, `volume`
/// лежат в `A`, а `sonora()` отвечает, что сейчас происходит.
fn page(embed: &Embed, volume: f32) -> String {
    let script = match embed {
        Embed::YouTube { video, list, start } => {
            let list = if list.is_empty() {
                String::new()
            } else {
                format!(",listType:'playlist',list:'{list}'")
            };
            let video = if video.is_empty() {
                String::new()
            } else {
                format!("videoId:'{video}',")
            };
            format!(
                "var P,E=0;load('https://www.youtube.com/iframe_api');
function onYouTubeIframeAPIReady(){{P=new YT.Player('p',{{width:'100%',height:'100%',{video}
playerVars:{{autoplay:1,playsinline:1,rel:0,start:{start}{list}}},events:{{onError:function(e){{E=e.data}},onReady:function(){{
P.setVolume(V*100);P.playVideo();
A={{play:function(){{P.playVideo()}},pause:function(){{P.pauseVideo()}},seek:function(t){{P.seekTo(t,true)}},volume:function(v){{P.setVolume(v*100)}},speed:function(v){{P.setPlaybackRate(v)}}}};
window.sonora=function(){{var s=P.getPlayerState(),l=P.getPlaylist&&P.getPlaylist();
return{{p:s==1||s==3,t:P.getCurrentTime()||0,d:P.getDuration()||0,n:(P.getVideoData()||{{}}).title||'',
e:s==0&&!(l&&P.getPlaylistIndex()<l.length-1),x:E}}}}}}}}}})}}
window.sonora=function(){{return{{x:E}}}};"
            )
        }
        Embed::Vimeo(video) => {
            let join = if video.contains('?') { '&' } else { '?' };
            format!(
                "frame('https://player.vimeo.com/video/{video}{join}autoplay=1');
var S={{}};window.sonora=function(){{return S}};
load('https://player.vimeo.com/api/player.js',function(){{var P=new Vimeo.Player(document.querySelector('iframe'));
A={{play:function(){{P.play()}},pause:function(){{P.pause()}},seek:function(t){{P.setCurrentTime(t)}},volume:function(v){{P.setVolume(v)}}}};
P.on('play',function(){{S.p=true;S.e=false}});P.on('pause',function(){{S.p=false}});P.on('ended',function(){{S.p=false;S.e=true}});
P.on('timeupdate',function(o){{S.t=o.seconds;S.d=o.duration}});P.on('error',function(){{S.x=1}});
P.ready().then(function(){{P.setVolume(V);P.getVideoTitle().then(function(n){{S.n=n}});P.getDuration().then(function(d){{S.d=d}})}},function(){{S.x=1}})}});"
            )
        }
        Embed::Twitch(what) => format!(
            "load('https://player.twitch.tv/js/embed/v1.js',function(){{
var P=new Twitch.Player('p',{{width:'100%',height:'100%',{what},parent:['local.sonora.player'],autoplay:true}}),E=false;
P.addEventListener(Twitch.Player.ENDED,function(){{E=true}});
P.addEventListener(Twitch.Player.READY,function(){{P.setMuted(false);P.setVolume(V);
A={{play:function(){{E=false;P.play()}},pause:function(){{P.pause()}},seek:function(t){{P.seek(t)}},volume:function(v){{P.setVolume(v)}}}};
window.sonora=function(){{var d=P.getDuration();return{{p:!P.isPaused(),t:P.getCurrentTime()||0,d:isFinite(d)?d:0,e:E}}}}}})}});
window.sonora=function(){{return{{}}}};"
        ),
        Embed::SoundCloud(url) => format!(
            "frame('https://w.soundcloud.com/player/?url={url}&auto_play=true&visual=true');
var S={{}};window.sonora=function(){{return S}};
load('https://w.soundcloud.com/player/api.js',function(){{var P=SC.Widget(document.querySelector('iframe')),W=SC.Widget.Events;
P.bind(W.READY,function(){{P.setVolume(V*100);P.play();
A={{play:function(){{P.play()}},pause:function(){{P.pause()}},seek:function(t){{P.seekTo(t*1000)}},volume:function(v){{P.setVolume(v*100)}}}}}});
P.bind(W.PLAY,function(){{S.p=true;S.e=false;P.getDuration(function(d){{S.d=d/1000}});P.getCurrentSound(function(s){{S.n=s?s.title:''}})}});
P.bind(W.PAUSE,function(){{S.p=false}});P.bind(W.FINISH,function(){{S.p=false;S.e=true}});P.bind(W.ERROR,function(){{S.x=1}});
P.bind(W.PLAY_PROGRESS,function(o){{S.t=o.currentPosition/1000}})}});"
        ),
        Embed::Frame(_, url) => {
            format!("frame('{url}');window.sonora=function(){{return{{u:1}}}};")
        }
    };
    format!(
        "<!doctype html><meta charset=utf-8><meta name=referrer content=strict-origin-when-cross-origin>
<style>html,body,#p,iframe{{margin:0;width:100%;height:100%;border:0;background:#000;overflow:hidden}}</style>
<div id=p></div><script>var A={{}},V={volume};
function load(u,f){{var s=document.createElement('script');s.src=u;s.onload=f;document.head.appendChild(s)}}
function frame(u){{var f=document.createElement('iframe');f.src=u;f.allow='autoplay; fullscreen; encrypted-media; picture-in-picture';f.allowFullscreen=true;document.getElementById('p').appendChild(f)}}
{script}</script>"
    )
}

/// Что сейчас происходит на странице.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Status {
    /// Страница отвечает и ею можно управлять.
    pub known: bool,
    pub playing: bool,
    pub ended: bool,
    pub time: f64,
    pub duration: f64,
    pub title: String,
    pub error: i64,
}

fn parse_status(text: &str) -> Status {
    let v: serde_json::Value = serde_json::from_str(text).unwrap_or_default();
    let number = |k: &str| v[k].as_f64().unwrap_or(0.0).max(0.0);
    let flag = |k: &str| v[k].as_bool().unwrap_or(false);
    Status {
        known: v.is_object() && v["u"].is_null(),
        playing: flag("p"),
        ended: flag("e"),
        time: number("t"),
        duration: number("d"),
        title: v["n"].as_str().unwrap_or_default().trim().to_owned(),
        error: v["x"].as_i64().unwrap_or(0),
    }
}

/// Спрашиваем плеер сервиса, а на чужой странице ищем обычное видео.
const ASK: &str = "JSON.stringify(window.sonora?sonora():(function(){var v=document.querySelector('video,audio');
return v?{p:!v.paused,t:v.currentTime,d:isFinite(v.duration)?v.duration:0,n:document.title,e:false}:{u:1,n:document.title}})())";

#[cfg(target_os = "macos")]
mod system {
    use super::{ASK, Embed, HOME, Status, page, parse_status};
    use block2::RcBlock;
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::{MainThreadMarker, MainThreadOnly};
    use objc2_app_kit::{NSApplication, NSView};
    use objc2_foundation::{
        NSError, NSPoint, NSRect, NSSize, NSString, NSURL, NSURLRequest,
    };
    use objc2_web_kit::{WKAudiovisualMediaTypes, WKWebView, WKWebViewConfiguration};
    use std::cell::{Cell, RefCell};
    use std::rc::Rc;
    use std::time::Instant;

    pub struct Web {
        view: Retained<WKWebView>,
        status: Rc<RefCell<Status>>,
        /// Когда спросили страницу; ответ приходит позже.
        asked: Rc<Cell<Option<Instant>>>,
        place: Cell<Option<NSRect>>,
    }

    impl Web {
        fn new() -> Option<Self> {
            let mtm = MainThreadMarker::new()?;
            let size = NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(760.0, 428.0));
            let view = unsafe {
                let config = WKWebViewConfiguration::new(mtm);
                config
                    .setMediaTypesRequiringUserActionForPlayback(WKAudiovisualMediaTypes::None);
                config.preferences().setElementFullscreenEnabled(true);
                WKWebView::initWithFrame_configuration(WKWebView::alloc(mtm), size, &config)
            };
            Some(Web {
                view,
                status: Rc::default(),
                asked: Rc::default(),
                place: Cell::new(None),
            })
        }

        pub fn service(embed: &Embed, volume: f32) -> Option<Self> {
            let web = Self::new()?;
            let html = NSString::from_str(&page(embed, volume));
            let base = NSURL::URLWithString(&NSString::from_str(HOME));
            unsafe { web.view.loadHTMLString_baseURL(&html, base.as_deref()) };
            Some(web)
        }

        pub fn page(link: &str) -> Option<Self> {
            let url = NSURL::URLWithString(&NSString::from_str(link))?;
            let web = Self::new()?;
            unsafe { web.view.loadRequest(&NSURLRequest::requestWithURL(&url)) };
            Some(web)
        }

        fn run(&self, js: &str) {
            let js = NSString::from_str(js);
            unsafe { self.view.evaluateJavaScript_completionHandler(&js, None) };
        }

        pub fn play(&self) {
            self.status.borrow_mut().playing = true;
            self.run("var v=document.querySelector('video,audio');window.A&&A.play?A.play():v&&v.play();0");
        }

        pub fn pause(&self) {
            self.status.borrow_mut().playing = false;
            self.run("var v=document.querySelector('video,audio');window.A&&A.pause?A.pause():v&&v.pause();0");
        }

        pub fn seek(&self, t: f64) {
            self.status.borrow_mut().time = t;
            self.run(&format!("var v=document.querySelector('video,audio');window.A&&A.seek?A.seek({t}):v&&(v.currentTime={t});0"));
        }

        pub fn volume(&self, volume: f32) {
            self.run(&format!("V={volume};var v=document.querySelector('video,audio');window.A&&A.volume?A.volume({volume}):v&&(v.volume={volume});0"));
        }

        pub fn speed(&self, speed: f32) {
            self.run(&format!("var v=document.querySelector('video,audio');window.A&&A.speed?A.speed({speed}):v&&(v.playbackRate={speed});0"));
        }

        pub fn status(&self) -> Status {
            self.status.borrow().clone()
        }

        /// Просит у страницы свежее состояние, не чаще трёх раз в секунду.
        pub fn ask(&self) {
            if self.asked.get().is_some_and(|t| t.elapsed().as_millis() < 300) {
                return;
            }
            self.asked.set(Some(Instant::now()));
            let status = self.status.clone();
            let block = RcBlock::new(move |answer: *mut AnyObject, _: *mut NSError| {
                let answer = unsafe { answer.as_ref() };
                if let Some(text) = answer.and_then(|a| a.downcast_ref::<NSString>()) {
                    *status.borrow_mut() = parse_status(&text.to_string());
                }
            });
            let js = NSString::from_str(ASK);
            unsafe {
                self.view
                    .evaluateJavaScript_completionHandler(&js, Some(&block))
            };
        }

        /// Ставит страницу внутрь окна с этим заголовком. Место в точках,
        /// считая сверху.
        pub fn attach(&self, title: &str, x: f64, y: f64, w: f64, h: f64) {
            let Some(mtm) = MainThreadMarker::new() else {
                return;
            };
            let windows = NSApplication::sharedApplication(mtm).windows();
            let window = windows.iter().find(|w| w.title().to_string() == title);
            let Some(parent) = window.and_then(|w| w.contentView()) else {
                return;
            };
            let view: &NSView = &self.view;
            let inside = unsafe { view.superview() }.is_some_and(|s| s == parent);
            if !inside {
                parent.addSubview(view);
                self.place.set(None);
            }
            let y = if parent.isFlipped() {
                y
            } else {
                parent.bounds().size.height - y - h
            };
            let place = NSRect::new(NSPoint::new(x, y), NSSize::new(w, h));
            if self.place.replace(Some(place)) != Some(place) {
                view.setFrame(place);
            }
        }
    }

    impl Drop for Web {
        fn drop(&mut self) {
            // пустая страница обрывает звук сразу
            unsafe {
                self.view.stopLoading();
                self.view
                    .loadHTMLString_baseURL(&NSString::from_str(""), None);
            }
            self.view.removeFromSuperview();
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod system {
    use super::{Embed, Status};
    pub struct Web;
    impl Web {
        pub fn service(_: &Embed, _: f32) -> Option<Self> {
            None
        }
        pub fn page(_: &str) -> Option<Self> {
            None
        }
        pub fn play(&self) {}
        pub fn pause(&self) {}
        pub fn seek(&self, _: f64) {}
        pub fn volume(&self, _: f32) {}
        pub fn speed(&self, _: f32) {}
        pub fn status(&self) -> Status {
            Status::default()
        }
        pub fn ask(&self) {}
        pub fn attach(&self, _: &str, _: f64, _: f64, _: f64, _: f64) {}
    }
}

pub use system::Web;

#[cfg(test)]
mod tests {
    use super::*;

    fn yt(link: &str) -> (String, String, u32) {
        match embed(Path::new(link)) {
            Some(Embed::YouTube { video, list, start }) => (video, list, start),
            other => panic!("{link}: {other:?}"),
        }
    }

    #[test]
    fn youtube_links() {
        let id = "aqz-KE-bpKQ";
        for link in [
            "https://www.youtube.com/watch?v=aqz-KE-bpKQ",
            "https://youtu.be/aqz-KE-bpKQ?si=abc",
            "https://m.youtube.com/watch?app=desktop&v=aqz-KE-bpKQ",
            "https://youtube.com/shorts/aqz-KE-bpKQ",
            "https://www.youtube.com/live/aqz-KE-bpKQ?feature=share",
            "https://music.youtube.com/watch?v=aqz-KE-bpKQ",
        ] {
            assert_eq!(yt(link), (id.into(), String::new(), 0), "{link}");
        }
        assert_eq!(yt("https://youtu.be/aqz-KE-bpKQ?t=1m30s").2, 90);
        assert_eq!(yt("https://www.youtube.com/playlist?list=PL123").1, "PL123");
        // чужой код в номере ролика не проходит
        assert_eq!(embed(Path::new("https://youtu.be/a';alert(1)//")), None);
        assert_eq!(embed(Path::new("https://www.youtube.com/@channel")), None);
    }

    #[test]
    fn other_services() {
        let get = |l: &str| embed(Path::new(l));
        assert_eq!(get("https://vimeo.com/76979871"), Some(Embed::Vimeo("76979871".into())));
        assert_eq!(
            get("https://vimeo.com/76979871/abc123"),
            Some(Embed::Vimeo("76979871?h=abc123".into()))
        );
        assert_eq!(get("https://www.twitch.tv/nasa"), Some(Embed::Twitch("channel:\"nasa\"".into())));
        for (link, part) in [
            ("https://rutube.ru/video/0123456789abcdef0123456789abcdef/", "embed/0123456789abcdef"),
            ("https://vk.com/video-123_456", "oid=-123&id=456"),
            ("https://vkvideo.ru/video-123_456?list=1", "oid=-123&id=456"),
            ("https://vk.com/feed?z=video-123_456%2Fabc", "oid=-123&id=456"),
            ("https://www.dailymotion.com/video/x8abcd", "video=x8abcd"),
        ] {
            match get(link) {
                Some(Embed::Frame(_, url)) => assert!(url.contains(part), "{url}"),
                other => panic!("{link}: {other:?}"),
            }
        }
        assert_eq!(get("https://example.com/video.mp4"), None);
    }

    #[test]
    fn pasted_text() {
        let found = find_links("смотри: youtu.be/aqz-KE-bpKQ и <https://example.com/a.mp3>, и/или 1/2");
        assert_eq!(
            found,
            [
                PathBuf::from("https://youtu.be/aqz-KE-bpKQ"),
                PathBuf::from("https://example.com/a.mp3")
            ]
        );
        assert!(!is_link(Path::new("/Users/me/http.mp3")));
    }

    #[test]
    fn page_answers() {
        let s = parse_status(r#"{"p":true,"t":12.5,"d":60,"n":" Имя ","e":false,"x":0}"#);
        assert!(s.known && s.playing && s.time == 12.5 && s.title == "Имя");
        assert!(!parse_status(r#"{"u":1}"#).known);
        assert!(!parse_status("мусор").known);
    }
}
