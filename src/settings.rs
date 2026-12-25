//! Всё, что человек подстраивает под себя.

use eframe::egui::Key;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;

/// Вид плеера.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub enum Kind {
    #[default]
    Classic,
    Future,
    Minimal,
}

impl Kind {
    pub const ALL: [(Kind, &str); 3] = [
        (Kind::Classic, "Классический"),
        (Kind::Future, "Футуристический"),
        (Kind::Minimal, "Минималистический"),
    ];

    /// Размер окна: обычная ширина, наименьшая ширина, высота.
    pub fn size(self) -> (f32, f32, f32) {
        match self {
            Kind::Classic => (460.0, 440.0, 178.0),
            Kind::Future => (460.0, 440.0, 214.0),
            Kind::Minimal => (400.0, 350.0, 98.0),
        }
    }
}

/// Форма спектра.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub enum Spectrum {
    #[default]
    Blocks,
    Columns,
    Line,
    Off,
}

impl Spectrum {
    pub const ALL: [(Spectrum, &str); 4] = [
        (Spectrum::Blocks, "Кубики"),
        (Spectrum::Columns, "Столбики"),
        (Spectrum::Line, "Линия"),
        (Spectrum::Off, "Выключен"),
    ];

    pub fn next(self) -> Self {
        let i = Self::ALL.iter().position(|(s, _)| *s == self).unwrap_or(0);
        Self::ALL[(i + 1) % Self::ALL.len()].0
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub enum Mode {
    #[default]
    Dark,
    Light,
    System,
}

/// Что делает прокрутка над плеером и видео.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub enum Wheel {
    #[default]
    Volume,
    Seek,
    Nothing,
}

/// Языки дорожек: название и коды, которые встречаются в файлах.
pub const LANGUAGES: [(&str, &[&str]); 9] = [
    ("Русский", &["rus", "ru"]),
    ("English", &["eng", "en"]),
    ("O‘zbekcha", &["uzb", "uz"]),
    ("Українська", &["ukr", "uk"]),
    ("Türkçe", &["tur", "tr"]),
    ("Deutsch", &["ger", "deu", "de"]),
    ("Français", &["fre", "fra", "fr"]),
    ("Español", &["spa", "es"]),
    ("日本語", &["jpn", "ja"]),
];

pub const ZOOMS: [f32; 8] = [0.8, 0.9, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0];

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub kind: Kind,
    pub zoom: f32,
    /// Свой цвет вместо цвета вида.
    pub accent: Option<[u8; 3]>,
    pub mode: Mode,
    pub spectrum: Spectrum,
    /// Спектр от зелёного к красному, иначе в цвет плеера.
    pub rainbow: bool,
    pub peaks: bool,
    pub hints: bool,

    pub step: f64,
    pub volume_step: f32,
    /// Вернуть последний трек при запуске и сразу играть.
    pub resume: bool,
    pub autoplay: bool,
    /// Помнить место в длинных записях.
    pub places: bool,

    /// Открывать на паузе; переходить ли к следующему самому.
    pub open_paused: bool,
    pub auto_next: bool,
    /// Громкость при запуске, если она должна быть всегда одной.
    pub start_volume: Option<f32>,
    pub media_keys: bool,
    pub device: Option<String>,
    pub sound_language: String,
    /// Усиление, дБ, и баланс от -1 до 1.
    pub boost: f32,
    pub balance: f32,
    pub mono: bool,

    pub wheel: Wheel,
    pub double_full: bool,
    pub hide_after: f32,
    pub osd: bool,
    pub thumbnails: bool,
    pub hardware: bool,
    pub deinterlace: bool,
    /// Яркость, контраст, насыщенность, гамма.
    pub picture: [f32; 4],

    pub subtitle_auto: bool,
    pub subtitle_language: String,
    pub subtitle_encoding: String,
    pub subtitle_outline: bool,
    pub subtitle_top: bool,
    pub subtitle_margin: f32,

    pub agent: String,
    pub proxy: String,
    pub timeout: u32,

    pub visual: usize,
    pub visual_fps: u32,
    /// Сцена Ambient mode: её имя или путь к своему видео.
    pub ambient: String,
    pub scenes: Vec<PathBuf>,
    /// Высота кадра Ambient mode; 0 значит по мощности процессора.
    pub quality: usize,
    /// Громкость звуков природы.
    pub nature: f32,
    /// Затемнение сцены, от 0 до 0.8.
    pub dim: f32,

    pub auto_full: bool,
    pub click_pause: bool,
    pub subtitle_size: f32,
    pub subtitle_color: [u8; 3],
    pub subtitle_back: bool,
    pub snapshots: Option<PathBuf>,

    pub two_lines: bool,
    pub numbers: bool,
    pub play_added: bool,
    /// Файл из Finder заменяет список, а не добавляется к нему.
    pub replace_list: bool,

