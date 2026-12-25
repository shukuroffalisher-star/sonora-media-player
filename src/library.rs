//! Плейлист, закладки, повтор отрезка и сохранение состояния.

use crate::eq;
use crate::meta::Meta;
use crate::settings::Settings;
use crate::web;
use crate::windows::Panel;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

const AUDIO: &[&str] = &[
    "mp3", "flac", "wav", "ogg", "m4a", "aac", "opus", "wma", "aif", "aiff", "ape", "mka", "ac3",
    "dts",
];
const VIDEO: &[&str] = &[
    "mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "ts", "m2ts", "mts",
    "3gp", "ogv", "vob",
];

fn has_extension(path: &Path, list: &[&str]) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| list.contains(&e.to_ascii_lowercase().as_str()))
}

pub fn is_video(path: &Path) -> bool {
    has_extension(path, VIDEO)
}

const LISTS: &[&str] = &["m3u", "m3u8", "pls"];

pub fn is_media(path: &Path) -> bool {
    has_extension(path, AUDIO) || is_video(path)
}

/// Разворачивает файлы и папки в список музыки и видео.
pub fn collect(paths: &[PathBuf]) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for path in paths {
        if path.is_dir() {
            found.extend(
                walkdir::WalkDir::new(path)
                    .sort_by_file_name()
                    .into_iter()
                    .filter_map(Result::ok)
                    .map(|entry| entry.into_path())
                    .filter(|p| p.is_file() && is_media(p)),
            );
        } else if has_extension(path, LISTS) {
            found.extend(read_list(path));
        } else if is_media(path) {
            found.push(path.clone());
        }
    }
    found
}

fn read_list(file: &Path) -> Vec<PathBuf> {
    let bytes = std::fs::read(file).unwrap_or_default();
    let folder = file.parent().unwrap_or(Path::new(""));
    parse_list(&String::from_utf8_lossy(&bytes), folder)
}

/// Плейлисты M3U и PLS. Пути в них бывают относительными.
fn parse_list(text: &str, folder: &Path) -> Vec<PathBuf> {
    text.trim_start_matches('\u{feff}')
        .lines()
        .map(str::trim)
        .filter_map(|line| {
            let line = match line.split_once('=') {
                Some((key, file)) if key.starts_with("File") => file,
                _ if line.starts_with('[') || line.is_empty() => return None,
                Some((key, _)) if ["NumberOfEntries", "Version"].contains(&key) => return None,
                Some((key, _)) if key.starts_with("Title") || key.starts_with("Length") => return None,
                _ => line,
            };
            if line.starts_with('#') {
                return None;
            }
            let path = Path::new(line);
            Some(if web::is_link(path) { path.into() } else { folder.join(path) })
        })
        .filter(|p| web::is_link(p) || is_media(p))
        .collect()
}

pub fn write_list(items: &[(PathBuf, String, f64)]) -> String {
    let mut out = String::from("#EXTM3U\n");
    for (path, title, duration) in items {
        let seconds = if *duration > 0.0 { duration.round() as i64 } else { -1 };
        out += &format!("#EXTINF:{seconds},{title}\n{}\n", path.display());
    }
    out
}

/// Новый порядок, если выделенные строки перетащить на место `to`.
pub fn reorder(len: usize, marked: &BTreeSet<usize>, to: usize) -> Vec<usize> {
    let rest = |r: std::ops::Range<usize>| r.filter(|i| !marked.contains(i));
    rest(0..to.min(len))
        .chain(marked.iter().copied().filter(|&i| i < len))
        .chain(rest(to.min(len)..len))
        .collect()
}

pub fn title(path: &Path) -> String {
    if web::is_link(path) {
        return web::link_title(path);
    }
    path.file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// Повтор отрезка: первое нажатие ставит начало, второе конец, третье сбрасывает.
#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub enum AbLoop {
    #[default]
    Off,
    Start(f64),
    Range(f64, f64),
}

