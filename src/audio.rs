//! Воспроизведение через rodio (на Mac это CoreAudio).

use crate::eq;
use crate::ffmpeg::{self, Clock, Tuning, VideoInfo};
use crate::library::is_video;
use crate::spectrum::{Chain, Tap, Tapped};
use crate::web::{Web, is_link};
use rodio::{Decoder, DeviceSinkBuilder, MixerDeviceSink, Player, Source};
use std::fs::File;
use std::io::Cursor;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

pub struct Audio {
    output: MixerDeviceSink,
    player: Option<Player>,
    pub duration: f64,
    pub tap: Arc<Tap>,
    pub video: Option<VideoInfo>,
    clock: Arc<Clock>,
    chain: Arc<Chain>,
    /// Частота и каналы: встык идут только одинаковые треки.
    format: (u32, u16),
    /// Длительность подготовленного трека и счётчик смен на тот момент.
    prepared: Option<(f64, u32)>,
    can_chain: bool,
    pub equalizer: Arc<eq::Shared>,
    pub tuning: Arc<Tuning>,
    /// Звуковые дорожки и встроенные субтитры открытого файла.
    pub sounds: Vec<String>,
    pub subtitles: Vec<String>,
    /// Вместо файла играет страница сервиса.
    pub web: Option<Web>,
    /// Звуки природы под музыку и файл, из которого они играют.
    nature: Option<(std::path::PathBuf, Player)>,
}

impl Audio {
    pub fn new() -> Result<Self, String> {
        let mut output = DeviceSinkBuilder::open_default_sink().map_err(|e| e.to_string())?;
        output.log_on_drop(false);
        Ok(Audio {
            output,
            player: None,
            duration: 0.0,
            tap: Tap::new(),
            video: None,
            clock: Arc::default(),
            chain: Arc::default(),
            format: (0, 0),
            prepared: None,
            can_chain: false,
            equalizer: Arc::default(),
            tuning: Arc::default(),
            sounds: Vec::new(),
            subtitles: Vec::new(),
            web: None,
            nature: None,
        })
    }

    /// Включает звуки природы по кругу; тишина их выключает.
    pub fn nature(&mut self, file: Option<&Path>, volume: f32) {
        let Some(file) = file.filter(|_| volume > 0.0) else {
            self.nature = None;
            return;
        };
        if self.nature.as_ref().is_none_or(|(now, _)| now != file) {
            self.nature = native(file).ok().map(|(source, _)| {
                let player = Player::connect_new(self.output.mixer());
                player.append(source.buffered().repeat_infinite());
                (file.to_path_buf(), player)
            });
        }
        if let Some((_, player)) = &self.nature {
            player.set_volume(volume);
        }
    }

    /// Названия устройств, на которые можно выводить звук.
    pub fn devices() -> Vec<String> {
        use rodio::cpal::traits::{DeviceTrait, HostTrait};
        let list = rodio::cpal::default_host().output_devices();
        list.into_iter()
            .flatten()
            .filter_map(|d| Some(d.description().ok()?.name().to_owned()))
            .collect()
    }

    /// Переключает вывод. Играющее после этого нужно открыть заново.
    pub fn set_device(&mut self, name: Option<&str>) -> Result<(), String> {
        use rodio::cpal::traits::{DeviceTrait, HostTrait};
        let find = |name: &str| {
            let mut list = rodio::cpal::default_host().output_devices().ok()?;
            list.find(|d| d.description().is_ok_and(|x| x.name() == name))
        };
        let mut output = match name {
            Some(name) => {
                let device = find(name).ok_or("устройство отключено")?;
                let builder = DeviceSinkBuilder::from_device(device).map_err(|e| e.to_string())?;
                builder.open_stream().map_err(|e| e.to_string())?
            }
            None => DeviceSinkBuilder::open_default_sink().map_err(|e| e.to_string())?,
        };
        output.log_on_drop(false);
        self.stop();
        self.nature = None;
        self.output = output;
        Ok(())
    }

    pub fn load(&mut self, path: &Path, volume: f32, paused: bool) -> Result<(), String> {
        self.stop();
        self.tuning.track.store(0, Ordering::Relaxed);
        self.begin(open(path, &self.tuning)?, volume, paused);
        Ok(())
    }