    /// Только изменённые клавиши: действие и имя клавиши.
    pub keys: BTreeMap<String, String>,
    pub width: f32,
    /// Номер раскладки: старые размеры окон ей не подходят.
    pub layout: u32,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            kind: Kind::Classic,
            zoom: 1.0,
            accent: None,
            mode: Mode::Dark,
            spectrum: Spectrum::Blocks,
            rainbow: true,
            peaks: true,
            hints: true,
            step: 5.0,
            volume_step: 0.05,
            resume: true,
            autoplay: false,
            places: true,
            open_paused: false,
            auto_next: true,
            start_volume: None,
            media_keys: true,
            device: None,
            sound_language: String::new(),
            boost: 0.0,
            balance: 0.0,
            mono: false,
            wheel: Wheel::Volume,
            double_full: true,
            hide_after: 2.0,
            osd: true,
            thumbnails: true,
            hardware: true,
            deinterlace: false,
            picture: [0.0, 1.0, 1.0, 1.0],
            subtitle_auto: true,
            subtitle_language: String::new(),
            subtitle_encoding: String::new(),
            subtitle_outline: true,
            subtitle_top: false,
            subtitle_margin: 28.0,
            agent: String::new(),
            proxy: String::new(),
            timeout: 15,
            visual: 0,
            visual_fps: 60,
            ambient: String::new(),
            scenes: Vec::new(),
            quality: 0,
            nature: 0.0,
            dim: 0.0,
            auto_full: false,
            click_pause: true,
            subtitle_size: 1.0,
            subtitle_color: [255; 3],
            subtitle_back: true,
            snapshots: None,
            two_lines: false,
            numbers: true,
            play_added: false,
            replace_list: false,
            keys: BTreeMap::new(),
            width: 0.0,
            layout: 0,
        }
    }
}

/// Действие, его название и клавиша по умолчанию.
pub const ACTIONS: [(&str, &str, Key); 14] = [
    ("toggle", "Играть или пауза", Key::Space),
    ("next", "Следующий", Key::N),
    ("previous", "Предыдущий", Key::P),
    ("forward", "Вперёд", Key::ArrowRight),
    ("back", "Назад", Key::ArrowLeft),
    ("louder", "Громче", Key::ArrowUp),
    ("quieter", "Тише", Key::ArrowDown),
    ("mute", "Выключить звук", Key::M),
    ("faster", "Быстрее", Key::CloseBracket),
    ("slower", "Медленнее", Key::OpenBracket),
    ("full", "Видео на весь экран", Key::F),
    ("subtitles", "Субтитры", Key::S),
    ("visual", "Визуализация", Key::V),
    ("tips", "Подсказки", Key::F1),
];

impl Settings {
    pub fn key(&self, action: &str) -> Key {
        let own = self.keys.get(action).and_then(|name| Key::from_name(name));
        let usual = || ACTIONS.iter().find(|a| a.0 == action).map(|a| a.2);
        own.or_else(usual).unwrap_or(Key::F35)
    }

    /// Назначает клавишу. Если она занята, действия меняются клавишами.
    pub fn bind(&mut self, action: &str, key: Key) {
        let before = self.key(action);
        let busy = ACTIONS.iter().find(|a| a.0 != action && self.key(a.0) == key);
        if let Some((other, ..)) = busy {
            self.keys.insert((*other).into(), before.name().into());
        }
        self.keys.insert(action.into(), key.name().into());
    }

    pub fn key_label(&self, action: &str) -> String {
        match self.key(action) {
            Key::Space => "пробел".into(),
            Key::ArrowLeft => "←".into(),
            Key::ArrowRight => "→".into(),
            Key::ArrowUp => "↑".into(),
            Key::ArrowDown => "↓".into(),
            key => key.symbol_or_name().into(),
        }
    }

    /// Подставляет клавиши вместо `{действие}`.
    pub fn fill(&self, text: &str) -> String {
        let mut out = text.to_owned();
        for (action, ..) in ACTIONS {
            let mark = format!("{{{action}}}");
            if out.contains(&mark) {
                out = out.replace(&mark, &self.key_label(action));
            }
        }
        out.replace("{step}", &self.step.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_swap() {
        let mut s = Settings::default();
        s.bind("next", Key::P);
        assert_eq!((s.key("next"), s.key("previous")), (Key::P, Key::N));
        s.bind("mute", Key::Q);
        assert_eq!(s.fill("Звук ({mute}), {toggle}, {step}"), "Звук (Q), пробел, 5");
        // клавиши переживают сохранение
        let json = serde_json::to_string(&s).unwrap();
        assert_eq!(serde_json::from_str::<Settings>(&json).unwrap(), s);
        for (_, _, key) in ACTIONS {
            assert_eq!(Key::from_name(key.name()), Some(key));
        }
    }
}