impl AbLoop {
    pub fn press(self, pos: f64) -> Self {
        match self {
            AbLoop::Off => AbLoop::Start(pos),
            // слишком короткий или обратный отрезок не принимаем
            AbLoop::Start(a) if pos - a >= 0.5 => AbLoop::Range(a, pos),
            AbLoop::Start(a) => AbLoop::Start(a),
            AbLoop::Range(..) => AbLoop::Off,
        }
    }

    pub fn jump_target(self, pos: f64) -> Option<f64> {
        match self {
            AbLoop::Range(a, b) if pos >= b => Some(a),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Default, Serialize, Deserialize)]
pub enum Repeat {
    #[default]
    Off,
    All,
    One,
}

/// Место, с которого стоит продолжить. Для песен это не нужно, а в самом
/// начале и конце записи бессмысленно.
pub fn resume_point(position: f64, duration: f64) -> Option<f64> {
    (duration >= 600.0 && position > 30.0 && position < duration - 30.0).then_some(position)
}

/// Случайный трек из ещё не игравших.
pub fn shuffle_pick(len: usize, played: impl Fn(usize) -> bool, seed: u64) -> Option<usize> {
    let left: Vec<usize> = (0..len).filter(|&i| !played(i)).collect();
    let mut x = seed ^ 0x9e37_79b9_7f4a_7c15;
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    let pick = (x ^ (x >> 31)) as usize;
    (!left.is_empty()).then(|| left[pick % left.len()])
}

/// Следующий трек после `current`. `manual` — нажата кнопка «вперёд».
pub fn next_index(current: usize, len: usize, repeat: Repeat, manual: bool) -> Option<usize> {
    if len == 0 {
        return None;
    }
    match repeat {
        Repeat::One if !manual => Some(current.min(len - 1)),
        _ if current + 1 < len => Some(current + 1),
        Repeat::Off => None,
        _ => Some(0),
    }
}

#[derive(Serialize, Deserialize)]
#[serde(default)]
pub struct State {
    pub playlist: Vec<PathBuf>,
    pub bookmarks: BTreeMap<PathBuf, Vec<f64>>,
    pub volume: f32,
    pub repeat: Repeat,
    pub shuffle: bool,
    /// Где остановились в длинных записях.
    pub positions: BTreeMap<PathBuf, f64>,
    pub last: Option<(PathBuf, f64)>,
    pub subtitles: bool,
    /// Названия ссылок, которые сообщил сайт.
    pub titles: BTreeMap<PathBuf, String>,
    pub meta: BTreeMap<PathBuf, Meta>,
    pub settings: Settings,
    pub equalizer: eq::Settings,
    /// Показывать, сколько осталось.
    pub remaining: bool,
    pub on_top: bool,
    /// Выравнивать громкость треков.
    pub leveling: bool,
    /// Подсказки при первом запуске уже показаны.
    pub welcomed: bool,
    pub auto_update: bool,
    /// Когда последний раз искали новую версию, секунды.
    pub checked: u64,
    pub playlist_window: Panel,
    pub video_window: Panel,
}

impl Default for State {
    fn default() -> Self {
        State {
            playlist: Vec::new(),
            bookmarks: BTreeMap::new(),
            volume: 0.8,
            repeat: Repeat::Off,
            shuffle: false,
            positions: BTreeMap::new(),
            last: None,
            subtitles: true,
            titles: BTreeMap::new(),
            meta: BTreeMap::new(),
            settings: Settings::default(),
            equalizer: eq::Settings::default(),
            remaining: false,
            on_top: false,
            leveling: false,
            welcomed: false,
            auto_update: true,
            checked: 0,
            playlist_window: Panel::default(),
            video_window: Panel::default(),
        }
    }
}

fn state_file() -> Option<PathBuf> {
    Some(dirs::data_dir()?.join("Sonora").join("state.json"))
}

impl State {
    pub fn title(&self, path: &Path) -> String {
        let tag = self.meta.get(path).map(|m| &m.title).filter(|t| !t.is_empty());
        let known = self.titles.get(path).or(tag);
        known.cloned().unwrap_or_else(|| title(path))
    }

