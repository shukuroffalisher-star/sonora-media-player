//! Видео и редкие аудиоформаты через установленный ffmpeg.
//! Он работает отдельным процессом и отдаёт готовые кадры и звук.

use eframe::egui::{Color32, ColorImage};
use crate::settings::LANGUAGES;
use crate::web::is_link;
use rodio::source::SeekError;
use rodio::{ChannelCount, Sample, SampleRate, Source};
use serde_json::Value;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdout, Command, Stdio};
use std::sync::{Arc, RwLock};
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering::Relaxed};
use std::sync::mpsc::{Receiver, TryRecvError, sync_channel};
use std::time::{Duration, Instant};

const RATE: u32 = 48000;

/// У приложения, запущенного из Finder, нет путей терминала, поэтому
/// ищем рядом с собой и в обычных местах Homebrew.
fn tool(name: &str) -> Option<PathBuf> {
    let beside = std::env::current_exe()
        .ok()
        .and_then(|e| Some(e.parent()?.to_path_buf()));
    let path = std::env::var_os("PATH").unwrap_or_default();
    beside
        .into_iter()
        .chain(["/opt/homebrew/bin".into(), "/usr/local/bin".into()])
        .chain(std::env::split_paths(&path))
        .map(|dir| dir.join(name))
        .find(|p| p.is_file())
}