    /// Запускает уже открытое: ссылки открываются заранее в другом потоке.
    pub fn begin(&mut self, opened: Opened, volume: f32, paused: bool) {
        self.stop();
        let player = Player::connect_new(self.output.mixer());
        player.set_volume(volume);
        if paused {
            player.pause();
        }
        self.format = format(&opened.source);
        self.chain = Arc::default();
        // ffmpeg ведёт часы сам, потому что умеет отставать
        let own = opened.clock.is_none().then(Arc::<Clock>::default);
        self.can_chain = own.is_some();
        self.clock = own.clone().or(opened.clock).unwrap_or_default();
        player.append(Tapped::new(
            opened.source,
            self.tap.clone(),
            self.chain.clone(),
            own,
            self.equalizer.clone(),
        ));
        self.player = Some(player);
        self.duration = opened.duration;
        self.video = opened.video;
        (self.sounds, self.subtitles) = (opened.sounds, opened.subtitles);
    }

    /// Меняет скорость, не меняя высоту голоса.
    pub fn set_speed(&mut self, path: &Path, speed: f32, volume: f32) -> Result<(), String> {
        self.tuning.set_speed(speed);
        if let Some(web) = &self.web {
            web.speed(speed);
            return Ok(());
        }
        if self.player.is_none() {
            return Ok(());
        }
        let (at, paused) = (self.position(), !self.is_playing());
        if self.can_chain {
            // свой декодер скорость не меняет, дальше играет ffmpeg
            self.begin(open(path, &self.tuning)?, volume, paused);
        }
        self.seek(at)
    }

    pub fn set_track(&self, track: usize) -> Result<(), String> {
        self.tuning.track.store(track, Ordering::Relaxed);
        self.seek(self.position())
    }

    /// Дальше звук и картинку ведёт страница сервиса.
    pub fn show(&mut self, web: Web) {
        self.stop();
        self.web = Some(web);
    }

    /// Обновляет длительность: у страниц она становится известна не сразу.
    pub fn poll(&mut self) {
        if let Some(web) = &self.web {
            web.ask();
            self.duration = web.status().duration;
        }
    }

    /// Готовит следующий трек, чтобы он начался без паузы.
    pub fn prepare(&mut self, path: &Path) -> bool {
        if !self.can_chain || is_video(path) {
            return false;
        }
        match native(path) {
            Ok((source, duration)) if format(&source) == self.format => {
                self.prepared = Some((duration, self.chain.switched()));
                self.chain.set(Some(source));
                true
            }
            _ => false,
        }
    }

    pub fn forget_prepared(&mut self) {
        self.chain.set(None);
        self.prepared = None;
    }

    /// Подготовленный трек уже заиграл?
    pub fn moved_on(&mut self) -> bool {
        match self.prepared {
            Some((duration, count)) if self.chain.switched() != count => {
                self.duration = duration;
                self.prepared = None;
                true
            }
            _ => false,
        }
    }

    pub fn stop(&mut self) {
        self.web = None;
        self.can_chain = false;
        (self.sounds, self.subtitles) = (Vec::new(), Vec::new());
        self.player = None;
        self.duration = 0.0;
        self.video = None;
        self.prepared = None;
        self.clock = Arc::default();
    }

    pub fn is_loaded(&self) -> bool {
        self.player.is_some() || self.web.is_some()
    }

    pub fn is_playing(&self) -> bool {
        if let Some(web) = &self.web {
            return web.status().playing;
        }
        self.player
            .as_ref()
            .is_some_and(|p| !p.is_paused() && !p.empty())
    }

    pub fn finished(&self) -> bool {
        if let Some(web) = &self.web {
            return web.status().ended;
        }
        self.player.as_ref().is_some_and(|p| p.empty())
    }

    pub fn toggle(&self) {
        if let Some(web) = &self.web {
            if web.status().playing { web.pause() } else { web.play() }
        }
        if let Some(p) = &self.player {
            if p.is_paused() { p.play() } else { p.pause() }
        }
    }

    pub fn position(&self) -> f64 {
        match &self.web {
            Some(web) => web.status().time,
            None => self.clock.seconds(),
        }
    }

    pub fn seek(&self, seconds: f64) -> Result<(), String> {
        if let Some(web) = &self.web {
            web.seek(seconds.clamp(0.0, self.duration.max(0.0)));
        }
        let Some(p) = &self.player else { return Ok(()) };
        let max = if self.duration > 0.0 {
            self.duration
        } else {
            f64::MAX
        };
        p.try_seek(Duration::from_secs_f64(seconds.clamp(0.0, max)))
            .map_err(|e| e.to_string())
    }

    pub fn set_volume(&self, volume: f32) {
        if let Some(web) = &self.web {
            web.volume(volume);
        }
        if let Some(p) = &self.player {
            p.set_volume(volume);
        }
    }
}

fn format(source: &impl Source) -> (u32, u16) {
    (source.sample_rate().get(), source.channels().get())
}