    pub fn load() -> Self {
        let mut state: State = state_file()
            .and_then(|f| std::fs::read(f).ok())
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        if state.settings.layout == 0 {
            // плеер стал вдвое меньше, старые размеры окон ему велики
            state.settings.layout = 1;
            state.playlist_window.size = Panel::default().size;
            state.video_window.size = Panel::default().size;
        }
        state
    }

    pub fn save(&self) -> std::io::Result<()> {
        let Some(file) = state_file() else {
            return Ok(());
        };
        if let Some(dir) = file.parent() {
            std::fs::create_dir_all(dir)?;
        }
        // через временный файл, чтобы не потерять данные при сбое
        let tmp = file.with_extension("tmp");
        std::fs::write(&tmp, serde_json::to_vec_pretty(self)?)?;
        std::fs::rename(tmp, file)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn playlists() {
        let m3u = "\u{feff}#EXTM3U\n#EXTINF:5,Имя\nsub/a=b.mp3\r\n/abs/b.flac\nhttps://radio.example/live\nnotes.txt\n";
        let dir = Path::new("/music");
        let files = parse_list(m3u, dir);
        assert_eq!(files, ["/music/sub/a=b.mp3", "/abs/b.flac", "https://radio.example/live"].map(PathBuf::from));
        let pls = "[playlist]\nFile1=a.mp3\nTitle1=A\nLength1=5\nNumberOfEntries=1\nVersion=2\n";
        assert_eq!(parse_list(pls, dir), [PathBuf::from("/music/a.mp3")]);
        let items: Vec<_> = files.iter().map(|f| (f.clone(), "Имя".to_owned(), 5.0)).collect();
        assert_eq!(parse_list(&write_list(&items), dir), files);
    }

    #[test]
    fn dragging_rows() {
        let marked = BTreeSet::from([1, 3]);
        assert_eq!(reorder(5, &marked, 0), [1, 3, 0, 2, 4]);
        assert_eq!(reorder(5, &marked, 5), [0, 2, 4, 1, 3]);
        assert_eq!(reorder(5, &marked, 3), [0, 2, 1, 3, 4]);
    }

    #[test]
    fn ab_loop_cycle() {
        let l = AbLoop::Off.press(10.0);
        assert_eq!(l.press(9.0), AbLoop::Start(10.0));
        let l = l.press(20.0);
        assert_eq!(l.jump_target(19.9), None);
        assert_eq!(l.jump_target(20.0), Some(10.0));
        assert_eq!(l.press(1.0), AbLoop::Off);
    }

    #[test]
    fn next_track() {
        assert_eq!(next_index(0, 3, Repeat::Off, false), Some(1));
        assert_eq!(next_index(2, 3, Repeat::Off, false), None);
        assert_eq!(next_index(2, 3, Repeat::All, false), Some(0));
        assert_eq!(next_index(1, 3, Repeat::One, false), Some(1));
        assert_eq!(next_index(1, 3, Repeat::One, true), Some(2));
        assert_eq!(next_index(0, 0, Repeat::All, false), None);
    }

    #[test]
    fn shuffle_plays_everything_once() {
        let mut played = std::collections::HashSet::new();
        for seed in 0..50 {
            let i = shuffle_pick(50, |i| played.contains(&i), seed).unwrap();
            assert!(played.insert(i));
        }
        assert_eq!(shuffle_pick(50, |i| played.contains(&i), 1), None);
    }

    #[test]
    fn resume_only_long_recordings() {
        assert_eq!(resume_point(100.0, 240.0), None);
        assert_eq!(resume_point(1000.0, 5400.0), Some(1000.0));
        assert_eq!(resume_point(5390.0, 5400.0), None);
        assert_eq!(resume_point(5.0, 5400.0), None);
    }

    #[test]
    fn audio_extensions() {
        assert!(is_media(Path::new("a/Песня.MP3")));
        assert!(is_media(Path::new("a/Кино.MKV")) && is_video(Path::new("a/Кино.MKV")));
        assert!(!is_video(Path::new("a/b.mp3")));
        assert!(!is_media(Path::new("a/cover.jpg")));
    }
}