fn command(name: &str) -> Option<Command> {
    static TOOLS: OnceLock<[Option<PathBuf>; 2]> = OnceLock::new();
    let [ffmpeg, ffprobe] = TOOLS.get_or_init(|| [tool("ffmpeg"), tool("ffprobe")]);
    let path = if name == "ffprobe" { ffprobe } else { ffmpeg };
    let mut c = Command::new(path.as_ref()?);
    c.args(["-v", "error"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    Some(c)
}

pub fn available() -> bool {
    command("ffmpeg").is_some() && command("ffprobe").is_some()
}

/// Настройки, которые нужны декодеру. Общие для всех потоков.
#[derive(Clone, Debug, PartialEq)]
pub struct Prefs {
    pub hardware: bool,
    pub deinterlace: bool,
    pub picture: [f32; 4],
    pub agent: String,
    pub proxy: String,
    pub timeout: u32,
    pub sound_language: String,
    pub encoding: String,
}

static PREFS: RwLock<Prefs> = RwLock::new(Prefs {
    hardware: true,
    deinterlace: false,
    picture: [0.0, 1.0, 1.0, 1.0],
    agent: String::new(),
    proxy: String::new(),
    timeout: 15,
    sound_language: String::new(),
    encoding: String::new(),
});

pub fn prefs() -> Prefs {
    PREFS.read().unwrap().clone()
}

pub fn set_prefs(new: Prefs) {
    *PREFS.write().unwrap() = new;
}

/// Номер дорожки на выбранном языке. Названия выглядят как «1. Дубляж, rus».
pub fn track_in(names: &[String], language: &str) -> Option<usize> {
    let (_, codes) = LANGUAGES.iter().find(|l| l.0 == language)?;
    names.iter().position(|name| {
        let code = name.rsplit([',', '.']).next().unwrap_or("").trim();
        codes.iter().any(|c| code.eq_ignore_ascii_case(c))
    })
}

/// Добавляет вход. Имя файла, начинающееся с «-» или похожее на протокол,
/// ffmpeg понял бы неверно, поэтому у файлов протокол указан явно.
fn input(c: &mut Command, path: &Path, from: f64) {
    if from > 0.0 {
        c.args(["-ss", &from.to_string()]);
    }
    if !is_link(path) {
        let mut s = std::ffi::OsString::from("file:");
        s.push(path);
        c.arg("-i").arg(s);
        return;
    }
    if path.to_string_lossy().starts_with("http") {
        // сеть бывает неровной: ждём недолго и переподключаемся
        let p = prefs();
        c.args(["-rw_timeout", &format!("{}000000", p.timeout), "-reconnect", "1"]);
        if !p.agent.is_empty() {
            c.args(["-user_agent", &p.agent]);
        }
        if !p.proxy.is_empty() {
            c.args(["-http_proxy", &p.proxy]);
        }
        c.args(["-reconnect_streamed", "1", "-reconnect_delay_max", "5"]);
    }
    c.arg("-i").arg(path);
}

#[derive(Clone, Debug, PartialEq)]
pub struct Info {
    pub title: Option<String>,
    pub artist: String,
    pub album: String,
    /// Названия звуковых дорожек и встроенных субтитров.
    pub sounds: Vec<String>,
    pub subtitles: Vec<String>,
    pub duration: f64,
    pub has_audio: bool,
    pub video: Option<VideoInfo>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct VideoInfo {
    /// Размер кадра, который мы просим у ffmpeg.
    pub width: usize,
    pub height: usize,
    pub fps: f64,
    pub hdr: bool,
    /// Формат кадра на видеочипе, если он умеет этот кодек.
    pub chip: Option<&'static str>,
    /// Номер дорожки среди видео.
    pub track: usize,
    /// Играть по кругу.
    pub looped: bool,
}

pub fn probe(path: &Path) -> Result<Info, String> {
    let mut c = command("ffprobe").ok_or("внутри приложения не хватает ffmpeg, скачайте Sonora заново")?;
    c.args(["-show_streams", "-show_format", "-of", "json"]);
    input(&mut c, path, 0.0);
    let out = c.stderr(Stdio::piped()).output().map_err(|e| e.to_string())?;
    let json: Value = serde_json::from_slice(&out.stdout).map_err(|_| "файл не распознан")?;
    parse_probe(&json).ok_or_else(|| {
        if is_link(path) {
            link_problem(&String::from_utf8_lossy(&out.stderr)).into()
        } else {
            "в файле нет звука и видео".into()
        }
    })
}

/// Ссылка рабочая, но это страница, а не сам файл.
pub const IS_PAGE: &str = "это страница сайта";

fn link_problem(log: &str) -> &'static str {
    let has = |words: &[&str]| words.iter().any(|w| log.contains(w));
    if has(&["returned 404", "returned 410"]) {
        "по этой ссылке ничего нет"
    } else if has(&["resolve hostname", "nodename", "Network is", "No route"]) {
        "сайт не найден, проверьте ссылку и интернет"
    } else if has(&["TLS/SSL", "certificate"]) {
        "у сайта проблема с сертификатом, соединение не защищено"
    } else if has(&["timed out", "refused", "Input/output error"]) {
        "сайт не отвечает"
    } else {
        IS_PAGE
    }
}

fn parse_probe(json: &Value) -> Option<Info> {
    let number = |v: &Value| v.as_f64().or_else(|| v.as_str()?.parse().ok());
    let ratio = |v: &Value, sep: char| {
        let (a, b) = v.as_str()?.split_once(sep)?;
        let r = a.parse::<f64>().ok()? / b.parse::<f64>().ok()?;
        (r.is_finite() && r > 0.0).then_some(r)
    };
    let streams = json["streams"].as_array()?;
    let stream = matches!(json["format"]["format_name"].as_str(), Some("hls" | "dash"));
    let has_audio = streams.iter().any(|s| s["codec_type"] == "audio");
    let video = streams
        .iter()
        .filter(|s| s["codec_type"] == "video")
        .enumerate()
        // обложка внутри файла тоже числится видео
        .filter(|(_, s)| s["disposition"]["attached_pic"] != 1)
        // в потоке одно и то же лежит в разном качестве: берём лучшее до 1080p
        .max_by_key(|(i, s)| {
            let size = s["height"].as_u64().filter(|h| stream && *h <= 1080);
            (size.unwrap_or(0), std::cmp::Reverse(*i))
        })
        .and_then(|(track, s)| {
            let mut w = number(&s["width"])? * ratio(&s["sample_aspect_ratio"], ':').unwrap_or(1.0);
            let mut h = number(&s["height"])?;
            let turn = s["side_data_list"]
                .as_array()
                .and_then(|l| l.iter().find_map(|d| number(&d["rotation"])))
                .unwrap_or(0.0);
            if turn.abs() % 180.0 == 90.0 {
                (w, h) = (h, w);
            }
            let fit = (1920.0 / w).min(1200.0 / h).min(1.0);
            let even = |x: f64| ((x * fit / 2.0).round() as usize * 2).max(2);
            Some(VideoInfo {
                looped: false,
                track,
                width: even(w),
                height: even(h),
                fps: ratio(&s["avg_frame_rate"], '/')
                    .or_else(|| ratio(&s["r_frame_rate"], '/'))
                    .unwrap_or(25.0)
                    .clamp(1.0, 60.0),
                hdr: matches!(
                    s["color_transfer"].as_str(),
                    Some("smpte2084" | "arib-std-b67")
                ),
                chip: matches!(s["codec_name"].as_str(), Some("h264" | "hevc")).then(|| {
                    if s["pix_fmt"].as_str().is_some_and(|f| f.contains("10")) {
                        "p010"
                    } else {
                        "nv12"
                    }
                }),
            })
        });
    // у OGG и Opus подписи лежат в дорожке, а регистр у всех разный
    let tag = |names: &[&str]| {
        let places = std::iter::once(&json["format"]).chain(streams);
        places
            .filter_map(|p| p["tags"].as_object())
            .flat_map(|tags| {
                names.iter().filter_map(|n| {
                    let (_, v) = tags.iter().find(|(k, _)| k.eq_ignore_ascii_case(n))?;
                    v.as_str().map(|v| v.trim().to_owned())
                })
            })
            .find(|v| !v.is_empty())
    };
    let names = |kind: &str| -> Vec<String> {
        streams
            .iter()
            .filter(|s| s["codec_type"] == kind)
            .enumerate()
            .map(|(i, s)| {
                let tags = &s["tags"];
                let parts = [&tags["title"], &tags["language"]];
                let parts: Vec<_> = parts.iter().filter_map(|t| t.as_str()).collect();
                match parts.is_empty() {
                    true => format!("Дорожка {}", i + 1),
                    false => format!("{}. {}", i + 1, parts.join(", ")),
                }
            })
            .collect()
    };
    let title = tag(&["icy-name", "title"]);
    (has_audio || video.is_some()).then(|| Info {
        title,
        artist: tag(&["artist", "album_artist"]).unwrap_or_default(),
        album: tag(&["album"]).unwrap_or_default(),
        sounds: names("audio"),
        subtitles: names("subtitle"),
        duration: number(&json["format"]["duration"]).unwrap_or(0.0),
        has_audio,
        video,
    })
}

impl VideoInfo {
    /// Кадр под ширину окна в пикселях: лишние пиксели только греют процессор.
    pub fn fitted(&self, pixels: f32) -> Self {
        let scale = (f64::from(pixels) / self.width as f64).min(1.0);
        let even = |x: usize| ((x as f64 * scale / 2.0).ceil() as usize * 2).max(2);
        VideoInfo {
            width: even(self.width),
            height: even(self.height),
            ..self.clone()
        }
    }
}

/// Процесс, который гарантированно завершается вместе с владельцем.
struct Process(Child);

impl Process {
    fn spawn(mut c: Command) -> Result<(Self, ChildStdout), String> {
        let mut child = c.spawn().map_err(|e| e.to_string())?;
        let out = child.stdout.take().ok_or("нет вывода ffmpeg")?;
        Ok((Process(child), out))
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// Сколько звука реально отдано: по этим часам идёт видео.
#[derive(Default)]
pub struct Clock {
    base: AtomicU64,
    frames: AtomicU64,
    rate: AtomicU32,
}

impl Clock {
    pub fn seconds(&self) -> f64 {
        f64::from_bits(self.base.load(Relaxed)) + self.frames.load(Relaxed) as f64 / f64::from(self.rate.load(Relaxed).max(1))
    }
    pub fn tick(&self) {
        self.frames.fetch_add(1, Relaxed);
    }
    pub fn set_rate(&self, rate: u32) {
        self.rate.store(rate, Relaxed);
    }
    pub fn set(&self, seconds: f64) {
        self.frames.store(0, Relaxed);
        self.base.store(seconds.to_bits(), Relaxed);
    }
}

fn read_samples(out: &mut impl Read, frames: usize, channels: usize) -> Option<Vec<f32>> {
    let mut bytes = Vec::with_capacity(frames * channels * 4);
    out.take((frames * channels * 4) as u64)
        .read_to_end(&mut bytes)
        .ok()?;
    let samples: Vec<f32> = bytes
        .chunks_exact(4 * channels)
        .flat_map(|frame| frame.chunks_exact(4))
        .map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]]))
        .collect();
    (!samples.is_empty()).then_some(samples)
}