pub struct Opened {
    /// Название из самого файла или радиостанции.
    pub title: Option<String>,
    sounds: Vec<String>,
    subtitles: Vec<String>,
    source: Box<dyn Source + Send>,
    duration: f64,
    video: Option<VideoInfo>,
    clock: Option<Arc<Clock>>,
}

/// Обычную музыку читаем сами, видео и всё незнакомое отдаём ffmpeg.
pub fn open(path: &Path, tuning: &Arc<Tuning>) -> Result<Opened, String> {
    let changed = tuning.speed() != 1.0;
    let native = if (is_video(path) || changed) && ffmpeg::available() {
        Err(String::new())
    } else {
        native(path)
    };
    match native {
        Ok((source, duration)) => Ok(Opened {
            title: None,
            sounds: Vec::new(),
            subtitles: Vec::new(),
            source,
            duration,
            video: None,
            clock: None,
        }),
        Err(_) => {
            let info = ffmpeg::probe(path)?;
            let (duration, video) = (info.duration, info.video.clone());
            let title = info.title.clone();
            let language = ffmpeg::prefs().sound_language;
            if let Some(track) = ffmpeg::track_in(&info.sounds, &language) {
                tuning.track.store(track, Ordering::Relaxed);
            }
            let (sounds, subtitles) = (info.sounds.clone(), info.subtitles.clone());
            let (sound, clock) = ffmpeg::Sound::open(path, info, tuning.clone())?;
            Ok(Opened {
                title,
                sounds,
                subtitles,
                source: Box::new(sound),
                duration,
                video,
                clock: Some(clock),
            })
        }
    }
}

/// Открывает файл и возвращает звук вместе с длительностью в секундах.
fn native(path: &Path) -> Result<(Box<dyn Source + Send>, f64), String> {
    // незнакомые файлы декодер порой «открывает», но звука не даёт
    const OWN: [&str; 8] = ["mp3", "flac", "wav", "ogg", "m4a", "aac", "aif", "aiff"];
    let extension = path.extension().map(|e| e.to_ascii_lowercase());
    let extension = extension.as_deref().and_then(|e| e.to_str()).unwrap_or("");
    let known = OWN.contains(&extension) || (is_video(path) && !ffmpeg::available());
    if is_link(path) || !known {
        return Err("нужен ffmpeg".into());
    }
    let is_aac = extension == "aac";
    if is_aac {
        let (data, duration) = normalize_adts(&std::fs::read(path).map_err(|e| e.to_string())?);
        // Длину в байтах не сообщаем: иначе декодер прикинет длительность
        // по битрейту, ошибётся и не даст перемотать до конца.
        let source = Decoder::builder()
            .with_data(Cursor::new(data))
            .with_seekable(true)
            .build()
            .map_err(|e| e.to_string())?;
        Ok((Box::new(source), duration))
    } else {
        let file = File::open(path).map_err(|e| e.to_string())?;
        let source = Decoder::try_from(file).map_err(|e| e.to_string())?;
        let duration = source.total_duration().map_or(0.0, |d| d.as_secs_f64());
        Ok((Box::new(source), duration))
    }
}

/// Громкость трека по времени, от 0 до 1. Декодирует весь файл, поэтому
/// вызывается в отдельном потоке; `cancel` прерывает работу.
pub fn waveform(path: &Path, cancel: &AtomicBool) -> Option<(Vec<f32>, f32)> {
    const BLOCK: usize = 4096;
    let source = if is_video(path) {
        None
    } else {
        native(path).ok()
    };
    let Some((source, _)) = source else {
        let levels = ffmpeg::levels(path, cancel)?;
        let loud = loudness(&levels);
        return Some((normalize(levels), loud));
    };
    let mut levels = Vec::new();
    let (mut sum, mut count) = (0.0f32, 0);
    for sample in source {
        sum += sample * sample;
        count += 1;
        if count == BLOCK {
            if cancel.load(Ordering::Relaxed) {
                return None;
            }
            levels.push((sum / BLOCK as f32).sqrt());
            (sum, count) = (0.0, 0);
        }
    }
    if count > 0 {
        levels.push((sum / count as f32).sqrt());
    }
    let loud = loudness(&levels);
    Some((normalize(levels), loud))
}

/// Средняя громкость звучащих мест, дБ.
fn loudness(levels: &[f32]) -> f32 {
    let heard = levels.iter().filter(|l| **l > 0.003);
    let (sum, n) = heard.fold((0.0, 0u32), |(s, n), l| (s + l * l, n + 1));
    if n == 0 {
        return -16.0;
    }
    10.0 * (sum / n as f32).log10()
}

/// Поправка, с которой треки звучат одинаково громко.
pub fn leveling(loudness: f32) -> f32 {
    (-16.0 - loudness).clamp(-12.0, 6.0)
}