/// Скорость и звуковая дорожка. Меняются на ходу.
pub struct Tuning {
    speed: AtomicU32,
    pub track: AtomicUsize,
}

impl Default for Tuning {
    fn default() -> Self {
        Tuning {
            speed: AtomicU32::new(1f32.to_bits()),
            track: AtomicUsize::new(0),
        }
    }
}

impl Tuning {
    pub fn speed(&self) -> f32 {
        f32::from_bits(self.speed.load(Relaxed))
    }
    pub fn set_speed(&self, speed: f32) {
        self.speed.store(speed.to_bits(), Relaxed);
    }
}

pub struct Sound {
    tuning: Arc<Tuning>,
    path: PathBuf,
    info: Info,
    clock: Arc<Clock>,
    incoming: Receiver<Vec<f32>>,
    chunk: Vec<f32>,
    at: usize,
    /// Осталось отдать тишины, пока ffmpeg не прислал данные.
    silence: u8,
}

impl Sound {
    pub fn open(
        path: &Path,
        info: Info,
        tuning: Arc<Tuning>,
    ) -> Result<(Self, Arc<Clock>), String> {
        let clock = Arc::new(Clock::default());
        let sound = Sound {
            incoming: Self::start(path, &info, 0.0, &tuning, &clock)?,
            tuning,
            path: path.into(),
            info,
            clock: clock.clone(),
            chunk: Vec::new(),
            at: 0,
            silence: 0,
        };
        Ok((sound, clock))
    }

    fn start(
        path: &Path,
        info: &Info,
        from: f64,
        tuning: &Tuning,
        clock: &Clock,
    ) -> Result<Receiver<Vec<f32>>, String> {
        // часы считают время файла: при скорости 2 одна секунда звука это две
        let speed = tuning.speed();
        clock.set_rate((RATE as f32 / speed).round() as u32);
        let mut filters = Vec::new();
        let mut c = command("ffmpeg").ok_or("нужен ffmpeg")?;
        if info.has_audio {
            input(&mut c, path, from);
            let last = info.sounds.len().saturating_sub(1);
            let track = tuning.track.load(Relaxed).min(last);
            c.args(["-map", &format!("0:a:{track}"), "-vn"]);
        } else {
            // видео без звука: тишина нужна, чтобы шли часы
            c.args(["-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo"]);
        }
        if info.duration > 0.0 {
            // дополняем тишиной, если звук короче видео
            filters.push("aresample=async=1:first_pts=0".to_owned());
        }
        if speed != 1.0 && info.has_audio {
            filters.push(format!("atempo={speed}"));
        }
        if info.duration > 0.0 {
            filters.push("apad".into());
        }
        if !filters.is_empty() {
            c.args(["-af", &filters.join(",")]);
        }
        if info.duration > 0.0 {
            let left = (info.duration - from) / f64::from(speed);
            c.args(["-t", &left.max(0.05).to_string()]);
        }
        c.args(["-ac", "2", "-ar", "48000", "-f", "f32le", "-"]);
        let (process, mut out) = Process::spawn(c)?;
        let (send, receive) = sync_channel(if is_link(path) { 120 } else { 24 });
        std::thread::spawn(move || {
            let _process = process;
            while let Some(chunk) = read_samples(&mut out, 2048, 2) {
                if send.send(chunk).is_err() {
                    break;
                }
            }
        });
        Ok(receive)
    }
}

impl Iterator for Sound {
    type Item = Sample;

    fn next(&mut self) -> Option<Sample> {
        if self.silence > 0 {
            self.silence -= 1;
            return Some(0.0);
        }
        if self.at == self.chunk.len() {
            match self.incoming.try_recv() {
                Ok(chunk) => (self.chunk, self.at) = (chunk, 0),
                Err(TryRecvError::Empty) => {
                    self.silence = 1; // второй канал той же пары
                    return Some(0.0);
                }
                Err(TryRecvError::Disconnected) => return None,
            }
        }
        let sample = self.chunk[self.at];
        self.at += 1;
        if self.at % 2 == 0 {
            self.clock.tick();
        }
        Some(sample)
    }
}