fn normalize(levels: Vec<f32>) -> Vec<f32> {
    let mut levels = resample(&levels, 1200.min(levels.len()));
    let max = levels.iter().copied().fold(0.0, f32::max);
    if max > 0.0 {
        levels.iter_mut().for_each(|l| *l /= max);
    }
    levels
}

/// Сводит уровни к `n` столбикам, в каждом остаётся максимум.
pub fn resample(levels: &[f32], n: usize) -> Vec<f32> {
    let len = levels.len();
    if len == 0 {
        return vec![0.0; n];
    }
    (0..n)
        .map(|i| {
            let from = i * len / n;
            let to = ((i + 1) * len / n).max(from + 1);
            levels[from..to].iter().copied().fold(0.0, f32::max)
        })
        .collect()
}

/// Декодер понимает только кадры ADTS с заголовком FF F1 (MPEG-4 без CRC).
/// Кадры MPEG-2 (их пишет macOS) и кадры с CRC отличаются лишь заголовком,
/// поэтому переписываем его, не трогая звук. Возвращает ещё и длительность.
fn normalize_adts(data: &[u8]) -> (Vec<u8>, f64) {
    const RATES: [f64; 13] = [
        96000.0, 88200.0, 64000.0, 48000.0, 44100.0, 32000.0, 24000.0, 22050.0, 16000.0, 12000.0,
        11025.0, 8000.0, 7350.0,
    ];
    let mut duration = 0.0;
    let mut out = Vec::with_capacity(data.len());
    let mut rest = data;
    while !rest.is_empty() {
        let Some(len) = adts_frame_len(rest) else {
            out.push(rest[0]);
            rest = &rest[1..];
            continue;
        };
        let (frame, tail) = rest.split_at(len);
        if let Some(rate) = RATES.get(usize::from(frame[2] >> 2 & 15)) {
            duration += 1024.0 / rate;
        }
        let body = if frame[1] & 1 == 0 { 9 } else { 7 }; // бит 0 = 0: есть CRC
        let new_len = len - body + 7;
        let mut header = [0u8; 7];
        header.copy_from_slice(&frame[..7]);
        header[1] = 0xf1;
        header[3] = (header[3] & 0xfc) | (new_len >> 11) as u8;
        header[4] = (new_len >> 3) as u8;
        header[5] = (header[5] & 0x1f) | ((new_len & 7) << 5) as u8;
        out.extend_from_slice(&header);
        out.extend_from_slice(&frame[body..]);
        rest = tail;
    }
    (out, duration)
}

/// Длина кадра ADTS в начале `d`, если там целый кадр.
fn adts_frame_len(d: &[u8]) -> Option<usize> {
    if d.len() < 7 || d[0] != 0xff || d[1] & 0xf6 != 0xf0 {
        return None;
    }
    let len = usize::from(d[3] & 3) << 11 | usize::from(d[4]) << 3 | usize::from(d[5] >> 5);
    let header = if d[1] & 1 == 0 { 9 } else { 7 };
    (len >= header && len <= d.len()).then_some(len)
}

#[cfg(test)]
mod tests {
    use super::{normalize_adts, resample};

    #[test]
    fn resample_keeps_peaks() {
        assert_eq!(resample(&[0.1, 0.9, 0.2, 0.3], 2), [0.9, 0.3]);
        assert_eq!(resample(&[0.5, 1.0], 4), [0.5, 0.5, 1.0, 1.0]);
        assert_eq!(resample(&[], 2), [0.0, 0.0]);
    }

    #[test]
    fn adts_headers() {
        let mpeg4 = [0xff, 0xf1, 0x50, 0x80, 0x01, 0x3f, 0xfc, 1, 2];
        let mpeg2 = [0xff, 0xf9, 0x50, 0x80, 0x01, 0x3f, 0xfc, 1, 2];
        let with_crc = [0xff, 0xf0, 0x50, 0x80, 0x01, 0x7f, 0xfc, 9, 9, 1, 2];
        assert_eq!(normalize_adts(&mpeg4).0, mpeg4);
        assert_eq!(normalize_adts(&mpeg2).0, mpeg4);
        assert_eq!(normalize_adts(&with_crc).0, mpeg4);
        assert_eq!(normalize_adts(&mpeg4).1, 1024.0 / 44100.0);
        // мусор и обрезанный кадр остаются как есть
        assert_eq!(normalize_adts(b"ID3"), (b"ID3".to_vec(), 0.0));
        assert_eq!(normalize_adts(&mpeg2[..8]).0, mpeg2[..8]);
    }
}