impl Source for Sound {
    fn current_span_len(&self) -> Option<usize> {
        None
    }
    fn channels(&self) -> ChannelCount {
        ChannelCount::new(2).expect("не ноль")
    }
    fn sample_rate(&self) -> SampleRate {
        SampleRate::new(RATE).expect("не ноль")
    }
    fn total_duration(&self) -> Option<Duration> {
        Duration::try_from_secs_f64(self.info.duration).ok()
    }
    fn try_seek(&mut self, pos: Duration) -> Result<(), SeekError> {
        let from = pos.as_secs_f64();
        self.incoming = Self::start(&self.path, &self.info, from, &self.tuning, &self.clock)
            .map_err(|e| SeekError::Other(Arc::new(std::io::Error::other(e))))?;
        (self.chunk, self.at, self.silence) = (Vec::new(), 0, 0);
        self.clock.set(from);
        Ok(())
    }
}

/// Громкость по времени для волны; частота понижена, чтобы было быстро.
pub fn levels(path: &Path, cancel: &AtomicBool) -> Option<Vec<f32>> {
    let mut c = command("ffmpeg")?;
    input(&mut c, path, 0.0);
    c.args([
        "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "8000", "-f", "f32le", "-",
    ]);
    let (_process, mut out) = Process::spawn(c).ok()?;
    let mut levels = Vec::new();
    while let Some(s) = read_samples(&mut out, 800, 1) {
        if cancel.load(Relaxed) {
            return None;
        }
        levels.push((s.iter().map(|x| x * x).sum::<f32>() / s.len() as f32).sqrt());
    }
    Some(levels)
}

/// Звуковая карта забирает звук порциями, и часы идут рывками. Между
/// порциями время досчитываем сами и плавно подтягиваем к звуку.
#[derive(Default)]
pub struct SmoothClock {
    time: f64,
    last: Option<Instant>,
}

impl SmoothClock {
    pub fn tick(&mut self, sound: f64, playing: bool, speed: f32) -> f64 {
        let passed = self.last.replace(Instant::now()).map(|t| t.elapsed());
        self.step(sound, playing, passed.map_or(0.0, |d| d.as_secs_f64() * f64::from(speed)))
    }

    fn step(&mut self, sound: f64, playing: bool, passed: f64) -> f64 {
        self.time += passed;
        let error = sound - self.time;
        if !playing || error.abs() > 0.12 {
            self.time = sound;
        } else {
            self.time += error * 0.05;
        }
        self.time
    }
}

pub struct Frame {
    pub time: f64,
    pub image: ColorImage,
}

/// Поток кадров начиная с заданного места.
pub struct Frames {
    incoming: Receiver<Frame>,
    waiting: Option<Frame>,
}

impl Frames {
    pub fn start(path: &Path, v: &VideoInfo, from: f64) -> Result<Self, String> {
        let prefs = prefs();
        let picture = Picture::new(prefs.picture);
        // без видеочипа и с чересстрочным видео считает процессор
        let chip = v.chip.filter(|_| prefs.hardware && !prefs.deinterlace);
        let first = Self::spawn(path, v, from, chip)?;
        let (path, v) = (path.to_path_buf(), v.clone());
        let (send, incoming) = sync_channel(4);
        std::thread::spawn(move || {
            let mut source = Some(first);
            let mut fallback = chip.is_some();
            let mut i = 0u64;
            while let Some((_process, out)) = &mut source {
                // читаем сразу в пиксели картинки, без промежуточной копии
                let mut pixels = vec![Color32::BLACK; v.width * v.height];
                if out.read_exact(bytemuck::cast_slice_mut(&mut pixels)).is_err() {
                    if i > 0 || !fallback {
                        break;
                    }
                    // видеочип не взял этот файл: считаем на процессоре
                    fallback = false;
                    source = Self::spawn(&path, &v, from, None).ok();
                    continue;
                }
                if let Some(p) = &picture {
                    p.apply(&mut pixels);
                }
                let time = from + i as f64 / v.fps;
                let image = ColorImage::new([v.width, v.height], pixels);
                if send.send(Frame { time, image }).is_err() {
                    break;
                }
                i += 1;
            }
        });
        Ok(Frames {
            incoming,
            waiting: None,
        })
    }

    fn spawn(
        path: &Path,
        v: &VideoInfo,
        from: f64,
        chip: Option<&str>,
    ) -> Result<(Process, ChildStdout), String> {
        let mut c = command("ffmpeg").ok_or("нужен ffmpeg")?;
        let mut filter = format!("scale={}:{}:flags=bilinear,format=rgba", v.width, v.height);
        if let Some(format) = chip {
            // уменьшение на видеочипе в разы дешевле, чем на процессоре
            c.args(["-hwaccel_output_format", "videotoolbox_vld"]);
            // HDR без пересчёта цвета выглядит серым и блёклым
            let color = if v.hdr {
                ":color_matrix=bt709:color_primaries=bt709:color_transfer=bt709"
            } else {
                ""
            };
            filter = format!(
                "scale_vt=w={}:h={}{color},hwdownload,format={format},{filter}",
                v.width, v.height
            );
        }
        let prefs = prefs();
        if prefs.hardware {
            c.args(["-hwaccel", "videotoolbox"]);
        }
        if prefs.deinterlace && chip.is_none() {
            filter = format!("bwdif=mode=send_frame:deint=interlaced,{filter}");
        }
        if v.looped {
            c.args(["-stream_loop", "-1"]);
        }
        input(&mut c, path, from);
        c.args(["-map", &format!("0:v:{}", v.track), "-an", "-sn", "-vf", &filter])
            .args(["-fps_mode", "cfr", "-r", &v.fps.to_string()])
            .args(["-f", "rawvideo", "-"]);
        Process::spawn(c)
    }

    pub fn is_waiting(&self) -> bool {
        self.waiting.is_none()
    }

    /// Через сколько секунд понадобится следующий кадр.
    pub fn next_in(&self, now: f64) -> f64 {
        self.waiting.as_ref().map_or(0.02, |f| f.time - now)
    }

    /// Самый свежий кадр, который пора показать. Опоздавшие пропускаются.
    pub fn take(&mut self, now: f64) -> Option<Frame> {
        let mut show = None;
        loop {
            if self.waiting.is_none() {
                self.waiting = self.incoming.try_recv().ok();
            }
            match &self.waiting {
                Some(f) if f.time <= now + 0.004 => show = self.waiting.take(),
                _ => return show,
            }
        }
    }
}

/// Яркость, контраст, гамма и насыщенность.
struct Picture {
    table: [u8; 256],
    saturation: f32,
}

impl Picture {
    fn new([brightness, contrast, saturation, gamma]: [f32; 4]) -> Option<Self> {
        if [brightness, contrast, saturation, gamma] == [0.0, 1.0, 1.0, 1.0] {
            return None;
        }
        let table = std::array::from_fn(|i| {
            let v = (i as f32 / 255.0).powf(1.0 / gamma.max(0.1));
            let v = (v - 0.5) * contrast + 0.5 + brightness;
            (v.clamp(0.0, 1.0) * 255.0).round() as u8
        });
        Some(Picture { table, saturation })
    }

    fn apply(&self, pixels: &mut [Color32]) {
        for pixel in pixels {
            let [mut r, mut g, mut b] = [pixel.r(), pixel.g(), pixel.b()];
            if self.saturation != 1.0 {
                let gray = 0.299 * f32::from(r) + 0.587 * f32::from(g) + 0.114 * f32::from(b);
                // приведение к u8 само обрезает лишнее
                let mix = |v: u8| (gray + (f32::from(v) - gray) * self.saturation) as u8;
                (r, g, b) = (mix(r), mix(g), mix(b));
            }
            let t = |v: u8| self.table[usize::from(v)];
            *pixel = Color32::from_rgb(t(r), t(g), t(b));
        }
    }
}

/// Один маленький кадр для подсказки над полосой перемотки.
pub fn still(path: &Path, v: &VideoInfo, at: f64) -> Option<ColorImage> {
    let small = v.fitted(320.0);
    let mut c = command("ffmpeg")?;
    c.args(["-skip_frame", "nokey"]);
    input(&mut c, path, at);
    let filter = format!("scale={}:{}:flags=area,format=rgba", small.width, small.height);
    c.args(["-map", &format!("0:v:{}", v.track), "-frames:v", "1", "-vf", &filter]);
    let out = c.args(["-f", "rawvideo", "-"]).output().ok()?.stdout;
    let size = [small.width, small.height];
    (out.len() == size[0] * size[1] * 4).then(|| ColorImage::from_rgba_unmultiplied(size, &out))
}

#[derive(Clone, Debug, PartialEq)]
pub struct Subtitle {
    pub from: f64,
    pub to: f64,
    pub text: String,
}

/// Откуда брать субтитры.
#[derive(Clone, Debug, Default, PartialEq)]
pub enum SubtitleSource {
    /// Файл рядом с фильмом, а если его нет, первая дорожка фильма.
    #[default]
    Auto,
    Track(usize),
    File(PathBuf),
}

pub fn subtitles(path: &Path, source: &SubtitleSource) -> Vec<Subtitle> {
    if is_link(path) && *source == SubtitleSource::Auto {
        return Vec::new(); // пришлось бы скачать весь фильм
    }
    let beside = ["srt", "ass", "ssa", "vtt"]
        .iter()
        .map(|e| path.with_extension(e))
        .find(|p| p.is_file());
    let (file, track) = match source {
        SubtitleSource::Auto => (beside.unwrap_or_else(|| path.into()), 0),
        SubtitleSource::Track(i) => (path.into(), *i),
        SubtitleSource::File(f) => (f.clone(), 0),
    };
    let Some(mut c) = command("ffmpeg") else {
        return Vec::new();
    };
    // старые субтитры часто не в UTF-8
    let own = prefs().encoding;
    let encoding = if !own.is_empty() {
        Some(own)
    } else {
        let bytes = if file == path { Vec::new() } else { std::fs::read(&file).unwrap_or_default() };
        let marked = bytes.starts_with(&[0xff, 0xfe]) || bytes.starts_with(&[0xfe, 0xff]);
        (!marked && std::str::from_utf8(&bytes).is_err()).then(|| "CP1251".to_owned())
    };
    if let Some(encoding) = encoding.filter(|_| file != path) {
        c.args(["-sub_charenc", &encoding]);
    }
    input(&mut c, &file, 0.0);
    c.args(["-map", &format!("0:s:{track}"), "-f", "srt", "-"]);
    let out = c.output().map(|o| o.stdout).unwrap_or_default();
    parse_srt(&String::from_utf8_lossy(&out))
}

/// Обложка из самого файла или картинка из его папки.
pub fn cover(path: &Path) -> Option<ColorImage> {
    const SIDE: usize = 180;
    let folder = path.parent()?;
    let images = ["cover.jpg", "folder.jpg", "cover.png", "front.jpg"];
    let images = images.iter().map(|n| folder.join(n)).filter(|p| p.is_file());
    std::iter::once(path.to_path_buf()).chain(images).find_map(|file| {
        let mut c = command("ffmpeg")?;
        input(&mut c, &file, 0.0);
        let filter = format!(
            "scale={SIDE}:{SIDE}:force_original_aspect_ratio=increase:flags=area,crop={SIDE}:{SIDE},format=rgba"
        );
        c.args(["-map", "0:v:0", "-frames:v", "1", "-vf", &filter, "-f", "rawvideo", "-"]);
        let out = c.output().ok()?.stdout;
        (out.len() == SIDE * SIDE * 4)
            .then(|| ColorImage::from_rgba_unmultiplied([SIDE, SIDE], &out))
    })
}

/// Маленькая картинка сцены.
pub fn picture(path: &Path) -> Option<ColorImage> {
    let (w, h) = (320, 180);
    let mut c = command("ffmpeg")?;
    input(&mut c, path, 0.0);
    let filter = format!("scale={w}:{h}:flags=area,format=rgba");
    let out = c.args(["-frames:v", "1", "-vf", &filter, "-f", "rawvideo", "-"]).output().ok()?.stdout;
    (out.len() == w * h * 4).then(|| ColorImage::from_rgba_unmultiplied([w, h], &out))
}

/// Сохраняет кадр в полном размере.
pub fn snapshot(path: &Path, at: f64, to: &Path) -> bool {
    let Some(mut c) = command("ffmpeg") else {
        return false;
    };
    input(&mut c, path, at);
    c.args(["-map", "0:v:0", "-frames:v", "1", "-update", "1", "-y"]).arg(to);
    c.status().is_ok_and(|s| s.success())
}

fn parse_srt(text: &str) -> Vec<Subtitle> {
    let seconds = |s: &str| -> Option<f64> {
        let mut total = 0.0;
        for part in s.trim().split(':') {
            total = total * 60.0 + part.replace(',', ".").parse::<f64>().ok()?;
        }
        Some(total)
    };
    // теги <i> и {\an8} на экране не нужны
    let clean = |line: &str| {
        let mut depth = 0;
        line.chars()
            .filter(|c| match c {
                '<' | '{' => {
                    depth += 1;
                    false
                }
                '>' | '}' if depth > 0 => {
                    depth -= 1;
                    false
                }
                _ => depth == 0,
            })
            .collect::<String>()
    };
    text.replace('\r', "")
        .split("\n\n")
        .filter_map(|block| {
            let mut lines = block.lines().skip_while(|l| !l.contains("-->"));
            let (from, to) = lines.next()?.split_once("-->")?;
            let text = lines.map(clean).collect::<Vec<_>>().join("\n");
            Some(Subtitle {
                from: seconds(from)?,
                to: seconds(to)?,
                text: text.trim().to_owned(),
            })
        })
        .filter(|s| !s.text.is_empty())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn probe_rotated_phone_video() {
        let info = parse_probe(&json!({
            "format": {"duration": "12.5"},
            "streams": [
                {"codec_type": "audio"},
                {"codec_type": "video", "width": 3840, "height": 2160,
                 "avg_frame_rate": "30000/1001", "color_transfer": "arib-std-b67",
                 "side_data_list": [{"rotation": -90}]}
            ]
        }))
        .unwrap();
        let v = info.video.unwrap();
        assert_eq!((info.duration, info.has_audio), (12.5, true));
        assert_eq!((v.width, v.height, v.hdr), (676, 1200, true));
        assert!((v.fps - 29.97).abs() < 0.01);
    }

    #[test]
    fn picture_settings() {
        assert!(Picture::new([0.0, 1.0, 1.0, 1.0]).is_none());
        let mut p = [Color32::from_rgb(200, 100, 50)];
        Picture::new([0.0, 1.0, 0.0, 1.0]).unwrap().apply(&mut p);
        assert!(p[0].r() == p[0].g() && p[0].g() == p[0].b());
        let mut p = [Color32::from_rgb(255, 0, 128)];
        Picture::new([0.1, 1.0, 1.0, 1.0]).unwrap().apply(&mut p);
        assert_eq!((p[0].r(), p[0].g()), (255, 26));
    }

    #[test]
    fn track_by_language() {
        let names = ["1. Original, eng", "2. Дубляж, rus", "Дорожка 3"].map(String::from);
        assert_eq!(track_in(&names, "Русский"), Some(1));
        assert_eq!(track_in(&names, "Deutsch"), None);
        assert_eq!(track_in(&names, ""), None);
    }

    #[test]
    fn clock_is_smooth() {
        let mut c = SmoothClock::default();
        let mut last = 0.0;
        for i in 1..400 {
            let real = i as f64 * 0.008;
            // звук приходит порциями по 43 мс
            let sound = (real / 0.043).floor() * 0.043;
            let now = c.step(sound, true, 0.008);
            assert!(now > last && now - last < 0.012, "{last} -> {now}");
            assert!((now - real).abs() < 0.05);
            last = now;
        }
        assert_eq!(c.step(30.0, true, 0.008), 30.0);
        assert_eq!(c.step(29.98, false, 0.5), 29.98);
    }

    #[test]
    fn frame_fits_window() {
        let v = VideoInfo { width: 1920, height: 1080, fps: 30.0, hdr: false, chip: None, track: 0, looped: false };
        let small = v.fitted(1520.0);
        assert_eq!((small.width, small.height), (1520, 856));
        assert_eq!(v.fitted(4000.0), v);
    }

    #[test]
    fn srt() {
        let subs = parse_srt(
            "1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Привет</i>\r\n{\\an8}мир\r\n\r\n2\n01:00:00,000 --> 01:00:01,000\nКонец\n",
        );
        assert_eq!(subs.len(), 2);
        assert_eq!((subs[0].from, subs[0].to), (1.5, 3.0));
        assert_eq!(subs[0].text, "Привет\nмир");
        assert_eq!(subs[1].from, 3600.0);
    }

    #[test]
    fn cover_art_is_not_video() {
        let info = parse_probe(&json!({
            "format": {"duration": "3"},
            "streams": [
                {"codec_type": "audio"},
                {"codec_type": "video", "width": 500, "height": 500,
                 "disposition": {"attached_pic": 1}}
            ]
        }))
        .unwrap();
        assert_eq!(info.video, None);
        assert_eq!(parse_probe(&json!({"streams": []})), None);
    }
}
