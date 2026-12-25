mod audio;
mod eq;
mod ffmpeg;
mod library;
mod media;
mod scenes;
mod settings;
mod meta;
mod spectrum;
mod system;
mod theme;
mod update;
mod visual;
mod web;
mod windows;

use audio::Audio;
use eframe::egui::{self, Align2, Color32, Pos2, Rect, Sense, Shape, Stroke, pos2, vec2};
use ffmpeg::SubtitleSource;
use library::{AbLoop, Repeat, State};
use meta::{Meta, Scanner};
use std::collections::{BTreeSet, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, channel};
use std::time::{Duration, Instant};
use windows::{Panel, Win};
use settings::{Kind, Mode, Spectrum, Wheel};
use theme::{Icon, look};

fn clock(seconds: f64) -> String {
    let s = seconds.max(0.0) as u64;
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}

fn format_name(path: &Path) -> String {
    if web::is_link(path) {
        return web::link_host(path);
    }
    path.extension()
        .map(|e| e.to_string_lossy().to_uppercase())
        .unwrap_or_default()
}

/// Волна текущего трека: считается в фоне и приходит по каналу.
#[derive(Default)]
struct Wave {
    levels: Vec<f32>,
    incoming: Option<Receiver<(Vec<f32>, f32)>>,
    /// Средняя громкость трека, дБ.
    loudness: Option<f32>,
    cancel: Arc<AtomicBool>,
}

impl Wave {
    fn load(&mut self, path: PathBuf, ctx: &egui::Context) {
        self.cancel.store(true, Ordering::Relaxed);
        let cancel = Arc::new(AtomicBool::new(false));
        let (send, receive) = channel();
        *self = Wave {
            levels: Vec::new(),
            incoming: Some(receive),
            loudness: None,
            cancel: cancel.clone(),
        };
        let ctx = ctx.clone();
        std::thread::spawn(move || {
            if let Some(levels) = audio::waveform(&path, &cancel) {
                let _ = send.send(levels);
                ctx.request_repaint();
            }
        });
    }

    fn poll(&mut self) {
        if let Some((levels, loudness)) = self.incoming.as_ref().and_then(|r| r.try_recv().ok()) {
            self.levels = levels;
            self.loudness = Some(loudness);
            self.incoming = None;
        }
    }
}

/// Идущее видео: поток кадров и последняя показанная картинка.
struct Video {
    path: PathBuf,
    info: ffmpeg::VideoInfo,
    /// Ширина, под которую сейчас готовятся кадры, и когда окно её переросло.
    pixels: f32,
    resized: Option<Instant>,
    frames: Option<ffmpeg::Frames>,
    picture: Option<egui::TextureHandle>,
    clock: ffmpeg::SmoothClock,
    subtitles: Vec<ffmpeg::Subtitle>,
    incoming_subtitles: Option<Receiver<Vec<ffmpeg::Subtitle>>>,
    source: SubtitleSource,
    /// Сдвиг субтитров в секундах: больше нуля значит позже.
    delay: f64,
}

impl Video {
    fn load_subtitles(&mut self, source: SubtitleSource, ctx: &egui::Context) {
        let (send, receive) = channel();
        let (file, ctx, from) = (self.path.clone(), ctx.clone(), source.clone());
        std::thread::spawn(move || {
            let _ = send.send(ffmpeg::subtitles(&file, &from));
            ctx.request_repaint();
        });
        self.source = source;
        self.subtitles.clear();
        self.incoming_subtitles = Some(receive);
    }
}

struct Drag {
    win: Win,
    mouse: egui::Vec2,
    from: Pos2,
}

/// Что мы последним велели окну, чтобы не повторять команды каждый кадр.
#[derive(Default, Clone, Copy)]
struct Placed {
    sent: Option<Rect>,
    settled: bool,
}

const PLAYLIST: &str = "playlist-window";
const VIDEO: &str = "video-window";
const EQUALIZER: &str = "equalizer-window";
const TIPS: &str = "tips-window";
const SPEEDS: [f32; 8] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0];
const ABOUT: &str = "about-window";
const CHANGELOG: &str = include_str!("../CHANGELOG.md");
/// Подсказки: клавиша или место и что от них будет.
const TIPS_TEXT: &[(&str, &[(&str, &str)])] = &[
    ("Начать", &[
        ("Мышью", "Перетащите файлы или папку в любое окно Sonora"),
        ("⌘O", "Выбрать файлы, ⇧⌘O: целую папку"),
        ("⌘V", "Открыть скопированную ссылку: YouTube, радио, видео"),
        ("Finder", "Правый щелчок по файлу, «Открыть в программе», Sonora"),
    ]),
    ("Играть", &[
        ("{toggle}", "Играть или пауза"),
        ("{back} {forward}", "Назад и вперёд на {step} секунд, с ⇧ в шесть раз дальше"),
        ("{louder} {quieter}", "Громкость. {mute} выключает звук"),
        ("{next}, {previous}", "Следующий и предыдущий"),
        ("{slower} {faster}", "Медленнее и быстрее, голос не искажается"),
        ("Волна", "Щёлкните в любом месте, чтобы перейти туда"),
        ("Время", "Щёлкните по цифрам, чтобы видеть, сколько осталось"),
        ("A-B", "Повторять отрезок: первое нажатие начало, второе конец"),
        ("Закладка", "Запомнить место. Правый щелчок по метке удаляет её"),
    ]),
    ("Видео", &[
        ("{full}", "На весь экран. Или двойной щелчок по картинке, Esc возвращает"),
        ("{subtitles}", "Показать или скрыть субтитры"),
        ("Правый щелчок", "Звуковая дорожка, субтитры, скорость, пропорции"),
        ("⇧⌘S", "Снимок кадра. Папка выбирается в настройках"),
        ("⌘T", "Держать окна поверх других"),
    ]),
    ("Плейлист", &[
        ("Двойной щелчок", "Включить трек. Enter делает то же с выделенным"),
        ("Мышью", "Тащите строки, чтобы поменять порядок"),
        ("⌘ и ⇧", "С щелчком выделяют несколько. ⌘A выделяет всё"),
        ("Delete", "Убрать выделенное. ⌘Z вернёт"),
        ("⌘F", "Поиск"),
        ("Правый щелчок", "«Играть следующим» ставит трек в очередь"),
        ("Список", "Сортировка, сохранение и открытие плейлистов"),
    ]),
    ("Окна", &[
        ("Прилипание", "Поднесите плейлист к низу плеера, а видео к верху"),
        ("Двойной щелчок", "По заголовку окна отрывает его или возвращает"),
        ("⌘1 ⌘2 ⌘3", "Плейлист, эквалайзер, видео"),
    ]),
    ("Ещё", &[
        ("⌘,", "Настройки: три вида, размер, цвета, свои клавиши"),
        ("{visual}, ⌘4", "Визуализация: восемь картинок"),
        ("⌘5", "Ambient mode: тёмные спокойные сцены под музыку"),
        ("⌘+ ⌘-", "Весь плеер крупнее или мельче"),
        ("Спектр", "Щелчок по нему меняет форму"),
        ("Кнопка «…»", "Таймер сна, скорость, одинаковая громкость треков"),
        ("Эквалайзер", "Двойной щелчок по ползунку возвращает его в ноль"),
    ]),
];

/// Полоса над страницей сервиса: за неё таскают окно.
const WEB_BAR: f32 = 34.0;
const VISUAL: &str = "visual-window";
const SETTINGS: &str = "settings-window";

/// «1 трек», «3 трека», «5 треков».
fn tracks(n: usize) -> String {
    let word = match (n % 10, n % 100) {
        (_, 11..=14) => "треков",
        (1, _) => "трек",
        (2..=4, _) => "трека",
        _ => "треков",
    };
    format!("{n} {word}")
}

/// Что показывает дисплей.
struct Now {
    loaded: bool,
    position: f64,
    shown: f64,
    duration: f64,
    name: String,
    details: String,
    /// Вместо подробностей сейчас сообщение.
    notice: bool,
}

/// Кадр над полосой перемотки: место на шкале, картинка, ожидание новой.
#[derive(Default)]
struct Thumb {
    place: i64,
    picture: Option<egui::TextureHandle>,
    incoming: Option<Receiver<(i64, Option<egui::ColorImage>)>>,
}

struct Sonora {
    /// Окно визуализации открыто и показывает Ambient mode.
    visual: bool,
    ambient: bool,
    painter: visual::Visual,
    scene: visual::Scene,
    scenes: scenes::Store,
    /// Поверх сцены открыт выбор других.
    gallery: bool,
    last_visual: Instant,
    thumb: Thumb,
    /// Надпись поверх видео: громкость, перемотка.
    osd: Option<(String, Instant)>,
    wheel: f32,
    /// Поворот на 90°, отражение и увеличение видео.
    turn: u8,
    mirror: bool,
    crop: f32,
    devices: Vec<String>,
    settings: bool,
    page: usize,
    /// Действие, которое ждёт новую клавишу.
    binding: Option<&'static str>,
    /// Ширина, к которой ведём окно, и сколько попыток осталось.
    fit: Option<(f32, u8)>,
    scanner: Scanner,
    updater: update::Updater,
    /// Файлы, открытые из Finder, и выбранное в меню macOS.
    files: Receiver<PathBuf>,
    menu: system::Menu,
    /// Выделенные строки плейлиста и строка, которую тащат.
    marked: BTreeSet<usize>,
    moving: bool,
    sleep: Option<Instant>,
    sleep_after_track: bool,
    /// Громкость до выключения звука.
    muted: Option<f32>,
    tips: bool,
    cover: Option<egui::TextureHandle>,
    cover_incoming: Option<Receiver<Option<egui::ColorImage>>>,
    /// Принудительные пропорции видео.
    aspect: Option<f32>,
    /// Когда плеер последний раз двигался и когда видео было на весь экран.
    moved: Instant,
    was_full: Instant,
    main: Rect,
    screen: egui::Vec2,
    video: Option<Video>,
    drag: Option<Drag>,
    placed: [Placed; 2],
    active: bool,
    about: bool,
    equalizer: bool,
    /// Ссылка, которую сейчас открывает другой поток.
    opening: Option<(PathBuf, Receiver<Result<audio::Opened, String>>)>,
    /// Куда перемотать, когда ссылка откроется.
    resume: Option<f64>,
    /// Поле для ссылки, если оно открыто.
    link: Option<String>,
    /// «Играть следующим».
    queue: VecDeque<PathBuf>,
    /// Трек, готовый начаться встык, и взят ли он из очереди.
    ready: Option<(PathBuf, bool)>,
    played: HashSet<PathBuf>,
    history: Vec<PathBuf>,
    undo: Vec<(Vec<PathBuf>, Option<PathBuf>)>,
    commands: Receiver<media::Command>,
    /// Что показано в Пункте управления, чтобы не обновлять его зря.
    shown: Option<(String, bool, u32, u64)>,
    seeks: u32,
    ctx: egui::Context,
    wave: Wave,
    meter: spectrum::Meter,
    state: State,
    audio: Option<Audio>,
    current: Option<usize>,
    selected: Option<usize>,
    ab: AbLoop,
    seeking: Option<f64>,
    search: String,
    message: String,
    volume_dirty: bool,
}

const PAGES: [&str; 11] = ["Вид", "Запуск", "Звук", "Видео", "Субтитры", "Плейлист", "Управление", "Клавиши", "Ambient", "Сеть", "Обновления"];

const COLORS: [([u8; 3], &str); 7] = [
    ([0xff, 0x5c, 0x5c], "Красный"),
    ([0xff, 0xc8, 0x3d], "Жёлтый"),
    ([0x5f, 0xd6, 0x7a], "Зелёный"),
    ([0x3d, 0xd6, 0xc4], "Бирюзовый"),
    ([0x5a, 0xa9, 0xff], "Синий"),
    ([0xa9, 0x8b, 0xff], "Сиреневый"),
    ([0xff, 0x7a, 0xc0], "Розовый"),
];

/// Строка настройки: слева название, справа выбор.
fn row(ui: &mut egui::Ui, name: &str, add: impl FnOnce(&mut egui::Ui)) {
    ui.horizontal_wrapped(|ui| {
        let (cell, _) = ui.allocate_exact_size(vec2(112.0, 22.0), Sense::hover());
        let at = cell.left_center();
        ui.painter().text(at, Align2::LEFT_CENTER, name, theme::regular(12.0), look().dim);
        add(ui);
    });
}

fn height_name(height: usize) -> String {
    if height == 2160 { "4K".into() } else { format!("{height}p") }
}

fn language(ui: &mut egui::Ui, title: &str, id: &str, value: &mut String) {
    row(ui, title, |ui| {
        let name = if value.is_empty() { "Любой" } else { value.as_str() }.to_owned();
        egui::ComboBox::from_id_salt(id).selected_text(name).show_ui(ui, |ui| {
            ui.selectable_value(value, String::new(), "Любой");
            for (name, _) in settings::LANGUAGES {
                ui.selectable_value(value, name.to_owned(), name);
            }
        });
    });
}

fn swatch(ui: &mut egui::Ui, color: Color32, on: bool, name: &str) -> bool {
    let (rect, response) = ui.allocate_exact_size(vec2(20.0, 22.0), Sense::click());
    response.widget_info(|| egui::WidgetInfo::selected(egui::Role::RadioButton, true, on, name));
    ui.painter().circle_filled(rect.center(), 6.5, color);
    if on || response.hovered() {
        ui.painter().circle_stroke(rect.center(), 9.0, Stroke::new(1.5, look().text));
    }
    response.on_hover_text(name).clicked()
}

/// Маленький рисунок вида для выбора в настройках.
fn sample_card(p: &egui::Painter, rect: Rect, kind: Kind, light: bool, name: &str, on: bool) {
    let l = theme::sample(kind, light);
    let view = rect.with_max_y(rect.bottom() - 18.0);
    p.rect_filled(view, 6.0, l.body);
    let c = view.center();
    let bar = |x0: f32, x1: f32, y: f32, h: f32, color| {
        let r = Rect::from_min_max(pos2(view.left() + x0, y - h / 2.0), pos2(view.left() + x1, y + h / 2.0));
        p.rect_filled(r, 1.0, color);
    };
    let w = view.width();
    match kind {
        Kind::Classic => {
            p.rect_filled(view.shrink2(vec2(7.0, 6.0)).with_max_y(view.bottom() - 20.0), 3.0, l.display);
            let n = ((w - 26.0) / 4.0) as usize;
            for k in 0..n {
                let h = 4.0 + 12.0 * (k as f32 * 0.9).sin().abs();
                let color = if k < n / 2 { l.accent } else { l.idle };
                let x = 13.0 + k as f32 * 4.0;
                bar(x, x + 2.4, view.top() + 21.0, h, color);
            }
            p.circle_filled(pos2(c.x, view.bottom() - 10.0), 6.0, l.accent);
        }
        Kind::Future => {
            let c = pos2(view.left() + 28.0, c.y);
            theme::glow(p, c, 26.0, l.accent, 0.25);
            p.circle_stroke(c, 13.0, Stroke::new(2.0, l.accent));
            for k in 0..18 {
                let a = k as f32 / 18.0 * std::f32::consts::TAU;
                let d = vec2(a.cos(), a.sin());
                let long = 17.0 + 5.0 * (k as f32 * 1.7).sin().abs();
                p.line_segment([c + d * 16.0, c + d * long], Stroke::new(1.4, l.second));
            }
            bar(58.0, w - 10.0, c.y - 9.0, 5.0, l.text);
            bar(58.0, w - 24.0, c.y + 1.0, 3.0, l.dim);
            bar(58.0, w - 10.0, c.y + 11.0, 2.0, l.second);
        }
        Kind::Minimal => {
            let cover = Rect::from_min_size(pos2(view.left() + 9.0, c.y - 15.0), vec2(20.0, 20.0));
            p.rect_filled(cover, 3.0, l.idle);
            bar(36.0, w - 16.0, c.y - 10.0, 4.0, l.text);
            bar(36.0, w - 34.0, c.y - 1.0, 3.0, l.dim);
            bar(9.0, w - 9.0, c.y + 14.0, 2.0, l.idle);
            bar(9.0, w * 0.5, c.y + 14.0, 2.0, l.accent);
        }
    }
    let (edge, ink) = if on { (look().accent, look().text) } else { (look().edge, look().dim) };
    p.rect_stroke(view, 6.0, Stroke::new(if on { 2.0 } else { 1.0 }, edge), egui::StrokeKind::Inside);
    let at = pos2(rect.center().x, rect.bottom() - 7.0);
    p.text(at, Align2::CENTER_CENTER, name, theme::regular(10.5), ink);
}

impl Sonora {
    fn new(ctx: &egui::Context, files: Receiver<PathBuf>) -> Self {
        let state = State::load();
        theme::install(ctx, &state.settings);
        ctx.set_zoom_factor(state.settings.zoom);
        ctx.options_mut(|o| o.zoom_with_keyboard = false);
        let size = state.settings.kind.size();
        let (audio, message) = match Audio::new() {
            Ok(a) => (Some(a), String::new()),
            Err(e) => (None, format!("Нет звукового устройства: {e}")),
        };
        let (send, commands) = channel();
        let repaint = ctx.clone();
        media::listen(move |command| {
            let _ = send.send(command);
            repaint.request_repaint();
        });
        let wake = ctx.clone();
        let mut app = Sonora {
            visual: false,
            ambient: false,
            painter: Default::default(),
            scene: Default::default(),
            scenes: scenes::Store::new(),
            gallery: false,
            last_visual: Instant::now(),
            thumb: Thumb::default(),
            osd: None,
            wheel: 0.0,
            turn: 0,
            mirror: false,
            crop: 1.0,
            devices: Vec::new(),
            settings: false,
            page: 0,
            binding: None,
            fit: Some((state.settings.width.max(size.1), 30)),
            updater: update::Updater::new(),
            scanner: Scanner::new(move || wake.request_repaint()),
            files,
            menu: system::Menu::new(ctx),
            marked: BTreeSet::new(),
            moving: false,
            sleep: None,
            sleep_after_track: false,
            muted: None,
            tips: false,
            cover: None,
            cover_incoming: None,
            aspect: None,
            moved: Instant::now(),
            was_full: Instant::now() - Duration::from_secs(9),
            main: Rect::from_min_size(pos2(100.0, 100.0), vec2(size.0, size.2)),
            screen: vec2(1440.0, 900.0),
            video: None,
            drag: None,
            placed: Default::default(),
            active: false,
            about: false,
            equalizer: false,
            opening: None,
            resume: None,
            link: None,
            queue: VecDeque::new(),
            ready: None,
            played: HashSet::new(),
            history: Vec::new(),
            undo: Vec::new(),
            commands,
            shown: None,
            seeks: 0,
            ctx: ctx.clone(),
            wave: Wave::default(),
            meter: spectrum::Meter::default(),
            state,
            audio,
            current: None,
            selected: None,
            ab: AbLoop::Off,
            seeking: None,
            search: String::new(),
            message,
            volume_dirty: false,
        };
        if let Some(a) = &app.audio {
            a.equalizer.set(app.state.equalizer);
        }
        if let Some(volume) = app.state.settings.start_volume {
            app.state.volume = volume;
        }
        if app.state.settings.device.is_some() {
            app.use_device();
        }
        app.use_prefs();
        if app.state.settings.width == 0.0 {
            app.fit = Some((size.0, 30));
        }
        if app.state.settings.resume {
            app.restore();
        }
        app.scan();
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        if app.state.auto_update && now.saturating_sub(app.state.checked) > 86_400 {
            app.state.checked = now;
            app.updater.check(ctx);
        }
        app.tips = !app.state.welcomed;
        app.state.welcomed = true;
        app
    }

    /// Возвращает последний трек на паузе, там же, где его оставили.
    fn restore(&mut self) {
        let Some((path, position)) = self.state.last.clone() else {
            return;
        };
        let Some(i) = self.index_of(&path).filter(|_| path.is_file() || web::is_link(&path)) else {
            return;
        };
        if library::is_video(&path) || web::is_link(&path) {
            self.selected = Some(i); // окно видео само не выскакивает
        } else {
            self.start(i, !self.state.settings.autoplay);
            // доигранный до конца трек начинаем сначала
            let ended = self.audio.as_ref().is_some_and(|a| a.duration > 0.0 && position > a.duration - 1.0);
            self.seek(if ended { 0.0 } else { position });
        }
    }

    /// Просит прочитать длительность и теги у новых файлов.
    fn scan(&mut self) {
        let mut asked = HashSet::new();
        for path in &self.state.playlist {
            let new = !self.state.meta.contains_key(path) && !web::is_link(path);
            if new && asked.insert(path.clone()) {
                self.scanner.ask(path.clone());
            }
        }
    }

    fn poll_scanner(&mut self) {
        let mut got = false;
        while let Ok((path, meta)) = self.scanner.answers.try_recv() {
            self.state.meta.insert(path, meta);
            self.scanner.left = self.scanner.left.saturating_sub(1);
            got = true;
        }
        if got && self.scanner.left == 0 {
            self.save();
        }
        let cover = self.cover_incoming.as_ref().and_then(|r| r.try_recv().ok());
        if let Some(cover) = cover {
            self.cover_incoming = None;
            self.cover = cover
                .map(|c| self.ctx.load_texture("cover", c, egui::TextureOptions::LINEAR));
        }
    }

    /// Файлы из Finder: добавить и сразу включить первый.
    fn open_files(&mut self) {
        let paths: Vec<PathBuf> = self.files.try_iter().collect();
        if paths.is_empty() {
            return;
        }
        let found = library::collect(&paths);
        let Some(first) = found.first().cloned() else {
            self.message = "Этот файл Sonora не играет".into();
            return;
        };
        if self.state.settings.replace_list && !self.state.playlist.is_empty() {
            self.clear();
        }
        for path in found {
            if self.index_of(&path).is_none() {
                self.state.playlist.push(path);
            }
        }
        self.scan();
        self.save();
        if let Some(i) = self.index_of(&first) {
            self.play_opened(i);
        }
    }

    fn duration_of(&self, path: &Path) -> f64 {
        self.state.meta.get(path).map_or(0.0, |m| m.duration)
    }

    fn index_of(&self, path: &Path) -> Option<usize> {
        self.state.playlist.iter().position(|p| p == path)
    }

    fn save(&mut self) {
        if let Err(e) = self.state.save() {
            self.message = format!("Не удалось сохранить: {e}");
        }
    }

    fn add(&mut self, paths: &[PathBuf]) {
        let found = library::collect(paths);
        if found.is_empty() {
            self.message = "Здесь нет музыки или видео".into();
            return;
        }
        let first = self.state.playlist.len();
        self.message = format!("Добавлено: {}", tracks(found.len()));
        self.state.playlist.extend(found);
        self.scan();
        self.save();
        if self.state.settings.play_added {
            self.play_opened(first);
        }
    }

    /// Добавляет ссылки из текста и сразу включает первую.
    fn add_links(&mut self, text: &str) -> bool {
        let links = web::find_links(text);
        let Some(first) = links.first().cloned() else {
            return false;
        };
        for link in links {
            if self.index_of(&link).is_none() {
                self.state.playlist.push(link);
            }
        }
        self.save();
        if let Some(i) = self.index_of(&first) {
            self.play(i);
        }
        true
    }

    /// Включает файл, который человек только что добавил или открыл.
    fn play_opened(&mut self, index: usize) {
        self.play(index);
        if self.state.settings.open_paused && self.audio.as_ref().is_some_and(Audio::is_playing) {
            self.toggle();
        }
    }

    /// Передаёт настройки звуку и декодеру.
    fn use_prefs(&mut self) {
        let s = &self.state.settings;
        let new = ffmpeg::Prefs {
            hardware: s.hardware,
            deinterlace: s.deinterlace,
            picture: s.picture,
            agent: s.agent.trim().into(),
            proxy: s.proxy.trim().into(),
            timeout: s.timeout,
            sound_language: s.sound_language.clone(),
            encoding: s.subtitle_encoding.clone(),
        };
        let old = ffmpeg::prefs();
        let picture = |p: &ffmpeg::Prefs| (p.hardware, p.deinterlace, p.picture);
        let again = picture(&old) != picture(&new);
        ffmpeg::set_prefs(new);
        if let Some(v) = self.video.as_mut().filter(|_| again) {
            v.frames = None; // окно видео само попросит кадры заново
        }
        if let Some(a) = &self.audio {
            a.equalizer.set_output(s.balance, s.mono);
        }
        self.apply_leveling();
    }

    /// Переводит звук на выбранное устройство и продолжает с того же места.
    fn use_device(&mut self) {
        let name = self.state.settings.device.clone();
        let Some(audio) = self.audio.as_mut() else { return };
        let (at, paused, loaded) = (audio.position(), !audio.is_playing(), audio.is_loaded());
        self.forget_ready();
        let Some(audio) = self.audio.as_mut() else { return };
        if let Err(e) = audio.set_device(name.as_deref()) {
            self.message = format!("Не удалось сменить устройство: {e}");
            self.state.settings.device = None;
            return;
        }
        if let Some(i) = self.current.filter(|_| loaded) {
            self.start(i, paused);
            self.seek(at);
        }
    }

    fn say(&mut self, text: String) {
        if self.state.settings.osd {
            self.osd = Some((text, Instant::now()));
        }
    }

    fn play(&mut self, index: usize) {
        self.start(index, false);
        let place = self
            .current_path()
            .filter(|_| self.state.settings.places)
            .and_then(|p| self.state.positions.get(&p).copied());
        if self.current_path().is_some_and(|p| web::is_link(&p)) {
            self.resume = place; // перемотаем, когда откроется
        } else if let Some(place) = place {
            self.seek(place);
            if self.message.is_empty() {
                self.message = format!("Продолжаем с {}", clock(place));
            }
        }
    }

    fn start(&mut self, index: usize, paused: bool) {
        self.remember_place();
        self.forget_ready();
        let Some(path) = self.state.playlist.get(index).cloned() else {
            return;
        };
        let Some(audio) = self.audio.as_mut() else {
            return;
        };
        (self.opening, self.resume) = (None, None);
        if web::is_link(&path) {
            audio.stop();
            audio.tuning.track.store(0, Ordering::Relaxed);
            let tuning = audio.tuning.clone();
            self.now_current(index, path.clone());
            if web::embed(&path).is_some() {
                self.show_web(&path, false);
                return;
            }
            self.video = None;
            self.message = "Открываю ссылку…".into();
            let (send, receive) = channel();
            let (link, ctx) = (path.clone(), self.ctx.clone());
            std::thread::spawn(move || {
                let _ = send.send(audio::open(&link, &tuning));
                ctx.request_repaint();
            });
            self.opening = Some((path, receive));
            return;
        }
        self.message = match audio.load(&path, self.state.volume, paused) {
            Ok(()) => String::new(),
            Err(e) => format!("Не открывается: {e}"),
        };
        self.show_video(&path);
        self.now_current(index, path);
    }

    /// Открывает плеер сервиса или, если `as_page`, саму страницу.
    fn show_web(&mut self, link: &Path, as_page: bool) {
        let embed = web::embed(link).filter(|_| !as_page);
        let page = match &embed {
            Some(e) => web::Web::service(e, self.state.volume),
            None => web::Web::page(&link.to_string_lossy()),
        };
        let had_picture = self.has_picture();
        self.video = None;
        let (Some(audio), Some(page)) = (self.audio.as_mut(), page) else {
            self.message = "Не удалось открыть страницу".into();
            return;
        };
        audio.show(page);
        self.message = match embed {
            Some(web::Embed::Frame(..)) | None => "Управление в окне видео".into(),
            Some(_) => String::new(),
        };
        self.state.video_window.open = true;
        if !had_picture {
            self.make_room();
        }
    }

    fn has_picture(&self) -> bool {
        self.video.is_some() || self.audio.as_ref().is_some_and(|a| a.web.is_some())
    }

    /// Ссылка открылась или не открылась; у страниц спрашиваем, что играет.
    fn poll_links(&mut self) {
        let answer = self
            .opening
            .as_ref()
            .and_then(|(path, r)| Some((path.clone(), r.try_recv().ok()?)));
        if let Some((path, result)) = answer {
            self.opening = None;
            match result {
                Ok(opened) => {
                    if let Some(title) = &opened.title {
                        self.state.titles.insert(path.clone(), title.clone());
                    }
                    self.message.clear();
                    if let Some(a) = self.audio.as_mut() {
                        a.begin(opened, self.state.volume, false);
                    }
                    self.show_video(&path);
                }
                Err(e) if e == ffmpeg::IS_PAGE => self.show_web(&path, true),
                Err(e) => self.message = format!("Не открывается: {e}"),
            }
        }
        let Some(audio) = self.audio.as_mut() else {
            return;
        };
        audio.poll();
        let status = audio.web.as_ref().map(web::Web::status);
        let duration = audio.duration;
        let ready = audio.is_loaded() && duration > 0.0;
        if let Some(t) = self.resume.filter(|_| ready) {
            self.resume = None;
            self.seek(t);
        }
        if let Some(path) = self.current_path().filter(|p| ready && web::is_link(p)) {
            let meta = Meta { duration, ..Default::default() };
            self.state.meta.entry(path).or_insert(meta);
        }
        let (Some(status), Some(path)) = (status, self.current_path()) else {
            return;
        };
        if !status.title.is_empty() && self.state.titles.get(&path) != Some(&status.title) {
            self.state.titles.insert(path.clone(), status.title.clone());
            self.save();
        }
        if status.known && status.playing {
            self.message.clear();
        }
        if status.error != 0 {
            // автор не разрешил показ вне сайта: открываем сам сайт
            if matches!(status.error, 101 | 150 | 153) {
                self.show_web(&path, true);
            } else {
                self.message = "Видео недоступно".into();
            }
        }
    }

    /// Готовит картинку, если в открытом файле есть видео.
    fn show_video(&mut self, path: &Path) {
        let had_video = self.video.is_some();
        let pixels = self.main.width() * self.ctx.pixels_per_point();
        let info = self.audio.as_ref().and_then(|a| a.video.clone());
        self.video = info.map(|info| Video {
            frames: ffmpeg::Frames::start(path, &info.fitted(pixels), 0.0).ok(),
            pixels,
            resized: None,
            path: path.to_path_buf(),
            info,
            picture: None,
            clock: Default::default(),
            subtitles: Vec::new(),
            incoming_subtitles: None,
            source: SubtitleSource::Auto,
            delay: 0.0,
        });
        if let Some(v) = &mut self.video {
            let s = &self.state.settings;
            let beside = ["srt", "ass", "ssa", "vtt"].iter().any(|e| path.with_extension(e).is_file());
            let names = self.audio.as_ref().map_or(&[][..], |a| &a.subtitles);
            let track = ffmpeg::track_in(names, &s.subtitle_language).filter(|_| !beside);
            if s.subtitle_auto {
                let source = track.map_or(SubtitleSource::Auto, SubtitleSource::Track);
                v.load_subtitles(source, &self.ctx);
            }
        }
        self.thumb = Thumb::default();
        (self.turn, self.mirror, self.crop) = (0, false, 1.0);
        if self.video.is_some() && !had_video {
            self.state.video_window.open = true;
            self.make_room();
            if self.state.settings.auto_full && !self.is_full() {
                self.toggle_full();
            }
        }
    }

    /// Общее для обычного запуска и перехода встык.
    fn now_current(&mut self, index: usize, path: PathBuf) {
        self.ab = AbLoop::Off;
        self.seeking = None;
        self.current = Some(index);
        self.selected = Some(index);
        self.marked = BTreeSet::from([index]);
        (self.cover, self.cover_incoming) = (None, None);
        if !web::is_link(&path) && !library::is_video(&path) {
            let (send, receive) = channel();
            let (file, ctx) = (path.clone(), self.ctx.clone());
            std::thread::spawn(move || {
                let _ = send.send(ffmpeg::cover(&file));
                ctx.request_repaint();
            });
            self.cover_incoming = Some(receive);
        }
        // точная длительность известна только теперь
        let duration = self.audio.as_ref().map_or(0.0, |a| a.duration);
        if let Some(m) = self.state.meta.get_mut(&path).filter(|_| duration > 0.0) {
            m.duration = duration;
        }
        self.played.insert(path.clone());
        if self.history.last() != Some(&path) {
            self.history.push(path.clone());
        }
        self.wave = Wave::default();
        // волну ссылки не строим: пришлось бы скачать её целиком
        if self.audio.as_ref().is_some_and(Audio::is_loaded) && !web::is_link(&path) {
            self.wave.load(path, &self.ctx);
        }
    }

    /// Запоминает место в длинной записи и последний трек.
    fn remember_place(&mut self) {
        let (Some(path), Some(audio)) = (self.current_path(), &self.audio) else {
            return;
        };
        if !audio.is_loaded() {
            return;
        }
        let (position, duration) = (audio.position(), audio.duration);
        match library::resume_point(position, duration) {
            Some(place) => self.state.positions.insert(path.clone(), place),
            None => self.state.positions.remove(&path),
        };
        self.state.last = Some((path, position));
    }

    fn stop(&mut self) {
        self.remember_place();
        self.forget_ready();
        (self.opening, self.resume) = (None, None);
        if let Some(a) = self.audio.as_mut() {
            a.stop();
        }
        self.video = None;
        self.ab = AbLoop::Off;
    }

    /// Что играть дальше, и пришло ли это из очереди.
    fn pick_next(&mut self, manual: bool) -> Option<(usize, bool)> {
        while let Some(path) = self.queue.pop_front() {
            if let Some(i) = self.index_of(&path) {
                return Some((i, true));
            }
        }
        let len = self.state.playlist.len();
        let repeat = self.state.repeat;
        if !self.state.shuffle || (repeat == Repeat::One && !manual) {
            let next = match self.current {
                Some(i) => library::next_index(i, len, repeat, manual),
                None => (len > 0).then_some(0),
            };
            return next.map(|i| (i, false));
        }
        let seed = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos() as u64);
        let pick = |s: &Self| {
            library::shuffle_pick(len, |i| s.played.contains(&s.state.playlist[i]), seed)
        };
        let next = pick(self).or_else(|| {
            // всё сыграно: новый круг только с повтором или по кнопке
            if repeat == Repeat::Off && !manual {
                return None;
            }
            self.played.clear();
            self.played.extend(self.current_path().filter(|_| len > 1));
            pick(self)
        });
        next.map(|i| (i, false))
    }

    /// Незадолго до конца готовит следующий трек, чтобы не было паузы.
    fn prepare_next(&mut self) {
        let near_end = self.audio.as_ref().is_some_and(|a| {
            let left = a.duration - a.position();
            a.is_playing() && a.duration > 0.0 && left < 6.0 && left > 0.3
        });
        if !near_end || self.sleep_after_track || !self.state.settings.auto_next || self.ready.is_some() || self.ab != AbLoop::Off {
            return;
        }
        if let Some((i, queued)) = self.pick_next(false) {
            let path = self.state.playlist[i].clone();
            if let Some(a) = self.audio.as_mut() {
                a.prepare(&path);
            }
            self.ready = Some((path, queued));
        }
    }

    /// План изменился: подготовленный трек больше не нужен.
    fn forget_ready(&mut self) {
        if let Some((path, true)) = self.ready.take() {
            self.queue.push_front(path);
        }
        if let Some(a) = self.audio.as_mut() {
            a.forget_prepared();
        }
    }

    fn next(&mut self, manual: bool) {
        let ready = self.ready.take().filter(|_| !manual);
        let index = ready
            .and_then(|(p, _)| self.index_of(&p))
            .or_else(|| self.pick_next(manual).map(|(i, _)| i));
        match index {
            Some(i) => self.play(i),
            None => {
                self.stop();
                self.played.clear();
            }
        }
    }

    /// Команды с клавиатуры, наушников и из Пункта управления.
    fn system_media(&mut self) {
        while let Ok(command) = self.commands.try_recv() {
            let playing = self.audio.as_ref().is_some_and(Audio::is_playing);
            match command {
                media::Command::Toggle => self.toggle(),
                _ if !self.state.settings.media_keys => {}
                media::Command::Play if !playing => self.toggle(),
                media::Command::Pause if playing => self.toggle(),
                media::Command::Play | media::Command::Pause => {}
                media::Command::Next => self.next(true),
                media::Command::Previous => self.previous(),
                media::Command::Seek(t) => self.seek(t),
            }
        }
        let Some(a) = &self.audio else { return };
        let now = self
            .current_path()
            .filter(|_| a.is_loaded())
            .map(|p| (self.state.title(&p), a.is_playing(), self.seeks, a.duration as u64));
        if now != self.shown {
            media::show(
                now.as_ref()
                    .map(|(t, ..)| (t.as_str(), a.duration, a.position(), a.is_playing())),
            );
            self.shown = now;
        }
    }

    fn keep_for_undo(&mut self) {
        self.undo
            .push((self.state.playlist.clone(), self.current_path()));
        if self.undo.len() > 20 {
            self.undo.remove(0);
        }
    }

    fn undo(&mut self) {
        let Some((playlist, current)) = self.undo.pop() else {
            return;
        };
        let now = self.current_path().or(current);
        self.state.playlist = playlist;
        self.current = now
            .filter(|_| self.audio.as_ref().is_some_and(Audio::is_loaded))
            .and_then(|p| self.index_of(&p));
        self.message = "Плейлист восстановлен".into();
        self.marked.clear();
        self.save();
    }

    /// Высота примагниченного видео под пропорции кадра.
    fn video_height(&self) -> f32 {
        let web = self.audio.as_ref().is_some_and(|a| a.web.is_some());
        let bar = if web { WEB_BAR } else { 0.0 };
        let ratio = self
            .video
            .as_ref()
            .map_or(0.5625, |v| v.info.height as f32 / v.info.width as f32);
        let ratio = self.aspect.map_or(ratio, |a| 1.0 / a);
        (self.main.width() * ratio + bar).clamp(160.0, self.screen.y * 0.5)
    }

    /// Видео открылось сверху: сдвигаем плеер вниз, чтобы всё влезло на экран.
    fn make_room(&mut self) {
        let on_screen = Rect::from_min_size(Pos2::ZERO, self.screen).contains(self.main.min);
        if !self.state.video_window.docked || !on_screen {
            return;
        }
        let top = self.video_height() + windows::GAP + 34.0;
        if self.main.top() < top {
            let highest = self.screen.y - self.main.height() - 10.0;
            let to = pos2(self.main.left(), top.min(highest));
            self.main = Rect::from_min_size(to, self.main.size());
            self.ctx.send_viewport_cmd_to(
                egui::ViewportId::ROOT,
                egui::ViewportCommand::OuterPosition(to),
            );
        }
        let list = &mut self.state.playlist_window;
        let room = self.screen.y - self.main.bottom() - windows::GAP - 10.0;
        if list.docked && list.size[1] > room {
            list.size[1] = room.max(150.0);
        }
    }

    fn previous(&mut self) {
        // после 3 секунд «назад» возвращает в начало трека
        if self
            .audio
            .as_ref()
            .is_some_and(|a| a.is_loaded() && a.duration > 0.0 && a.position() > 3.0)
        {
            self.seek(0.0);
        } else if self.state.shuffle {
            self.history.pop();
            let back = self.history.pop();
            if let Some(i) = back.and_then(|p| self.index_of(&p)) {
                self.play(i);
            }
        } else if let Some(i) = self.current {
            self.play(i.saturating_sub(1));
        }
    }

    fn toggle(&mut self) {
        match self.audio.as_ref() {
            Some(a) if a.is_loaded() => {
                a.toggle();
                self.remember_place();
                self.save();
            }
            _ => self.play(self.selected.unwrap_or(0)),
        }
    }

    fn seek(&mut self, seconds: f64) {
        let live = self.audio.as_ref().is_some_and(|a| a.duration <= 0.0);
        if live && self.current_path().is_some_and(|p| web::is_link(&p)) {
            return; // прямой эфир не перематывается
        }
        self.seeks += 1;
        if let Some(Err(e)) = self.audio.as_ref().map(|a| a.seek(seconds)) {
            self.message = format!("Перемотка не удалась: {e}");
        }
        if let Some(v) = &mut self.video {
            v.frames = ffmpeg::Frames::start(&v.path, &v.info.fitted(v.pixels), seconds.max(0.0)).ok();
        }
    }

    fn remove(&mut self, rows: &BTreeSet<usize>) {
        let len = self.state.playlist.len();
        if rows.is_empty() || rows.iter().any(|&i| i >= len) {
            return;
        }
        self.keep_for_undo();
        self.forget_ready();
        if self.current.is_some_and(|c| rows.contains(&c)) {
            self.stop();
            self.current = None;
        }
        let order: Vec<usize> = (0..len).filter(|i| !rows.contains(i)).collect();
        self.apply_order(&order);
        self.marked.clear();
        // выделение встаёт на соседнюю строку, чтобы удалять подряд
        self.selected = rows.first().copied().filter(|&i| i < order.len());
        self.marked.extend(self.selected);
        self.message = format!("Убрано: {}. Вернуть: ⌘Z", tracks(rows.len()));
        self.save();
    }

    /// Переставляет плейлист; `order` перечисляет старые номера.
    fn apply_order(&mut self, order: &[usize]) {
        let new = |old: usize| order.iter().position(|&o| o == old);
        self.current = self.current.and_then(new);
        self.selected = self.selected.and_then(new);
        self.marked = self.marked.iter().filter_map(|&i| new(i)).collect();
        let list = &self.state.playlist;
        self.state.playlist = order.iter().map(|&i| list[i].clone()).collect();
    }

    fn sort<K: PartialOrd>(&mut self, key: impl Fn(&Self, &PathBuf) -> K) {
        let keys: Vec<K> = self.state.playlist.iter().map(|p| key(self, p)).collect();
        let mut order: Vec<usize> = (0..keys.len()).collect();
        order.sort_by(|&a, &b| keys[a].partial_cmp(&keys[b]).unwrap_or(std::cmp::Ordering::Equal));
        self.rearrange(&order);
    }

    fn rearrange(&mut self, order: &[usize]) {
        self.keep_for_undo();
        self.forget_ready();
        self.apply_order(order);
        self.save();
    }

    fn clear(&mut self) {
        self.keep_for_undo();
        self.stop();
        self.message = "Список очищен. Вернуть: ⌘Z".into();
        (self.current, self.selected) = (None, None);
        self.marked.clear();
        self.state.playlist.clear();
        self.save();
    }

    fn set_speed(&mut self, speed: f32) {
        self.forget_ready();
        let path = self.current_path().unwrap_or_default();
        let at = self.audio.as_ref().map_or(0.0, |a| a.position());
        let volume = self.state.volume;
        let result = self.audio.as_mut().map(|a| a.set_speed(&path, speed, volume));
        self.message = match result {
            Some(Err(e)) => format!("Скорость не изменилась: {e}"),
            _ => String::new(),
        };
        if let Some(v) = &mut self.video {
            v.frames = ffmpeg::Frames::start(&v.path, &v.info.fitted(v.pixels), at).ok();
        }
    }

    fn speed(&self) -> f32 {
        self.audio.as_ref().map_or(1.0, |a| a.tuning.speed())
    }

    /// На шаг быстрее или медленнее.
    fn step_speed(&mut self, up: bool) {
        let now = self.speed();
        let next = if up {
            SPEEDS.iter().find(|s| **s > now)
        } else {
            SPEEDS.iter().rev().find(|s| **s < now)
        };
        if let Some(&next) = next {
            self.set_speed(next);
        }
    }

    fn mute(&mut self) {
        let volume = match self.muted.take() {
            Some(before) => before,
            None => {
                self.muted = Some(self.state.volume.max(0.05));
                0.0
            }
        };
        self.state.volume = volume;
        if let Some(a) = &self.audio {
            a.set_volume(volume);
        }
    }

    fn snapshot(&mut self) {
        let usual = || dirs::picture_dir().map(|d| d.join("Sonora"));
        let folder = self.state.settings.snapshots.clone().or_else(usual);
        let (Some(v), Some(folder)) = (&self.video, folder) else {
            return;
        };
        let shown = folder.file_name().unwrap_or_default().to_string_lossy().into_owned();
        let at = self.audio.as_ref().map_or(0.0, |a| a.position());
        let name = self.state.title(&v.path).replace(['/', ':'], "-");
        let name: String = name.chars().take(80).collect();
        let file = folder.join(format!("{name} {}.png", clock(at).replace(':', ".")));
        let path = v.path.clone();
        std::thread::spawn(move || {
            let _ = std::fs::create_dir_all(&folder);
            ffmpeg::snapshot(&path, at, &file);
        });
        self.message = format!("Снимок кадра в папке «{shown}»");
    }

    fn pick_subtitles(&mut self) {
        let dialog = rfd::FileDialog::new().add_filter("Субтитры", &["srt", "ass", "ssa", "vtt"]);
        if let (Some(file), Some(v)) = (dialog.pick_file(), &mut self.video) {
            v.load_subtitles(SubtitleSource::File(file), &self.ctx);
            self.state.subtitles = true;
        }
    }

    fn save_list(&mut self) {
        let dialog = rfd::FileDialog::new().set_file_name("Плейлист.m3u8");
        let Some(file) = dialog.add_filter("Плейлист", &["m3u8"]).save_file() else {
            return;
        };
        let items: Vec<_> = self
            .state
            .playlist
            .iter()
            .map(|p| (p.clone(), self.state.title(p), self.duration_of(p)))
            .collect();
        self.message = match std::fs::write(file, library::write_list(&items)) {
            Ok(()) => "Плейлист сохранён".into(),
            Err(e) => format!("Не удалось сохранить: {e}"),
        };
    }

    fn open_list(&mut self) {
        let dialog = rfd::FileDialog::new().add_filter("Плейлист", &["m3u", "m3u8", "pls"]);
        if let Some(file) = dialog.pick_file() {
            self.add(&[file]);
        }
    }

    fn pick_files(&mut self) {
        if let Some(files) = rfd::FileDialog::new().pick_files() {
            self.add(&files);
        }
    }

    fn pick_folder(&mut self) {
        if let Some(folder) = rfd::FileDialog::new().pick_folder() {
            self.add(&[folder]);
        }
    }

    fn toggle_shuffle(&mut self) {
        self.state.shuffle = !self.state.shuffle;
        self.played.clear();
        self.played.extend(self.current_path());
        self.forget_ready();
        self.save();
    }

    fn next_repeat(&mut self) {
        self.state.repeat = match self.state.repeat {
            Repeat::Off => Repeat::All,
            Repeat::All => Repeat::One,
            Repeat::One => Repeat::Off,
        };
        self.forget_ready();
        self.save();
    }

    /// Пункты меню вверху экрана.
    fn menu_commands(&mut self) {
        let chosen: Vec<String> = self.menu.chosen.try_iter().collect();
        for id in chosen {
            match id.as_str() {
                "about" => self.about = true,
                "update" => {
                    self.about = true;
                    self.updater.check(&self.ctx);
                }
                "files" => self.pick_files(),
                "folder" => self.pick_folder(),
                "link" => {
                    self.state.playlist_window.open = true;
                    self.link = Some(String::new());
                }
                "open-list" => self.open_list(),
                "save-list" => self.save_list(),
                "toggle" => self.toggle(),
                "next" => self.next(true),
                "previous" => self.previous(),
                "stop" => self.stop(),
                "faster" => self.step_speed(true),
                "slower" => self.step_speed(false),
                "normal" => self.set_speed(1.0),
                "shuffle" => self.toggle_shuffle(),
                "repeat" => self.next_repeat(),
                "mute" => self.mute(),
                "full" => self.toggle_full(),
                "subtitles" => self.state.subtitles = !self.state.subtitles,
                "subtitle-file" => self.pick_subtitles(),
                "snapshot" => self.snapshot(),
                "playlist" => self.show_panel(Win::Playlist),
                "video" => self.show_panel(Win::Video),
                "equalizer" => self.equalizer = !self.equalizer,
                "settings" => self.settings = !self.settings,
                "bigger" => self.step_zoom(true),
                "smaller" => self.step_zoom(false),
                "pin" => self.state.on_top = !self.state.on_top,
                "tips" => self.tips = true,
                "visual" => self.show_visual(false),
                "ambient" => self.show_visual(true),
                _ => {}
            }
        }
    }

    fn show_panel(&mut self, win: Win) {
        let panel = self.panel(win);
        panel.open = !panel.open;
        self.placed[win as usize - 1] = Placed::default();
    }

    fn is_full(&self) -> bool {
        let id = egui::ViewportId::from_hash_of(VIDEO);
        self.ctx.input(|i| {
            let video = i.raw.viewports.get(&id);
            video.is_some_and(|v| v.fullscreen.unwrap_or(false))
        })
    }

    /// Видео на весь экран и обратно.
    fn toggle_full(&mut self) {
        if !self.has_picture() {
            self.message = "Сейчас нет видео".into();
            return;
        }
        self.state.video_window.open = true;
        let full = self.is_full();
        // дочернее окно macOS на весь экран не раскрывает
        windows::detach(Win::Video.title());
        self.was_full = Instant::now();
        let id = egui::ViewportId::from_hash_of(VIDEO);
        self.ctx
            .send_viewport_cmd_to(id, egui::ViewportCommand::Fullscreen(!full));
        self.placed[1] = Placed::default();
    }

    fn current_path(&self) -> Option<PathBuf> {
        self.current
            .and_then(|i| self.state.playlist.get(i).cloned())
    }

    /// Плеер двигает сама macOS вместе с прилипшими окнами. Плейлист и видео
    /// ведём за мышью сами, чтобы чувствовался магнит.
    fn drag_window(&mut self, ui: &egui::Ui, bar: &egui::Response, win: Win) {
        if bar.drag_started() {
            let from = ui.input(|i| i.viewport().outer_rect).map(|r| r.min);
            match (win, self.mouse(), from) {
                (Win::Playlist | Win::Video, Some(mouse), Some(from)) => {
                    windows::detach(win.title());
                    self.drag = Some(Drag { win, mouse, from });
                }
                _ => ui
                    .ctx()
                    .send_viewport_cmd(egui::ViewportCommand::StartDrag),
            }
        }
        let Some(drag) = self.drag.as_ref().filter(|d| d.win == win) else {
            return;
        };
        if bar.dragged() {
            let to = drag.from + (self.mouse().unwrap_or(drag.mouse) - drag.mouse);
            let main = self.main;
            let panel = self.panel(win);
            panel.drag_to(win, main, to);
            let to = if panel.docked { panel.docked_rect(win, main).min } else { to };
            windows::move_to(win.title(), (to.to_vec2() * self.ctx.zoom_factor()).to_pos2());
            self.placed[win as usize - 1] = Placed::default();
        } else {
            self.drag = None;
            self.save();
        }
    }

    /// Мышь в точках интерфейса.
    fn mouse(&self) -> Option<egui::Vec2> {
        Some(windows::mouse()? / self.ctx.zoom_factor())
    }

    fn step_zoom(&mut self, up: bool) {
        let now = self.state.settings.zoom;
        let next = if up {
            settings::ZOOMS.iter().find(|z| **z > now + 0.01)
        } else {
            settings::ZOOMS.iter().rev().find(|z| **z < now - 0.01)
        };
        if let Some(&next) = next {
            self.state.settings.zoom = next;
            self.apply_settings(false);
        }
    }

    /// Применяет настройки вида и размера. `kind` — вид сменился.
    fn apply_settings(&mut self, kind: bool) {
        let s = &self.state.settings;
        theme::install(&self.ctx, s);
        let width = if kind { s.kind.size().0 } else { self.main.width() };
        if kind || self.ctx.zoom_factor() != s.zoom {
            self.ctx.set_zoom_factor(s.zoom);
            self.fit = Some((width, 30));
            self.placed = Default::default();
        }
        self.use_prefs();
        self.ctx.request_repaint();
        self.save();
    }

    /// Подгоняет окно плеера под вид и масштаб.
    fn fit_window(&mut self, ui: &egui::Ui) {
        let Some(size) = ui.input(|i| i.viewport().inner_rect).map(|r| r.size()) else {
            return;
        };
        let (_, least, height) = self.state.settings.kind.size();
        let Some((width, tries)) = self.fit else { return };
        let want = vec2(width.max(least), height);
        let there = (size - want).abs().max_elem() < 1.0;
        if tries == 0 || (there && tries < 27) {
            self.fit = None;
            return;
        }
        self.fit = Some((width, tries - 1));
        use egui::ViewportCommand::{InnerSize, MaxInnerSize, MinInnerSize};
        ui.ctx().send_viewport_cmd(MinInnerSize(vec2(least, height)));
        ui.ctx().send_viewport_cmd(MaxInnerSize(vec2(1600.0, height)));
        ui.ctx().send_viewport_cmd(InnerSize(want));
        ui.ctx().request_repaint_after(Duration::from_millis(30));
    }

    fn panel(&mut self, win: Win) -> &mut Panel {
        match win {
            Win::Video => &mut self.state.video_window,
            _ => &mut self.state.playlist_window,
        }
    }

    /// Держит примагниченное окно на месте, у свободного запоминает положение.
    fn place(&mut self, ui: &egui::Ui, win: Win) {
        let (Some(actual), full) = ui.input(|i| {
            let v = i.viewport();
            (v.outer_rect, v.fullscreen.unwrap_or(false))
        }) else {
            return;
        };
        if win == Win::Video && full {
            self.was_full = Instant::now();
        }
        // пока идёт раскрытие на весь экран, окно не трогаем
        if full || (win == Win::Video && self.was_full.elapsed() < Duration::from_millis(1200)) {
            ui.ctx().request_repaint_after(Duration::from_millis(300));
            return;
        }
        let main = self.main;
        let mut placed = self.placed[win as usize - 1];
        let dragging = self.drag.is_some();
        let held = self.drag.as_ref().is_some_and(|d| d.win == win);
        let panel = self.panel(win);
        if !panel.docked {
            windows::detach(win.title());
            if !dragging {
                panel.pos = actual.min.into();
                panel.size = actual.size().into();
            }
            return;
        }
        if let Some(sent) = placed.sent {
            let near = |a: f32, b: f32| (a - b).abs() < 1.5;
            if near(actual.height(), sent.height()) && near(actual.width(), sent.width()) {
                placed.settled = true;
            } else if placed.settled && win == Win::Playlist {
                // высоту поменяли мышью
                panel.size[1] = actual.height();
            }
        }
        if held {
            return;
        }
        let want = panel.docked_rect(win, main);
        if placed.sent.is_none_or(|s| s.size() != want.size()) {
            if (actual.size() - want.size()).length() > 1.0 {
                ui.ctx()
                    .send_viewport_cmd(egui::ViewportCommand::InnerSize(want.size()));
                placed.settled = false;
            }
        }
        placed.sent = Some(want);
        windows::attach(win.title());
        // вместе с плеером окно едет само; поправляем, только когда всё стоит
        if self.moved.elapsed() < Duration::from_millis(150) {
            ui.ctx().request_repaint_after(Duration::from_millis(160));
        } else if (actual.min - want.min).length() > 1.5 {
            windows::move_to(win.title(), (want.min.to_vec2() * ui.ctx().zoom_factor()).to_pos2());
        }
        self.placed[win as usize - 1] = placed;
    }

    fn side_window(&self, win: Win, title: &str, panel: Panel) -> egui::ViewportBuilder {
        let rect = if panel.docked {
            panel.docked_rect(win, self.main)
        } else {
            Rect::from_min_size(panel.pos.into(), panel.size.into())
        };
        let window = egui::ViewportBuilder::default()
            .with_title(title)
            .with_min_inner_size([300.0, 110.0])
            .with_fullsize_content_view(true)
            .with_titlebar_shown(false)
            .with_title_shown(false)
            .with_titlebar_buttons_shown(false);
        // место задаём только при появлении, дальше им управляет place()
        if self.placed[win as usize - 1].sent.is_none() && self.drag.is_none() {
            window.with_position(rect.min).with_inner_size(rect.size())
        } else {
            window
        }
    }

    /// Полоса, за которую таскают боковое окно. Двойной клик возвращает к плееру.
    fn side_bar(&mut self, ui: &mut egui::Ui, rect: Rect, win: Win, title: &str) {
        let bar = ui.interact(rect, ui.scope_id().with("bar"), Sense::click_and_drag());
        self.drag_window(ui, &bar, win);
        let bar = bar.on_hover_text("Тащите, чтобы передвинуть. Двойной щелчок отрывает или возвращает к плееру");
        if bar.double_clicked() {
            let panel = self.panel(win);
            panel.docked = !panel.docked;
            if !panel.docked {
                panel.pos[0] += 40.0;
                panel.pos[1] += 40.0;
            }
            self.placed[win as usize - 1] = Placed::default();
        }
        let p = ui.painter();
        // справа у видео кнопка, поэтому длинное название обрезаем
        let side = if win == Win::Video { 118.0 } else { 26.0 };
        let galley = {
            let font = theme::bold(11.0);
            let mut job = egui::text::LayoutJob::simple_singleline(title.into(), font, look().dim);
            job.wrap.max_width = (rect.width() - side * 2.0).max(40.0);
            job.wrap.max_rows = 1;
            job.wrap.break_anywhere = true;
            p.layout_job(job)
        };
        p.galley(rect.center() - galley.size() / 2.0, galley, look().dim);
        let close = pos2(rect.left() + 8.0, rect.center().y);
        if theme::round_button(ui, close, 10.0, Icon::Remove, "Закрыть окно", false, false)
            .clicked()
        {
            if win == Win::Video && self.is_full() {
                self.toggle_full();
                return;
            }
            self.panel(win).open = false;
            self.placed[win as usize - 1] = Placed::default();
        }
        if win == Win::Video {
            self.full_button(ui, pos2(rect.right() - 8.0, rect.center().y));
        }
    }

    fn full_button(&mut self, ui: &egui::Ui, right: Pos2) -> f32 {
        let (icon, text, hint) = if self.is_full() {
            (Icon::Shrink, "Свернуть", "Выйти из полного экрана ({full} или Esc)")
        } else {
            (Icon::Expand, "На весь экран", "Видео на весь экран ({full} или двойной щелчок по картинке)")
        };
        let hint = self.state.settings.fill(hint);
        let button = theme::pill(ui, right, Some(icon), text, &hint, false);
        if button.clicked() {
            self.toggle_full();
        }
        button.rect.left()
    }

    fn playlist_window(&mut self) {
        let panel = self.state.playlist_window;
        if !panel.open {
            return;
        }
        let window = self.side_window(Win::Playlist, "Плейлист", panel);
        let ctx = self.ctx.clone();
        let id = egui::ViewportId::from_hash_of(PLAYLIST);
        ctx.show_viewport_immediate(id, window, |ui, _| {
            self.shared_input(ui);
            self.place(ui, Win::Playlist);
            egui::CentralPanel::default()
                .frame(
                    egui::Frame::new()
                        .fill(look().body)
                        .inner_margin(egui::Margin { left: 10, right: 10, top: 0, bottom: 8 }),
                )
                .show(ui, |ui| {
                    theme::backdrop(ui.painter(), ui.ctx().content_rect(), 0.0, 0.0);
                    let (bar, _) = ui
                        .allocate_exact_size(vec2(ui.available_width(), 24.0), Sense::hover());
                    let count = self.state.playlist.len();
                    let total: f64 = self.state.playlist.iter().map(|p| self.duration_of(p)).sum();
                    let title = match count {
                        0 => "Плейлист".to_string(),
                        _ if total > 0.0 => format!("Плейлист: {}, {}", tracks(count), clock(total)),
                        _ => format!("Плейлист: {}", tracks(count)),
                    };
                    self.side_bar(ui, bar, Win::Playlist, &title);
                    if count == 0 {
                        self.link_row(ui);
                        self.empty_state(ui);
                    } else {
                        self.toolbar(ui);
                        self.link_row(ui);
                        ui.add_space(4.0);
                        self.playlist(ui);
                    }
                });
            self.drop_hint(ui);
            if ui.input(|i| i.viewport().close_requested()) {
                self.state.playlist_window.open = false;
            }
        });
    }

    fn video_window(&mut self) {
        if !self.has_picture() || !self.state.video_window.open {
            // окно закрыли: у сервиса без картинки не должно быть и звука
            if let Some(web) = self.audio.as_ref().and_then(|a| a.web.as_ref()) {
                if web.status().playing {
                    web.pause();
                }
            }
            self.placed[1] = Placed::default();
            return;
        }
        if self.state.video_window.docked {
            self.state.video_window.size = [self.main.width(), self.video_height()];
        }
        let window = self.side_window(Win::Video, "Видео", self.state.video_window);
        let ctx = self.ctx.clone();
        let id = egui::ViewportId::from_hash_of(VIDEO);
        ctx.show_viewport_immediate(id, window, |ui, _| {
            self.shared_input(ui);
            self.place(ui, Win::Video);
            egui::CentralPanel::default()
                .frame(egui::Frame::new().fill(Color32::BLACK))
                .show(ui, |ui| theme::darkly(|| self.video_view(ui)));
            self.drop_hint(ui);
            if ui.input(|i| i.viewport().close_requested()) {
                self.state.video_window.open = false;
            }
        });
    }

    fn video_view(&mut self, ui: &mut egui::Ui) {
        let (playing, now, duration) = self
            .audio
            .as_ref()
            .map_or((false, 0.0, 0.0), |a| (a.is_playing(), a.position(), a.duration));
        let speed = self.speed();
        let area = ui.max_rect();
        if self.audio.as_ref().is_some_and(|a| a.web.is_some()) {
            let mut bar = area.with_max_y(area.top() + WEB_BAR);
            bar.min.x += 8.0;
            ui.painter().rect_filled(area, 0.0, look().body);
            let title = self.current_path().map(|p| self.state.title(&p));
            self.side_bar(ui, bar, Win::Video, &title.unwrap_or_default());
            let page = area.with_min_y(bar.bottom());
            if let Some(web) = self.audio.as_ref().and_then(|a| a.web.as_ref()) {
                let zoom = ui.ctx().zoom_factor();
                let [x, y, w, h] =
                    [page.left(), page.top(), page.width(), page.height()].map(|v| v * zoom);
                web.attach("Видео", x.into(), y.into(), w.into(), h.into());
            }
            return;
        }
        let awake = self.video_awake(ui);
        let Some(video) = &mut self.video else { return };
        let size = [video.info.width, video.info.height];
        if let Some(subs) = video.incoming_subtitles.as_ref().and_then(|r| r.try_recv().ok()) {
            video.subtitles = subs;
            video.incoming_subtitles = None;
        }
        let time = video.clock.tick(now, playing, speed);
        // окно закрыто другим: звук идёт, а картинку не готовим
        if ui.input(|i| i.viewport().visible() == Some(false)) {
            video.frames = None;
            return;
        }
        if video.frames.is_none() {
            let info = video.info.fitted(video.pixels);
            video.frames = ffmpeg::Frames::start(&video.path, &info, time).ok();
        }
        // окно заметно изменилось и размер устоялся: просим кадры под него
        let wanted = area.width() * ui.ctx().pixels_per_point();
        if (wanted / video.pixels - 1.0).abs() > 0.15 {
            let since = *video.resized.get_or_insert_with(Instant::now);
            if since.elapsed() > Duration::from_millis(400) {
                video.pixels = wanted;
                video.resized = None;
                let info = video.info.fitted(wanted);
                video.frames = ffmpeg::Frames::start(&video.path, &info, time).ok();
            }
        } else {
            video.resized = None;
        }
        if let Some(frame) = video.frames.as_mut().and_then(|f| f.take(time)) {
            let image = frame.image;
            match &mut video.picture {
                Some(t) => t.set(image, egui::TextureOptions::LINEAR),
                None => {
                    video.picture =
                        Some(ui.ctx().load_texture("video", image, egui::TextureOptions::LINEAR));
                }
            }
        }
        if let Some(t) = &video.picture {
            let full = vec2(size[0] as f32, size[1] as f32);
            let full = self.aspect.map_or(full, |a| vec2(full.y * a, full.y));
            let full = if self.turn % 2 == 1 { vec2(full.y, full.x) } else { full };
            let scale = (area.width() / full.x).min(area.height() / full.y) * self.crop;
            let picture = Rect::from_center_size(area.center(), full * scale);
            // углы картинки по кругу; поворот просто сдвигает их
            let mut uv = [pos2(0.0, 0.0), pos2(1.0, 0.0), pos2(1.0, 1.0), pos2(0.0, 1.0)];
            uv.rotate_right(usize::from(self.turn));
            if self.mirror {
                uv = [uv[1], uv[0], uv[3], uv[2]];
            }
            let mut mesh = egui::Mesh::with_texture(t.id());
            let corners = [picture.left_top(), picture.right_top(), picture.right_bottom(), picture.left_bottom()];
            for (pos, uv) in corners.into_iter().zip(uv) {
                mesh.vertices.push(egui::epaint::Vertex { pos, uv, color: Color32::WHITE });
            }
            mesh.add_triangle(0, 1, 2);
            mesh.add_triangle(0, 2, 3);
            ui.painter().with_clip_rect(area).add(mesh);
        }
        // просыпаемся ровно к следующему кадру, а на паузе только пока ждём картинку
        let waiting = video.frames.as_ref().map_or(1.0, |f| f.next_in(time));
        if playing {
            let wake = Duration::from_secs_f64((waiting / f64::from(speed)).clamp(0.004, 0.05));
            ui.ctx().request_repaint_after(wake);
        } else if waiting <= 0.02 {
            ui.ctx().request_repaint_after(Duration::from_millis(50));
        }
        let line = video
            .subtitles
            .iter()
            .find(|s| {
                let time = time - video.delay;
                self.state.subtitles && s.from <= time && time < s.to
            });
        if let Some(line) = line {
            let font = theme::bold(
                (area.height() * 0.05 * self.state.settings.subtitle_size).clamp(11.0, 80.0),
            );
            let [r, g, b] = self.state.settings.subtitle_color;
            let ink = Color32::from_rgb(r, g, b);
            // кнопки снизу не должны закрывать текст
            let bars = if awake || !playing { 44.0 } else { 0.0 };
            let margin = self.state.settings.subtitle_margin.max(bars);
            let mut job = egui::text::LayoutJob::simple(
                line.text.clone(),
                font,
                ink,
                area.width() * 0.86,
            );
            job.halign = egui::Align::Center;
            let galley = ui.painter().layout_job(job);
            let at = pos2(area.center().x, if self.state.settings.subtitle_top {
                area.top() + margin
            } else {
                area.bottom() - galley.size().y - margin
            });
            let back = galley.rect.translate(at.to_vec2()).expand2(vec2(10.0, 4.0));
            if self.state.settings.subtitle_back {
                ui.painter().rect_filled(back, 6.0, Color32::from_black_alpha(150));
            }
            if self.state.settings.subtitle_outline {
                let w = (area.height() * 0.0025).clamp(0.8, 3.0);
                for k in 0..8 {
                    let a = k as f32 * std::f32::consts::FRAC_PI_4;
                    let by = vec2(a.cos(), a.sin()) * w;
                    let p = ui.painter();
                    p.galley_with_override_text_color(at + by, galley.clone(), Color32::BLACK);
                }
            }
            ui.painter().galley(at, galley, ink);
        }

        // щелчок ставит на паузу, двойной раскрывает на весь экран
        let view = ui.interact(area, ui.scope_id().with("view"), Sense::click());
        view.context_menu(|ui| self.video_menu(ui));
        self.wheel(ui);
        self.osd_text(ui, area);
        let full = ui.input(|i| i.viewport().fullscreen.unwrap_or(false));
        let leave = full && ui.input(|i| i.key_pressed(egui::Key::Escape));
        if (view.double_clicked() && self.state.settings.double_full) || leave {
            self.toggle_full();
        }
        if view.clicked() && self.state.settings.click_pause {
            self.toggle();
        }

        // полоса сверху и перемотка снизу появляются вместе с мышью
        if !awake && playing {
            if full {
                ui.ctx().set_cursor_icon(egui::CursorIcon::None);
            }
            return;
        }
        let shade = Color32::from_black_alpha(170);
        let top = Rect::from_min_size(area.min, vec2(area.width(), 28.0));
        if !full {
            ui.painter().rect_filled(top, 0.0, shade);
            let title = self
                .current_path()
                .map(|p| self.state.title(&p))
                .unwrap_or_default();
            let bar = Rect::from_min_max(top.min + vec2(8.0, 0.0), top.max);
            self.side_bar(ui, bar, Win::Video, &title);
        }
        let bottom = Rect::from_min_max(pos2(area.left(), area.bottom() - 54.0), area.max);
        let p = ui.painter().clone();
        p.rect_filled(bottom, 0.0, shade);
        let y = bottom.top() + 13.0;
        let digits = theme::digits(11.0);
        let shown = self.seeking.unwrap_or(now);
        let left = p.text(
            pos2(bottom.left() + 14.0, y),
            Align2::LEFT_CENTER,
            clock(shown),
            digits.clone(),
            look().text,
        );
        let right = p.text(
            pos2(bottom.right() - 14.0, y),
            Align2::RIGHT_CENTER,
            clock(duration),
            digits,
            look().dim,
        );
        let line = Rect::from_x_y_ranges(left.right() + 14.0..=right.left() - 14.0, y - 2.0..=y + 2.0);
        let seek = ui.interact(
            line.expand2(vec2(0.0, 12.0)),
            ui.scope_id().with("seek"),
            Sense::click_and_drag(),
        );
        if let Some(at) = seek.interact_pointer_pos() {
            let t = f64::from(((at.x - line.left()) / line.width()).clamp(0.0, 1.0)) * duration;
            if seek.clicked() || seek.drag_stopped() {
                self.seeking = None;
                self.seek(t);
            } else if seek.dragged() {
                self.seeking = Some(t);
            }
        }
        if let Some(at) = seek.hover_pos().filter(|_| duration > 0.0) {
            let part = f64::from(((at.x - line.left()) / line.width()).clamp(0.0, 1.0));
            self.thumbnail(ui, pos2(at.x, bottom.top() - 4.0), part * duration, duration);
        }
        let x = line.left() + line.width() * (shown / duration.max(0.001)).min(1.0) as f32;
        p.rect_filled(line, 2.0, look().idle);
        p.rect_filled(line.with_max_x(x), 2.0, look().accent);
        p.circle_filled(pos2(x, y), 5.0, look().text);

        let y = bottom.bottom() - 16.0;
        let at = |x: f32| pos2(bottom.left() + x, y);
        self.play_button(ui, at(20.0), 13.0, false);
        self.skip_buttons(ui, [at(48.0), at(74.0)], 12.0);
        let sound = Rect::from_min_max(at(92.0) - vec2(0.0, 10.0), at(180.0) + vec2(0.0, 10.0));
        self.volume_control(ui, sound);
        // в узком окне кнопка со словами остаётся в верхней полосе
        let mut x = bottom.right() - 8.0;
        if full || bottom.width() > 620.0 {
            x = self.full_button(ui, pos2(x, y)) - 4.0;
        } else {
            let hint = self.state.settings.fill("Видео на весь экран ({full})");
            if theme::round_button(ui, pos2(x - 12.0, y), 12.0, Icon::Expand, &hint, false, false)
                .clicked()
            {
                self.toggle_full();
            }
            x -= 28.0;
        }
        let small = |ui: &egui::Ui, x: f32, icon, hint: &str, lit| {
            theme::round_button(ui, pos2(x - 12.0, y), 12.0, icon, hint, false, lit)
        };
        let pin = self.state.on_top;
        if small(ui, x, Icon::Pin, "Поверх других окон (⌘T)", pin).clicked() {
            self.state.on_top = !pin;
        }
        x -= 28.0;
        if small(ui, x, Icon::Camera, "Снимок кадра (⇧⌘S)", false).clicked() {
            self.snapshot();
        }
        x -= 28.0;
        let more = small(ui, x, Icon::Gear, "Дорожки, субтитры, скорость, пропорции", false);
        egui::Popup::menu(&more).show(|ui| self.video_menu(ui));
        x -= 30.0;
        let subs = self.state.subtitles;
        let hint = self.state.settings.fill("Субтитры: показать или скрыть ({subtitles})");
        if theme::pill(ui, pos2(x, y), None, "CC", &hint, subs).clicked() {
            self.state.subtitles = !subs;
        }
    }

    /// Мышь двигалась недавно, и кнопки над видео видны.
    fn video_awake(&self, ui: &egui::Ui) -> bool {
        let hide = self.state.settings.hide_after;
        ui.input(|i| i.pointer.has_pointer() && i.pointer.time_since_last_movement() < hide)
            || self.drag.is_some()
            || egui::Popup::is_any_open(ui.ctx())
    }

    fn osd_text(&mut self, ui: &egui::Ui, area: Rect) {
        let Some((text, since)) = &self.osd else { return };
        let left = 1.2 - since.elapsed().as_secs_f32();
        if left <= 0.0 {
            self.osd = None;
            return;
        }
        let ink = Color32::WHITE.gamma_multiply((left * 4.0).min(1.0));
        let galley = ui.painter().layout_no_wrap(text.clone(), theme::bold(17.0), ink);
        let at = area.left_top() + vec2(16.0, 38.0);
        let back = Rect::from_min_size(at, galley.size()).expand2(vec2(9.0, 5.0));
        ui.painter().rect_filled(back, 6.0, Color32::from_black_alpha(130));
        ui.painter().galley(at, galley, ink);
        ui.ctx().request_repaint_after(Duration::from_millis(60));
    }

    /// Кадр того места, над которым стоит мышь.
    fn thumbnail(&mut self, ui: &egui::Ui, above: Pos2, time: f64, duration: f64) {
        let Some(v) = &self.video else { return };
        if let Some((place, image)) = self.thumb.incoming.as_ref().and_then(|r| r.try_recv().ok()) {
            self.thumb.incoming = None;
            self.thumb.place = place;
            self.thumb.picture = image
                .map(|i| ui.ctx().load_texture("thumb", i, egui::TextureOptions::LINEAR));
        }
        // шкала делится на сто мест, чтобы не дёргать декодер на каждый пиксель
        let slot = duration / 100.0;
        let place = (time / slot) as i64 + 1;
        let wanted = self.state.settings.thumbnails && !web::is_link(&v.path);
        if wanted && place != self.thumb.place && self.thumb.incoming.is_none() {
            let (send, receive) = channel();
            let (path, info, ctx) = (v.path.clone(), v.info.clone(), ui.ctx().clone());
            std::thread::spawn(move || {
                let image = ffmpeg::still(&path, &info, (place - 1) as f64 * slot);
                let _ = send.send((place, image));
                ctx.request_repaint();
            });
            self.thumb.incoming = Some(receive);
        }
        let p = ui.painter();
        let area = ui.max_rect();
        let near = (self.thumb.place - place).abs() <= 3;
        let size = match &self.thumb.picture {
            Some(t) if wanted && near => {
                let s = t.resolution_vec2();
                s * (128.0 / s.x.max(s.y))
            }
            _ => egui::Vec2::ZERO,
        };
        let x = above.x.clamp(area.left() + 70.0, (area.right() - 70.0).max(area.left() + 70.0));
        let bottom = above.y - 18.0;
        if let Some(t) = self.thumb.picture.as_ref().filter(|_| size.x > 0.0) {
            let rect = Rect::from_min_size(pos2(x - size.x / 2.0, bottom - size.y), size);
            p.rect_filled(rect.expand(2.0), 4.0, Color32::BLACK);
            p.image(t.id(), rect, Rect::from_min_max(Pos2::ZERO, pos2(1.0, 1.0)), Color32::WHITE);
        }
        let label = p.layout_no_wrap(clock(time), theme::digits(11.0), Color32::WHITE);
        let tag = Rect::from_center_size(pos2(x, bottom + 9.0), label.size() + vec2(8.0, 3.0));
        p.rect_filled(tag, 4.0, Color32::from_black_alpha(190));
        p.galley(tag.center() - label.size() / 2.0, label, Color32::WHITE);
    }

    /// Открывает окно визуализации; повторный вызов закрывает его.
    fn show_visual(&mut self, ambient: bool) {
        let same = self.visual && self.ambient == ambient;
        (self.visual, self.ambient) = (!same, ambient);
        self.last_visual = Instant::now();
    }

    fn visual_window(&mut self) {
        let on = self.visual && self.ambient;
        let sound = self.scenes.get(&self.state.settings.ambient).filter(|s| on && s.file().is_some());
        let sound = sound.and_then(|s| s.sound_file());
        let volume = self.state.settings.nature;
        if let Some(a) = &mut self.audio {
            a.nature(sound.as_deref(), volume);
        }
        if !self.visual || !self.ambient {
            self.scene.rest();
        }
        if !self.visual {
            return;
        }
        let window = egui::ViewportBuilder::default()
            .with_title("Визуализация")
            .with_inner_size([720.0, 405.0])
            .with_min_inner_size([360.0, 200.0])
            .with_fullsize_content_view(true)
            .with_titlebar_shown(false)
            .with_title_shown(false)
            .with_titlebar_buttons_shown(false);
        let ctx = self.ctx.clone();
        let id = egui::ViewportId::from_hash_of(VISUAL);
        ctx.show_viewport_immediate(id, window, |ui, _| {
            self.shared_input(ui);
            self.wheel(ui);
            egui::CentralPanel::default()
                .frame(egui::Frame::new().fill(Color32::BLACK))
                .show(ui, |ui| theme::darkly(|| self.visual_view(ui)));
            self.drop_hint(ui);
            if ui.input(|i| i.viewport().close_requested()) {
                self.visual = false;
            }
        });
    }

    fn scene_path(&self) -> Option<PathBuf> {
        let now = &self.state.settings.ambient;
        match self.scenes.get(now) {
            Some(scene) => scene.file(),
            None => self.state.settings.scenes.iter().find(|p| p.to_string_lossy() == now.as_str()).cloned(),
        }
    }

    /// Сцены, которые можно включить сразу: скачанные и свои.
    fn ready_scenes(&self) -> Vec<(String, String)> {
        let here = self.scenes.list.iter().filter(|s| s.file().is_some());
        let own = self.state.settings.scenes.iter();
        here.map(|s| (s.id.clone(), s.title.clone()))
            .chain(own.map(|p| (p.to_string_lossy().into_owned(), library::title(p))))
            .collect()
    }

    fn add_scene(&mut self) {
        if let Some(file) = rfd::FileDialog::new().add_filter("Видео", &["mp4", "mov", "m4v", "mkv", "webm", "avi"]).pick_file() {
            self.state.settings.ambient = file.to_string_lossy().into_owned();
            if !self.state.settings.scenes.contains(&file) {
                self.state.settings.scenes.push(file);
            }
            self.gallery = false;
            self.save();
        }
    }

    /// Выбор сцен: картинка, название и одна кнопка, скачать или включить.
    fn scene_cards(&mut self, ui: &mut egui::Ui) {
        self.scenes.refresh(ui.ctx(), false);
        let quality = self.state.settings.quality;
        let width = ui.available_width();
        let columns = ((width + 12.0) / 172.0).floor().max(1.0);
        let side = ((width - 12.0 * (columns - 1.0)) / columns - 0.5).floor();
        let card = vec2(side, side * 0.5625 + 42.0);
        let list = self.scenes.list.clone();
        ui.spacing_mut().item_spacing = vec2(12.0, 12.0);
        ui.horizontal_wrapped(|ui| {
            for scene in &list {
                let (rect, view) = ui.allocate_exact_size(card, Sense::click());
                let l = look();
                let p = ui.painter().with_clip_rect(rect);
                let here = scene.file().is_some();
                let wanted = scene.wanted(quality);
                let now = here && self.state.settings.ambient == scene.id;
                let image = rect.with_max_y(rect.bottom() - 42.0);
                p.rect_filled(rect, 8.0, l.raised);
                let light = if here || view.hovered() { Color32::WHITE } else { Color32::from_gray(170) };
                if let Some(t) = self.scenes.previews.get(&scene.id) {
                    let mut shape = egui::epaint::RectShape::filled(image, egui::CornerRadius { nw: 8, ne: 8, sw: 0, se: 0 }, light);
                    shape = shape.with_texture(t.id(), Rect::from_min_max(Pos2::ZERO, pos2(1.0, 1.0)));
                    p.add(shape);
                }
                if now {
                    p.rect_stroke(rect, 8.0, Stroke::new(2.0, l.accent), egui::StrokeKind::Inside);
                }
                let x = rect.left() + 10.0;
                p.text(pos2(x, rect.bottom() - 28.0), Align2::LEFT_CENTER, &scene.title, theme::bold(12.0), l.text);
                let part = self.scenes.loading.as_ref().filter(|x| x.0 == scene.id).map(|x| x.1);
                let state = match (part, here, wanted) {
                    (Some(part), ..) => format!("{:.0}%", part * 100.0),
                    (_, true, _) if now => "Играет".into(),
                    (_, true, _) => "Включить".into(),
                    (_, _, Some(f)) => format!("Скачать, {} МБ", f.size.div_ceil(1_000_000)),
                    _ => String::new(),
                };
                p.text(pos2(x, rect.bottom() - 12.0), Align2::LEFT_CENTER, state, theme::bold(11.0), if now || part.is_some() { l.accent } else { l.dim });
                if let Some(part) = part {
                    let bar = Rect::from_min_size(image.left_bottom() - vec2(0.0, 3.0), vec2(image.width() * part, 3.0));
                    p.rect_filled(bar, 0.0, l.accent);
                }
                let hint = match part {
                    Some(_) => "Скачивается. Щелчок отменит".to_owned(),
                    None if here => format!("Включить. Правый щелчок: удалить с диска\nВидео: {}", scene.credit),
                    None => format!("Скачать и включить\nВидео: {}", scene.credit),
                };
                view.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, &scene.title));
                if view.clicked() {
                    if part.is_some() {
                        self.scenes.cancel();
                    } else if here {
                        self.state.settings.ambient = scene.id.clone();
                        self.gallery = false;
                        self.save();
                        if !(self.visual && self.ambient) {
                            self.show_visual(true);
                        }
                    } else {
                        self.scenes.download(&scene.id, quality, ui.ctx());
                    }
                }
                if here {
                    view.context_menu(|ui| {
                        if let Some(f) = wanted {
                            if ui.button(format!("Скачать в {}p, {} МБ", f.height, f.size.div_ceil(1_000_000))).clicked() {
                                self.scenes.download(&scene.id, quality, ui.ctx());
                                ui.close();
                            }
                        }
                        if ui.button("Удалить с диска").clicked() {
                            self.scenes.remove(&scene.id);
                            ui.close();
                        }
                    });
                }
                if !hint.is_empty() {
                    view.on_hover_text(hint);
                }
            }
        });
        if let Some(e) = self.scenes.error.clone() {
            ui.horizontal(|ui| {
                ui.label(format!("Не получилось: {e}."));
                if ui.button("Ещё раз").clicked() {
                    self.scenes.refresh(ui.ctx(), true);
                }
            });
        } else if self.scenes.asking && list.is_empty() {
            ui.label("Загружаю список сцен…");
        }
    }

    /// Выбор сцены во всё окно Ambient mode.
    fn gallery_view(&mut self, ui: &mut egui::Ui, area: Rect) {
        let inside = area.shrink2(vec2((area.width() * 0.06).max(18.0), 0.0));
        let inside = inside.with_min_y(area.top() + 44.0).with_max_y(area.bottom() - 12.0);
        ui.scope_builder(egui::UiBuilder::new().max_rect(inside), |ui| {
            ui.visuals_mut().override_text_color = Some(Color32::from_gray(215));
            egui::ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
                ui.label(egui::RichText::new("Приглушите свет и включите спокойную музыку").font(theme::bold(17.0)));
                ui.label("Выберите сцену. Она скачается один раз и будет идти по кругу, в окне или на весь экран.");
                ui.add_space(10.0);
                self.scene_cards(ui);
                ui.add_space(6.0);
                ui.horizontal(|ui| {
                    if ui.button("Своё видео…").on_hover_text("Любое видео с диска, тоже по кругу").clicked() {
                        self.add_scene();
                    }
                    let name = format!("Качество: {}", self.quality_name());
                    ui.menu_button(name, |ui| self.quality_menu(ui));
                });
            });
        });
    }

    fn quality_name(&self) -> String {
        match self.state.settings.quality {
            0 => format!("авто, {}", height_name(visual::best_height())),
            height => height_name(height),
        }
    }

    fn visual_view(&mut self, ui: &mut egui::Ui) {
        let area = ui.max_rect();
        let dt = self.last_visual.elapsed().as_secs_f32().min(0.1);
        self.last_visual = Instant::now();
        let playing = self.audio.as_ref().is_some_and(Audio::is_playing);
        // окно закрыто другими: не тратим батарею
        let seen = windows::shown("Визуализация");
        if self.ambient {
            let height = match self.state.settings.quality {
                0 => visual::best_height(),
                height => height,
            };
            let dim = self.state.settings.dim;
            match self.scene_path() {
                Some(path) if seen => self.scene.paint(ui, area, &path, height, dim, dt),
                Some(_) => self.scene.rest(),
                None => {}
            }
        } else if seen {
            let wave = match &self.audio {
                Some(a) if playing => a.tap.samples(),
                _ => vec![0.0; 2048],
            };
            let kind = self.state.settings.visual;
            self.painter.paint(ui.painter(), area, kind, &self.meter, &wave, dt);
        }
        if seen {
            // без сцены рисовать нечего, кроме списка
            let still = self.ambient && self.scene_path().is_none();
            let fps = if still { 2 } else if self.ambient { 30 } else { self.state.settings.visual_fps.max(15) };
            ui.ctx().request_repaint_after(Duration::from_secs_f32(1.0 / fps as f32));
        }

        let full = ui.input(|i| i.viewport().fullscreen.unwrap_or(false));
        let flip = |ui: &egui::Ui| {
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::Fullscreen(!full));
        };
        let view = ui.interact(area, ui.scope_id().with("visual"), Sense::click_and_drag());
        if view.drag_started() && !full {
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::StartDrag);
        }
        if view.double_clicked() || (full && ui.input(|i| i.key_pressed(egui::Key::Escape))) {
            flip(ui);
        }
        let gallery = self.ambient && (self.gallery || self.scene_path().is_none() || self.scene.failed);
        let awake = ui.input(|i| {
            i.pointer.has_pointer()
                && i.pointer.time_since_last_movement() < self.state.settings.hide_after
        }) || egui::Popup::is_any_open(ui.ctx())
            || gallery;
        if !awake {
            if full {
                ui.ctx().set_cursor_icon(egui::CursorIcon::None);
            }
            return;
        }
        let p = ui.painter().clone();
        let top = area.with_max_y(area.top() + 30.0);
        p.rect_filled(top, 0.0, Color32::from_black_alpha(150));
        let y = top.center().y;
        let close = pos2(top.left() + 16.0, y);
        if theme::round_button(ui, close, 10.0, Icon::Remove, "Закрыть окно", false, false).clicked() {
            if full {
                flip(ui);
            }
            self.visual = false;
        }
        let (icon, text, hint) = if full {
            (Icon::Shrink, "Свернуть", "Выйти из полного экрана (Esc)")
        } else {
            (Icon::Expand, "На весь экран", "На весь экран (или двойной щелчок)")
        };
        let button = theme::pill(ui, pos2(top.right() - 8.0, y), Some(icon), text, hint, false);
        if button.clicked() {
            flip(ui);
        }
        let ambient = theme::pill(ui, pos2(top.center().x + 98.0, y), None, "Ambient mode", "Тёмные спокойные сцены под вашу музыку (⌘5)", self.ambient);
        let music = theme::pill(ui, pos2(ambient.rect.left() - 4.0, y), None, "Визуализация", "Рисует саму музыку (⌘4)", !self.ambient);
        if ambient.clicked() {
            self.ambient = true;
        }
        if music.clicked() {
            self.ambient = false;
        }

        if gallery {
            p.rect_filled(area.with_min_y(top.bottom()), 0.0, Color32::from_black_alpha(205));
            self.gallery_view(ui, area);
            return;
        }
        let bottom = area.with_min_y(area.bottom() - 34.0);
        p.rect_filled(bottom, 0.0, Color32::from_black_alpha(150));
        ui.scope_builder(
            egui::UiBuilder::new()
                .max_rect(bottom.shrink2(vec2(10.0, 4.0)))
                .layout(egui::Layout::left_to_right(egui::Align::Center)),
            |ui| self.visual_bar(ui),
        );
    }

    fn visual_bar(&mut self, ui: &mut egui::Ui) {
        // список раскрывается вверх, а цвета тёмные, как и всё окно
        ui.visuals_mut().override_text_color = Some(Color32::WHITE);
        ui.visuals_mut().widgets.inactive.weak_bg_fill = look().raised;
        ui.visuals_mut().widgets.hovered.weak_bg_fill = look().hover;
        let ready = self.ready_scenes();
        let names: Vec<String> = if self.ambient {
            ready.iter().map(|s| s.1.clone()).collect()
        } else {
            visual::NAMES.iter().map(|n| (*n).to_owned()).collect()
        };
        if names.is_empty() {
            return;
        }
        let now = if self.ambient {
            ready.iter().position(|s| s.0 == self.state.settings.ambient).unwrap_or(0)
        } else {
            self.state.settings.visual
        };
        let mut pick = now.min(names.len() - 1);
        if ui.button("◀").on_hover_text("Предыдущая картинка").clicked() {
            pick = (pick + names.len() - 1) % names.len();
        }
        let list = ui.add(egui::Button::new(&names[pick]).min_size(vec2(118.0, 0.0)));
        egui::Popup::menu(&list).show(|ui| {
            for (i, name) in names.iter().enumerate() {
                if ui.selectable_label(i == pick, name).clicked() {
                    pick = i;
                    ui.close();
                }
            }
        });
        list.on_hover_text("Выбрать картинку");
        if ui.button("▶").on_hover_text("Следующая картинка").clicked() {
            pick = (pick + 1) % names.len();
        }
        if pick != now {
            if self.ambient {
                self.state.settings.ambient = ready[pick].0.clone();
            } else {
                self.state.settings.visual = pick;
            }
            self.save();
        }
        if !self.ambient {
            return;
        }
        if ui.button("Все сцены").on_hover_text("Скачать другие или добавить своё видео").clicked() {
            self.gallery = true;
        }
        let own = self.state.settings.scenes.iter().position(|p| p.to_string_lossy() == self.state.settings.ambient);
        if let Some(own) = own {
            if ui.button("Убрать").on_hover_text("Убрать эту сцену из списка. Файл останется").clicked() {
                self.state.settings.scenes.remove(own);
                self.state.settings.ambient = self.ready_scenes().first().map(|s| s.0.clone()).unwrap_or_default();
                self.save();
            }
        }
        ui.menu_button("Качество", |ui| self.quality_menu(ui))
            .response
            .on_hover_text("Чем выше, тем чётче картинка и больше работы процессору");
        ui.spacing_mut().slider_width = 70.0;
        let set = |ui: &mut egui::Ui, name: &str, value: &mut f32, max: f32, hint: &str| {
            ui.label(name);
            let slider = egui::Slider::new(value, 0.0..=max).show_value(false);
            ui.add(slider).on_hover_text(hint).drag_stopped()
        };
        let mut changed = set(ui, "Темнее", &mut self.state.settings.dim, 0.8, "Приглушить картинку, чтобы отдыхали глаза");
        let sound = self.scenes.get(&self.state.settings.ambient).and_then(|s| s.sound_file());
        if sound.is_some() {
            changed |= set(ui, "Звуки", &mut self.state.settings.nature, 1.0, "Треск огня, дождь или прибой поверх музыки");
        }
        if changed {
            self.save();
        }
    }

    fn quality_menu(&mut self, ui: &mut egui::Ui) {
        let auto = format!("Авто, для этого Mac {}", height_name(visual::best_height()));
        let list = [(0, auto.as_str()), (720, "720p, экономно"), (1080, "1080p"), (1440, "1440p"), (2160, "4K")];
        for (value, name) in list {
            if ui.selectable_label(self.state.settings.quality == value, name).clicked() {
                self.state.settings.quality = value;
                self.save();
                ui.close();
            }
        }
    }

    fn speed_menu(&mut self, ui: &mut egui::Ui) {
        let now = self.speed();
        for speed in SPEEDS {
            let text = if speed == 1.0 { "Обычная".into() } else { format!("{speed}×") };
            if ui.selectable_label(now == speed, text).clicked() {
                self.set_speed(speed);
                ui.close();
            }
        }
    }

    /// Меню видео: по правому щелчку и по кнопке «Настройки».
    fn video_menu(&mut self, ui: &mut egui::Ui) {
        ui.set_min_width(190.0);
        ui.menu_button("Скорость", |ui| self.speed_menu(ui));
        let (sounds, subtitles, track) = self.audio.as_ref().map_or_else(Default::default, |a| {
            let track = a.tuning.track.load(Ordering::Relaxed);
            (a.sounds.clone(), a.subtitles.clone(), track)
        });
        if sounds.len() > 1 {
            ui.menu_button("Звуковая дорожка", |ui| {
                for (i, name) in sounds.iter().enumerate() {
                    if ui.selectable_label(i == track, name).clicked() {
                        if let Some(Err(e)) = self.audio.as_ref().map(|a| a.set_track(i)) {
                            self.message = format!("Дорожка не включилась: {e}");
                        }
                        ui.close();
                    }
                }
            });
        }
        ui.menu_button("Субтитры", |ui| {
            if ui.selectable_label(!self.state.subtitles, "Выключены").clicked() {
                self.state.subtitles = false;
                ui.close();
            }
            let mut pick = None;
            if let Some(v) = &self.video {
                let on = self.state.subtitles;
                if ui.selectable_label(on && v.source == SubtitleSource::Auto, "Автоматически").clicked() {
                    pick = Some(SubtitleSource::Auto);
                }
                for (i, name) in subtitles.iter().enumerate() {
                    let source = SubtitleSource::Track(i);
                    if ui.selectable_label(on && v.source == source, name).clicked() {
                        pick = Some(source);
                    }
                }
            }
            if let (Some(source), Some(v)) = (pick, &mut self.video) {
                v.load_subtitles(source, &self.ctx);
                self.state.subtitles = true;
                ui.close();
            }
            if ui.button("Загрузить из файла…").clicked() {
                ui.close();
                self.pick_subtitles();
            }
            ui.separator();
            if let Some(v) = &mut self.video {
                ui.label(format!("Сдвиг: {:+.1} с", v.delay));
                ui.horizontal(|ui| {
                    if ui.small_button("Раньше").clicked() {
                        v.delay -= 0.5;
                    }
                    if ui.small_button("Позже").clicked() {
                        v.delay += 0.5;
                    }
                });
            }
        });
        ui.menu_button("Пропорции", |ui| {
            let list = [
                ("Как в файле", None),
                ("16:9", Some(16.0 / 9.0)),
                ("4:3", Some(4.0 / 3.0)),
                ("2.35:1", Some(2.35)),
            ];
            for (name, value) in list {
                if ui.selectable_label(self.aspect == value, name).clicked() {
                    self.aspect = value;
                    ui.close();
                }
            }
        });
        ui.menu_button("Поворот и размер", |ui| {
            if ui.button("Повернуть вправо").clicked() {
                self.turn = (self.turn + 1) % 4;
            }
            ui.checkbox(&mut self.mirror, "Отразить");
            for (value, name) in [(1.0, "Обычный размер"), (1.15, "Крупнее на 15%"), (1.33, "Крупнее на треть")] {
                if ui.selectable_label(self.crop == value, name).clicked() {
                    self.crop = value;
                    ui.close();
                }
            }
        });
        if ui.button("Снимок кадра").clicked() {
            self.snapshot();
            ui.close();
        }
        let top = if self.state.on_top { "Не держать поверх окон" } else { "Держать поверх окон" };
        if ui.button(top).clicked() {
            self.state.on_top = !self.state.on_top;
            ui.close();
        }
    }

    /// Динамик выключает звук, полоска меняет громкость.
    fn volume_control(&mut self, ui: &egui::Ui, rect: Rect) {
        let icon = if self.state.volume <= 0.0 { Icon::Muted } else { Icon::Speaker };
        let hint = if self.muted.is_some() { "Включить звук ({mute})" } else { "Выключить звук ({mute})" };
        let hint = self.state.settings.fill(hint);
        let c = pos2(rect.left() + 8.0, rect.center().y);
        if theme::round_button(ui, c, 11.0, icon, &hint, false, false).clicked() {
            self.mute();
        }
        let before = self.volume_dirty;
        let (changed, released) = theme::volume(ui, rect, &mut self.state.volume);
        if changed {
            self.volume_dirty = true;
            self.muted = None;
            if let Some(a) = &self.audio {
                a.set_volume(self.state.volume);
            }
        }
        if released && (before || changed) {
            self.volume_dirty = false;
            self.save();
        }
    }

    /// Клавиши и брошенные файлы работают в любом из окон.
    fn shared_input(&mut self, ui: &egui::Ui) {
        let dropped: Vec<PathBuf> = ui.input(|i| {
            i.raw
                .dropped_files
                .iter()
                .map(|f| f.path().to_path_buf())
                .collect()
        });
        if !dropped.is_empty() {
            self.add(&dropped);
        }
        self.keys(ui.ctx());
    }

    /// Верх плеера: за него тащат всю связку окон.
    fn title_bar(&mut self, ui: &mut egui::Ui) {
        let (rect, bar) =
            ui.allocate_exact_size(vec2(ui.available_width(), 28.0), Sense::click_and_drag());
        self.drag_window(ui, &bar, Win::Main);
        let y = rect.center().y;
        let mut x = rect.right() - 10.0;
        let mut button = |icon, hint: &str, lit| {
            let c = pos2(x, y);
            x -= 26.0;
            (theme::round_button(ui, c, 11.0, icon, hint, false, lit).clicked(), c)
        };
        let list = self.state.playlist_window.open;
        if button(Icon::List, "Плейлист (⌘1)", list).0 {
            self.show_panel(Win::Playlist);
        }
        if self.has_picture() {
            let on = self.state.video_window.open;
            if button(Icon::Film, "Окно видео (⌘3)", on).0 {
                self.show_panel(Win::Video);
            }
        }
        if button(Icon::Moon, "Ambient mode: тёмные спокойные сцены под музыку (⌘5)", self.visual && self.ambient).0 {
            self.show_visual(true);
        }
        if button(Icon::Spark, "Визуализация музыки (⌘4)", self.visual && !self.ambient).0 {
            self.show_visual(false);
        }
        let on = self.state.equalizer.on;
        if button(Icon::Sliders, "Эквалайзер: басы и высокие частоты (⌘2)", on).0 {
            self.equalizer = !self.equalizer;
        }
        let fresh = matches!(
            self.updater.status,
            update::Status::Available(_) | update::Status::Ready
        );
        let hint = if fresh { "Настройки. Вышла новая версия" } else { "Настройки: вид, размер, клавиши (⌘,)" };
        let (clicked, c) = button(Icon::Gear, hint, false);
        if clicked {
            self.settings = !self.settings;
            if fresh {
                self.page = PAGES.len() - 1;
            }
        }
        if fresh {
            ui.painter().circle_filled(c + vec2(7.0, -7.0), 3.0, look().accent);
        }
        if look().kind != Kind::Minimal {
            ui.painter().text(
                rect.center(),
                Align2::CENTER_CENTER,
                if look().kind == Kind::Future { "S O N O R A" } else { windows::NAME },
                theme::bold(11.0),
                look().dim,
            );
        }
    }

    /// Мелодия, которая лежит внутри приложения.
    fn theme_tune() -> Option<PathBuf> {
        let contents = std::env::current_exe().ok()?.parent()?.parent()?.to_path_buf();
        Some(contents.join("Resources/Sonora Theme.m4a")).filter(|p| p.is_file())
    }

    fn equalizer_window(&mut self) {
        if !self.equalizer {
            return;
        }
        let window = egui::ViewportBuilder::default()
            .with_title("Эквалайзер")
            .with_inner_size([440.0, 236.0])
            .with_resizable(false)
            .with_fullsize_content_view(true)
            .with_titlebar_shown(false)
            .with_title_shown(false);
        let ctx = self.ctx.clone();
        let id = egui::ViewportId::from_hash_of(EQUALIZER);
        let before = self.state.equalizer;
        ctx.show_viewport_immediate(id, window, |ui, _| {
            self.shared_input(ui);
            let frame = egui::Frame::new()
                .fill(look().body)
                .inner_margin(egui::Margin { left: 12, right: 12, top: 0, bottom: 10 });
            egui::CentralPanel::default().frame(frame).show(ui, |ui| self.equalizer_view(ui));
            let esc = ui.input(|i| i.key_pressed(egui::Key::Escape));
            if esc || ui.input(|i| i.viewport().close_requested()) {
                self.equalizer = false;
            }
            let released = ui.input(|i| i.pointer.any_released());
            if released || !self.equalizer {
                self.save();
            }
        });
        if self.state.equalizer != before {
            if let Some(a) = &self.audio {
                a.equalizer.set(self.state.equalizer);
            }
        }
    }

    fn equalizer_view(&mut self, ui: &mut egui::Ui) {
        let (bar, drag) =
            ui.allocate_exact_size(vec2(ui.available_width(), 28.0), Sense::click_and_drag());
        if drag.drag_started() {
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::StartDrag);
        }
        ui.painter().text(
            bar.center(),
            Align2::CENTER_CENTER,
            "Эквалайзер",
            theme::bold(11.0),
            look().dim,
        );
        theme::backdrop(ui.painter(), ui.ctx().content_rect(), 0.0, 0.0);
        let eq = &mut self.state.equalizer;
        ui.horizontal(|ui| {
            let (text, color, fill) = if eq.on {
                ("Включён", look().on_accent, look().accent)
            } else {
                ("Выключен", look().text, look().raised)
            };
            let text = egui::RichText::new(text).font(theme::bold(11.5)).color(color);
            let button = egui::Button::new(text).fill(fill).min_size(vec2(78.0, 0.0));
            if ui.add(button).clicked() {
                eq.on = !eq.on;
            }
            let name = eq.preset().unwrap_or("Свои настройки");
            egui::ComboBox::from_id_salt("preset")
                .selected_text(name)
                .width(150.0)
                .show_ui(ui, |ui| {
                    for (title, bands) in eq::PRESETS {
                        if ui.selectable_label(name == title, title).clicked() {
                            // запас, чтобы поднятые полосы не упирались в предел
                            let top = bands.iter().copied().fold(0.0, f32::max);
                            *eq = eq::Settings { on: true, pre: -top / 2.0, bands };
                        }
                    }
                });
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.button("Сбросить").clicked() {
                    *eq = eq::Settings { on: eq.on, ..Default::default() };
                }
            });
        });
        ui.add_space(6.0);
        let (card, _) = ui.allocate_exact_size(ui.available_size(), Sense::hover());
        let p = ui.painter().clone();
        p.rect_filled(card, 8.0, look().display);
        theme::outline(&p, card, 8, look().edge);
        let rail = card.shrink2(vec2(18.0, 24.0));
        for db in [-1.0, -0.5, 0.0, 0.5, 1.0] {
            let y = rail.center().y - db * rail.height() / 2.0;
            let color = if db == 0.0 { look().idle } else { look().edge };
            p.line_segment([pos2(rail.left() + 34.0, y), pos2(rail.right() + 14.0, y)], Stroke::new(1.0, color));
        }
        let labels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"];
        let on = eq.on;
        let mut moved = false;
        let step = (rail.width() - 52.0) / 9.0;
        let values = std::iter::once(&mut eq.pre).chain(&mut eq.bands);
        for (i, value) in values.enumerate() {
            let (x, label) = match i {
                0 => (rail.left() + 4.0, "Общий"),
                _ => (rail.left() + 52.0 + (i - 1) as f32 * step, labels[i - 1]),
            };
            let area = Rect::from_x_y_ranges(x - 14.0..=x + 14.0, rail.top() - 10.0..=rail.bottom() + 10.0);
            let slider = ui.interact(area, ui.scope_id().with(("band", i)), Sense::click_and_drag());
            slider.widget_info(|| egui::WidgetInfo::slider(true, f64::from(*value), label));
            if slider.double_clicked() {
                *value = 0.0;
                moved = true;
            } else if let Some(at) = slider.interact_pointer_pos() {
                let v = (rail.center().y - at.y) / (rail.height() / 2.0) * eq::RANGE;
                let v = (v * 2.0).round() / 2.0;
                // около нуля прилипает
                let v = if v.abs() < 0.8 { 0.0 } else { v.clamp(-eq::RANGE, eq::RANGE) };
                moved |= v != *value;
                *value = v;
            }
            let y = rail.center().y - *value / eq::RANGE * rail.height() / 2.0;
            let color = if on { look().accent } else { look().dim };
            let track = Rect::from_x_y_ranges(x - 2.0..=x + 2.0, rail.y_range());
            p.rect_filled(track, 2.0, look().idle);
            let fill = Rect::from_two_pos(pos2(x - 2.0, rail.center().y), pos2(x + 2.0, y));
            p.rect_filled(fill, 2.0, color);
            let held = slider.hovered() || slider.dragged();
            p.circle_filled(pos2(x, y), if held { 7.0 } else { 5.5 }, if on { look().text } else { look().dim });
            let shown = if *value == 0.0 { "0".into() } else { format!("{value:+}") };
            p.text(pos2(x, card.top() + 10.0), Align2::CENTER_CENTER, shown, theme::digits(9.5), if held { look().text } else { look().dim });
            p.text(pos2(x, card.bottom() - 10.0), Align2::CENTER_CENTER, label, theme::regular(10.0), look().dim);
        }
        if moved {
            eq.on = true; // тронули ползунок, значит хотят слышать
        }
    }

    /// Проверка и установка новой версии.
    fn update_row(&mut self, ui: &mut egui::Ui) {
        use update::Status;
        let Some(home) = update::Updater::home() else {
            return;
        };
        ui.add_space(6.0);
        ui.horizontal_wrapped(|ui| match self.updater.status.clone() {
            Status::Available(release) => {
                let text = egui::RichText::new(format!("Обновить до {}", release.version))
                    .font(theme::bold(13.0))
                    .color(look().on_accent);
                let button = ui.add(egui::Button::new(text).fill(look().accent));
                if button.on_hover_text(&release.notes).clicked() {
                    self.updater.install(&self.ctx);
                }
                ui.label("Вышла новая версия");
            }
            Status::Loading(part) => {
                ui.add(egui::ProgressBar::new(part).desired_width(180.0));
                ui.label(format!("Скачиваю, {:.0}%", part * 100.0));
            }
            Status::Installing => {
                ui.spinner();
                ui.label("Проверяю и устанавливаю");
            }
            Status::Ready => {
                let text = egui::RichText::new("Перезапустить").color(look().on_accent);
                if ui.add(egui::Button::new(text).fill(look().accent)).clicked() {
                    self.remember_place();
                    self.save();
                    update::relaunch();
                    self.ctx.send_viewport_cmd_to(
                        egui::ViewportId::ROOT,
                        egui::ViewportCommand::Close,
                    );
                }
                ui.label("Новая версия установлена");
            }
            status => {
                let checking = status == Status::Checking;
                let button = egui::Button::new("Проверить обновления");
                if ui.add_enabled(!checking, button).clicked() {
                    self.updater.check(&self.ctx);
                }
                ui.label(match status {
                    Status::Checking => "Проверяю…".into(),
                    Status::Latest => "У вас последняя версия".into(),
                    Status::Failed(e) => format!("Не получилось: {e}"),
                    _ => String::new(),
                });
            }
        });
        ui.horizontal(|ui| {
            ui.checkbox(&mut self.state.auto_update, "Проверять раз в день");
            ui.hyperlink_to("Исходный код на GitHub", home);
        });
    }

    fn settings_window(&mut self) {
        if !self.settings {
            return;
        }
        let window = egui::ViewportBuilder::default()
            .with_title("Настройки Sonora")
            .with_inner_size([590.0, 430.0])
            .with_min_inner_size([460.0, 280.0])
            .with_fullsize_content_view(true)
            .with_titlebar_shown(false)
            .with_title_shown(false);
        let ctx = self.ctx.clone();
        let id = egui::ViewportId::from_hash_of(SETTINGS);
        let (before, level) = (self.state.settings.clone(), self.state.leveling);
        ctx.show_viewport_immediate(id, window, |ui, _| {
            let frame = egui::Frame::new()
                .fill(look().body)
                .inner_margin(egui::Margin { left: 10, right: 10, top: 0, bottom: 10 });
            egui::CentralPanel::default().frame(frame).show(ui, |ui| {
                theme::backdrop(ui.painter(), ui.ctx().content_rect(), 0.0, 0.0);
                self.settings_view(ui);
            });
            let esc = ui.input(|i| i.key_pressed(egui::Key::Escape)) && self.binding.is_none();
            if esc || ui.input(|i| i.viewport().close_requested()) {
                self.settings = false;
                self.save();
            }
        });
        if self.state.settings != before {
            self.apply_settings(self.state.settings.kind != before.kind);
        }
        if self.state.leveling != level {
            self.apply_leveling();
        }
    }

    fn settings_view(&mut self, ui: &mut egui::Ui) {
        let (bar, drag) =
            ui.allocate_exact_size(vec2(ui.available_width(), 30.0), Sense::click_and_drag());
        if drag.drag_started() {
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::StartDrag);
        }
        ui.painter().text(bar.center(), Align2::CENTER_CENTER, "Настройки", theme::bold(11.5), look().dim);
        let area = ui.available_rect_before_wrap();
        let side = area.with_max_x(area.left() + 122.0);
        ui.scope_builder(egui::UiBuilder::new().max_rect(side), |ui| {
            ui.spacing_mut().item_spacing.y = 2.0;
            for (i, name) in PAGES.iter().enumerate() {
                let (rect, tab) = ui.allocate_exact_size(vec2(118.0, 26.0), Sense::click());
                tab.widget_info(|| {
                    egui::WidgetInfo::selected(egui::Role::Button, true, self.page == i, *name)
                });
                let color = if self.page == i {
                    ui.painter().rect_filled(rect, 5.0, look().raised);
                    look().accent
                } else if tab.hovered() {
                    look().text
                } else {
                    look().dim
                };
                let at = rect.left_center() + vec2(10.0, 0.0);
                ui.painter().text(at, Align2::LEFT_CENTER, name, theme::bold(12.0), color);
                if tab.clicked() {
                    self.page = i;
                    self.devices = if i == 2 { Audio::devices() } else { Vec::new() };
                    self.binding = None;
                }
            }
        });
        let page = area.with_min_x(side.right() + 10.0);
        ui.scope_builder(egui::UiBuilder::new().max_rect(page), |ui| {
            egui::ScrollArea::vertical()
                .id_salt(self.page)
                .auto_shrink(false)
                .show(ui, |ui| {
                    ui.spacing_mut().item_spacing.y = 7.0;
                    match self.page {
                        0 => self.look_page(ui),
                        1 => self.start_page(ui),
                        2 => self.sound_page(ui),
                        3 => self.video_page(ui),
                        4 => self.subtitle_page(ui),
                        5 => self.list_page(ui),
                        6 => self.control_page(ui),
                        7 => self.keys_page(ui),
                        8 => self.visual_page(ui),
                        9 => self.network_page(ui),
                        _ => self.about_page(ui),
                    }
                });
        });
    }

    fn look_page(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.state.settings;
        ui.horizontal(|ui| {
            let width = (ui.available_width() - 26.0) / 3.0;
            for (kind, name) in Kind::ALL {
                let (rect, card) = ui.allocate_exact_size(vec2(width, 74.0), Sense::click());
                card.widget_info(|| {
                    egui::WidgetInfo::selected(egui::Role::RadioButton, true, s.kind == kind, name)
                });
                sample_card(ui.painter(), rect, kind, look().light, name, s.kind == kind);
                if card.clicked() {
                    s.kind = kind;
                }
            }
        });
        row(ui, "Фон", |ui| {
            for (value, name) in [
                (Mode::Dark, "Тёмный"),
                (Mode::Light, "Светлый"),
                (Mode::System, "Как в macOS"),
            ] {
                ui.selectable_value(&mut s.mode, value, name);
            }
        });
        row(ui, "Размер", |ui| {
            let name = format!("{:.0}%", s.zoom * 100.0);
            egui::ComboBox::from_id_salt("zoom").selected_text(name).show_ui(ui, |ui| {
                for zoom in settings::ZOOMS {
                    ui.selectable_value(&mut s.zoom, zoom, format!("{:.0}%", zoom * 100.0));
                }
            });
            ui.label("или ⌘+ и ⌘-");
        });
        row(ui, "Цвет", |ui| {
            ui.spacing_mut().item_spacing.x = 3.0;
            let own = theme::sample(s.kind, look().light).accent;
            if swatch(ui, own, s.accent.is_none(), "Как в виде") {
                s.accent = None;
            }
            for (rgb, name) in COLORS {
                let [r, g, b] = rgb;
                if swatch(ui, Color32::from_rgb(r, g, b), s.accent == Some(rgb), name) {
                    s.accent = Some(rgb);
                }
            }
            let now = look().accent;
            let mut rgb = [now.r(), now.g(), now.b()];
            let picker = ui.color_edit_button_srgb(&mut rgb);
            if picker.changed() {
                s.accent = Some(rgb);
            }
            picker.on_hover_text("Любой свой цвет");
        });
        row(ui, "Спектр", |ui| {
            let name = Spectrum::ALL.iter().find(|k| k.0 == s.spectrum).map_or("", |k| k.1);
            egui::ComboBox::from_id_salt("spectrum").selected_text(name).show_ui(ui, |ui| {
                for (value, name) in Spectrum::ALL {
                    ui.selectable_value(&mut s.spectrum, value, name);
                }
            });
        });
        ui.checkbox(&mut s.rainbow, "Спектр от зелёного к красному");
        ui.checkbox(&mut s.peaks, "Падающие пики над спектром");
        ui.checkbox(&mut s.hints, "Подсказки при наведении мыши");
        ui.checkbox(&mut self.state.on_top, "Держать поверх других окон");
        ui.checkbox(&mut self.state.remaining, "Показывать оставшееся время");
        self.reset_button(ui);
    }

    /// Возвращает все настройки, кроме клавиш и ширины окна.
    fn reset_button(&mut self, ui: &mut egui::Ui) {
        ui.add_space(4.0);
        if ui.button("Вернуть всё как было").on_hover_text("Все настройки, кроме клавиш").clicked() {
            let s = &mut self.state.settings;
            *s = settings::Settings {
                keys: std::mem::take(&mut s.keys),
                width: s.width,
                layout: s.layout,
                ..Default::default()
            };
        }
    }

    fn start_page(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.state.settings;
        ui.checkbox(&mut s.resume, "Открывать последний трек при запуске");
        ui.add_enabled_ui(s.resume, |ui| {
            ui.checkbox(&mut s.autoplay, "И сразу его включать");
        });
        ui.checkbox(&mut s.places, "Помнить место в длинных записях");
        ui.checkbox(&mut s.open_paused, "Открывать файлы на паузе");
        ui.checkbox(&mut s.auto_next, "Сам переходить к следующему");
        ui.checkbox(&mut s.media_keys, "Клавиши музыки на клавиатуре и наушниках");
        row(ui, "Громкость", |ui| {
            let mut fixed = s.start_volume.is_some();
            if ui.checkbox(&mut fixed, "При запуске всегда").changed() {
                s.start_volume = fixed.then_some(0.8);
            }
            if let Some(v) = &mut s.start_volume {
                ui.add(egui::Slider::new(v, 0.0..=1.0).custom_formatter(|v, _| format!("{:.0}%", v * 100.0)));
            }
        });
        ui.add_space(4.0);
        if ui
            .button("Забыть историю")
            .on_hover_text("Последний трек и места в длинных записях. Плейлист и закладки останутся")
            .clicked()
        {
            self.state.positions.clear();
            self.state.last = None;
            self.history.clear();
            self.message = "История очищена".into();
        }
    }

    fn sound_page(&mut self, ui: &mut egui::Ui) {
        let mut switch = false;
        let s = &mut self.state.settings;
        row(ui, "Куда играть", |ui| {
            let name = s.device.clone().unwrap_or("Как в macOS".into());
            egui::ComboBox::from_id_salt("device").width(190.0).selected_text(name).show_ui(ui, |ui| {
                switch |= ui.selectable_value(&mut s.device, None, "Как в macOS").changed();
                for d in &self.devices {
                    switch |= ui.selectable_value(&mut s.device, Some(d.clone()), d).changed();
                }
            });
        });
        language(ui, "Язык дорожки", "sound-language", &mut s.sound_language);
        row(ui, "Усиление", |ui| {
            for db in [0.0, 3.0, 6.0, 10.0] {
                ui.selectable_value(&mut s.boost, db, format!("+{db} дБ"));
            }
        });
        row(ui, "Баланс", |ui| {
            ui.label("Л");
            ui.add(egui::Slider::new(&mut s.balance, -1.0..=1.0).show_value(false));
            ui.label("П");
            if s.balance != 0.0 && ui.small_button("По центру").clicked() {
                s.balance = 0.0;
            }
        });
        ui.checkbox(&mut s.mono, "Моно: одно и то же в оба уха");
        ui.checkbox(&mut self.state.leveling, "Одинаковая громкость треков")
            .on_hover_text("Тихие треки станут громче, громкие тише");
        row(ui, "Повтор", |ui| {
            for (value, name) in [
                (Repeat::Off, "Выключен"),
                (Repeat::All, "Список"),
                (Repeat::One, "Трек"),
            ] {
                ui.selectable_value(&mut self.state.repeat, value, name);
            }
        });
        if ui.button("Эквалайзер…").clicked() {
            self.equalizer = true;
        }
        if switch {
            self.use_device();
        }
    }

    fn video_page(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.state.settings;
        ui.checkbox(&mut s.auto_full, "Открывать видео сразу на весь экран");
        ui.checkbox(&mut s.hardware, "Декодировать на видеочипе")
            .on_hover_text("Меньше греет и бережёт батарею. Выключите, если картинка искажена");
        ui.checkbox(&mut s.deinterlace, "Убирать гребёнку у старых записей")
            .on_hover_text("Для чересстрочного видео с DVD и телевидения");
        ui.checkbox(&mut s.osd, "Показывать громкость и время поверх видео");
        ui.checkbox(&mut s.thumbnails, "Кадры при наведении на полосу перемотки");
        let names = [("Яркость", -0.5..=0.5), ("Контраст", 0.5..=1.8), ("Насыщенность", 0.0..=2.0), ("Гамма", 0.5..=2.0)];
        for (i, (name, range)) in names.into_iter().enumerate() {
            row(ui, name, |ui| {
                ui.add(egui::Slider::new(&mut s.picture[i], range).step_by(0.05));
            });
        }
        let usual = settings::Settings::default().picture;
        if s.picture != usual && ui.button("Обычная картинка").clicked() {
            s.picture = usual;
        }
        row(ui, "Прятать кнопки", |ui| {
            for t in [1.0, 2.0, 4.0] {
                ui.selectable_value(&mut s.hide_after, t, format!("через {t} с"));
            }
        });
        row(ui, "Снимки кадров", |ui| {
            let folder = s.snapshots.as_ref().and_then(|p| p.file_name());
            let name = folder.map_or("Изображения, Sonora".into(), |n| n.to_string_lossy().into_owned());
            if ui.button(name).on_hover_text("Выбрать папку").clicked() {
                if let Some(folder) = rfd::FileDialog::new().pick_folder() {
                    s.snapshots = Some(folder);
                }
            }
        });
    }

    fn subtitle_page(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.state.settings;
        ui.checkbox(&mut self.state.subtitles, "Показывать субтитры");
        ui.checkbox(&mut s.subtitle_auto, "Находить их самому рядом с фильмом и внутри него");
        language(ui, "Язык", "subtitle-language", &mut s.subtitle_language);
        row(ui, "Кодировка", |ui| {
            let list = [
                ("", "Определять самой"),
                ("UTF-8", "UTF-8"),
                ("CP1251", "Кириллица, Windows"),
                ("KOI8-R", "Кириллица, KOI8"),
                ("CP1252", "Западная Европа"),
                ("CP1254", "Турецкая"),
                ("GB18030", "Китайская"),
                ("SHIFT-JIS", "Японская"),
            ];
            let name = list.iter().find(|l| l.0 == s.subtitle_encoding).map_or("", |l| l.1);
            egui::ComboBox::from_id_salt("encoding").width(150.0).selected_text(name).show_ui(ui, |ui| {
                for (value, name) in list {
                    ui.selectable_value(&mut s.subtitle_encoding, value.to_owned(), name);
                }
            });
        });
        row(ui, "Размер", |ui| {
            for (value, name) in [(0.8, "Мелкие"), (1.0, "Обычные"), (1.4, "Крупные"), (1.9, "Огромные")] {
                ui.selectable_value(&mut s.subtitle_size, value, name);
            }
        });
        row(ui, "Цвет", |ui| {
            ui.color_edit_button_srgb(&mut s.subtitle_color);
            for (rgb, name) in [([255, 255, 255], "Белый"), ([255, 226, 80], "Жёлтый")] {
                ui.selectable_value(&mut s.subtitle_color, rgb, name);
            }
        });
        ui.checkbox(&mut s.subtitle_outline, "Чёрная обводка");
        ui.checkbox(&mut s.subtitle_back, "Тёмная подложка");
        row(ui, "Место", |ui| {
            ui.selectable_value(&mut s.subtitle_top, false, "Внизу");
            ui.selectable_value(&mut s.subtitle_top, true, "Вверху");
        });
        row(ui, "Отступ", |ui| {
            ui.add(egui::Slider::new(&mut s.subtitle_margin, 4.0..=160.0).show_value(false));
        });
        ui.label("Новый язык и кодировка подействуют на следующий открытый фильм.");
    }

    fn control_page(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.state.settings;
        row(ui, "Прокрутка", |ui| {
            for (value, name) in [
                (Wheel::Volume, "Громкость"),
                (Wheel::Seek, "Перемотка"),
                (Wheel::Nothing, "Ничего"),
            ] {
                ui.selectable_value(&mut s.wheel, value, name);
            }
        });
        ui.checkbox(&mut s.click_pause, "Щелчок по видео ставит на паузу");
        ui.checkbox(&mut s.double_full, "Двойной щелчок раскрывает видео на весь экран");
        row(ui, "Шаг перемотки", |ui| {
            for step in [3.0, 5.0, 10.0, 15.0, 30.0] {
                ui.selectable_value(&mut s.step, step, format!("{step} с"));
            }
        });
        row(ui, "Шаг громкости", |ui| {
            for step in [0.02, 0.05, 0.1] {
                ui.selectable_value(&mut s.volume_step, step, format!("{:.0}%", step * 100.0));
            }
        });
    }

    /// Визуализация и Ambient mode.
    fn visual_page(&mut self, ui: &mut egui::Ui) {
        row(ui, "Визуализация", |ui| {
            let s = &mut self.state.settings;
            let name = visual::NAMES[s.visual.min(visual::NAMES.len() - 1)];
            egui::ComboBox::from_id_salt("visual").selected_text(name).show_ui(ui, |ui| {
                for (i, name) in visual::NAMES.iter().enumerate() {
                    ui.selectable_value(&mut s.visual, i, *name);
                }
            });
            if ui.button("Открыть").clicked() && !(self.visual && !self.ambient) {
                self.show_visual(false);
            }
        });
        row(ui, "Плавность", |ui| {
            for (fps, name) in [(30, "30 кадров, экономно"), (60, "60 кадров")] {
                ui.selectable_value(&mut self.state.settings.visual_fps, fps, name);
            }
        });
        ui.separator();
        row(ui, "Ambient mode", |ui| {
            if ui.button("Открыть").clicked() && !(self.visual && self.ambient) {
                self.show_visual(true);
            }
            if ui.button("Своё видео…").clicked() {
                self.add_scene();
            }
        });
        row(ui, "Качество", |ui| {
            let name = self.quality_name();
            ui.menu_button(name, |ui| self.quality_menu(ui));
        });
        row(ui, "Темнее", |ui| {
            ui.add(egui::Slider::new(&mut self.state.settings.dim, 0.0..=0.8).show_value(false));
        });
        row(ui, "Звуки природы", |ui| {
            ui.add(egui::Slider::new(&mut self.state.settings.nature, 0.0..=1.0).show_value(false));
        });
        ui.label("Сцены скачиваются из интернета и хранятся на этом Mac.");
        ui.add_space(4.0);
        self.scene_cards(ui);
    }

    fn network_page(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.state.settings;
        row(ui, "Ждать ответа", |ui| {
            for t in [5, 15, 30, 60] {
                ui.selectable_value(&mut s.timeout, t, format!("{t} с"));
            }
        });
        row(ui, "Прокси", |ui| {
            ui.add(egui::TextEdit::singleline(&mut s.proxy).hint_text("http://адрес:порт").desired_width(200.0));
        });
        row(ui, "User-Agent", |ui| {
            ui.add(egui::TextEdit::singleline(&mut s.agent).hint_text("Обычный").desired_width(200.0));
        });
        ui.label("Действует на радио и прямые ссылки. YouTube и другие сервисы играют в своём плеере.");
    }

    fn list_page(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.state.settings;
        row(ui, "Строки", |ui| {
            ui.selectable_value(&mut s.two_lines, false, "Плотные");
            ui.selectable_value(&mut s.two_lines, true, "В две линии");
        });
        ui.checkbox(&mut s.numbers, "Номера треков");
        ui.checkbox(&mut s.play_added, "Сразу играть то, что добавлено");
        row(ui, "Файл из Finder", |ui| {
            ui.selectable_value(&mut s.replace_list, false, "Добавить к списку");
            ui.selectable_value(&mut s.replace_list, true, "Начать новый список");
        });
    }

    fn keys_page(&mut self, ui: &mut egui::Ui) {
        if let Some(action) = self.binding {
            let key = ui.input(|i| {
                i.events.iter().find_map(|e| match e {
                    egui::Event::Key { key, pressed: true, .. } => Some(*key),
                    _ => None,
                })
            });
            use egui::Key;
            match key {
                Some(Key::Escape) => self.binding = None,
                // эти клавиши заняты плейлистом
                Some(Key::Enter | Key::Delete | Key::Backspace | Key::Tab) | None => {}
                Some(key) => {
                    self.state.settings.bind(action, key);
                    self.binding = None;
                }
            }
        }
        ui.label("Щёлкните по клавише и нажмите новую. Занятые меняются местами.");
        ui.spacing_mut().item_spacing.y = 3.0;
        for (action, name, _) in settings::ACTIONS {
            row(ui, name, |ui| {
                let waiting = self.binding == Some(action);
                let text = if waiting {
                    "Нажмите клавишу…".into()
                } else {
                    self.state.settings.key_label(action)
                };
                let button = egui::Button::new(text).min_size(vec2(90.0, 0.0)).selected(waiting);
                let button = ui.add(button);
                if button.clicked() {
                    self.binding = if waiting { None } else { Some(action) };
                    // иначе пробел нажмёт саму кнопку
                    button.surrender_focus();
                }
            });
        }
        ui.add_space(4.0);
        if ui.button("Вернуть обычные клавиши").clicked() {
            self.state.settings.keys.clear();
        }
    }

    fn about_page(&mut self, ui: &mut egui::Ui) {
        let version = format!("{} {}", windows::NAME, update::VERSION);
        ui.label(egui::RichText::new(version).font(theme::bold(17.0)).color(look().text));
        self.update_row(ui);
        ui.horizontal(|ui| {
            if ui.button("Что нового").clicked() {
                self.about = true;
            }
            if ui.button("Подсказки и клавиши").clicked() {
                self.tips = true;
            }
        });
    }

    fn tips_window(&mut self) {
        if !self.tips {
            return;
        }
        let window = egui::ViewportBuilder::default()
            .with_title("Подсказки Sonora")
            .with_inner_size([440.0, 460.0])
            .with_min_inner_size([360.0, 260.0])
            .with_fullsize_content_view(true)
            .with_titlebar_shown(false)
            .with_title_shown(false);
        let ctx = self.ctx.clone();
        let id = egui::ViewportId::from_hash_of(TIPS);
        ctx.show_viewport_immediate(id, window, |ui, _| {
            let frame = egui::Frame::new()
                .fill(look().body)
                .inner_margin(egui::Margin { left: 18, right: 14, top: 0, bottom: 12 });
            egui::CentralPanel::default().frame(frame).show(ui, |ui| {
                let (_, drag) = ui
                    .allocate_exact_size(vec2(ui.available_width(), 40.0), Sense::click_and_drag());
                if drag.drag_started() {
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::StartDrag);
                }
                ui.label(egui::RichText::new("Что умеет Sonora").font(theme::bold(17.0)).color(look().text));
                ui.label("Наведите мышь на любую кнопку: появится подсказка и клавиша.");
                ui.add_space(6.0);
                egui::ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
                    for (title, rows) in TIPS_TEXT {
                        ui.add_space(12.0);
                        ui.label(egui::RichText::new(*title).font(theme::bold(13.0)).color(look().accent));
                        for (key, text) in *rows {
                            ui.horizontal_top(|ui| {
                                let (cell, _) =
                                    ui.allocate_exact_size(vec2(100.0, 16.0), Sense::hover());
                                let key = self.state.settings.fill(key);
                                theme::line(ui.painter(), cell.min, &key, theme::bold(12.0), look().text, 98.0);
                                ui.add(egui::Label::new(self.state.settings.fill(text)).wrap());
                            });
                        }
                    }
                });
            });
            let esc = ui.input(|i| i.key_pressed(egui::Key::Escape));
            if esc || ui.input(|i| i.viewport().close_requested()) {
                self.tips = false;
            }
        });
    }

    fn about_window(&mut self) {
        if !self.about {
            return;
        }
        let window = egui::ViewportBuilder::default()
            .with_title("О программе Sonora Media Player")
            .with_inner_size([400.0, 460.0])
            .with_min_inner_size([340.0, 260.0])
            .with_fullsize_content_view(true)
            .with_titlebar_shown(false)
            .with_title_shown(false);
        let ctx = self.ctx.clone();
        let id = egui::ViewportId::from_hash_of(ABOUT);
        ctx.show_viewport_immediate(id, window, |ui, _| {
            let frame = egui::Frame::new()
                .fill(look().body)
                .inner_margin(egui::Margin { left: 18, right: 14, top: 0, bottom: 12 });
            egui::CentralPanel::default().frame(frame).show(ui, |ui| {
                let (bar, drag) = ui.allocate_exact_size(
                    vec2(ui.available_width(), 40.0),
                    Sense::click_and_drag(),
                );
                if drag.drag_started() {
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::StartDrag);
                }
                let p = ui.painter();
                let disc = Rect::from_min_size(bar.left_bottom(), vec2(72.0, 72.0));
                theme::disc(p, disc, "Sonora!", 0.6);
                let x = disc.right() + 18.0;
                let top = disc.top();
                p.text(pos2(x, top + 6.0), Align2::LEFT_TOP, windows::NAME, theme::bold(19.0), look().text);
                p.text(
                    pos2(x, top + 34.0),
                    Align2::LEFT_TOP,
                    format!("Версия {}", env!("CARGO_PKG_VERSION")),
                    theme::regular(14.0),
                    look().dim,
                );
                ui.add_space(88.0);
                if let Some(tune) = Self::theme_tune() {
                    if ui.button("Включить мелодию Sonora").clicked() {
                        if self.index_of(&tune).is_none() {
                            self.state.playlist.push(tune.clone());
                        }
                        if let Some(i) = self.index_of(&tune) {
                            self.play(i);
                        }
                    }
                }
                self.update_row(ui);
                ui.add_space(8.0);
                egui::ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
                    let heading = |ui: &mut egui::Ui, text: &str| {
                        ui.add_space(10.0);
                        ui.label(egui::RichText::new(text).font(theme::bold(15.5)).color(look().text));
                    };
                    let item = |ui: &mut egui::Ui, text: &str| {
                        ui.horizontal_top(|ui| {
                            let (dot, _) = ui.allocate_exact_size(vec2(8.0, 18.0), Sense::hover());
                            ui.painter().circle_filled(dot.center(), 2.0, look().accent);
                            ui.add(egui::Label::new(egui::RichText::new(text).color(look().dim)).wrap());
                        });
                    };
                    for line in CHANGELOG.lines() {
                        if let Some(version) = line.strip_prefix("## ") {
                            heading(ui, &format!("Версия {version}"));
                        } else if let Some(text) = line.strip_prefix("- ") {
                            item(ui, text);
                        }
                    }
                    heading(ui, "Ссылки");
                    ui.label("YouTube, Vimeo, Twitch и другие сервисы играют в их собственном плеере. Эквалайзер и спектр действуют на файлы и прямые ссылки.");
                    heading(ui, "Видео и редкие форматы");
                    ui.label(if ffmpeg::available() {
                        "Работают через FFmpeg (лицензия LGPL 2.1) и dav1d (BSD). Их программы и лицензии лежат внутри приложения."
                    } else {
                        "Внутри приложения не хватает ffmpeg. Скачайте Sonora заново."
                    });
                });
            });
            let esc = ui.input(|i| i.key_pressed(egui::Key::Escape));
            if esc || ui.input(|i| i.viewport().close_requested()) {
                self.about = false;
            }
        });
    }

    /// Собирает всё, что показывает дисплей, и двигает спектр.
    fn now(&mut self, ui: &egui::Ui) -> Now {
        let (loaded, playing, position, duration) =
            self.audio.as_ref().map_or((false, false, 0.0, 0.0), |a| {
                (a.is_loaded(), a.is_playing(), a.position(), a.duration)
            });
        let path = self.current_path();
        let by = path
            .as_ref()
            .and_then(|p| self.state.meta.get(p))
            .and_then(Meta::by);
        let speed = self.speed();
        let fast = if speed == 1.0 { String::new() } else { format!(", {speed}×") };
        let details = match (&path, self.current) {
            (Some(path), Some(i)) => format!(
                "{}{fast}, {} из {}",
                by.unwrap_or_else(|| format_name(path)),
                i + 1,
                self.state.playlist.len()
            ),
            _ => "Перетащите сюда музыку или видео".into(),
        };
        let notice = !self.message.is_empty();
        let levels = match &self.audio {
            Some(a) if playing => a.tap.bands(),
            _ => Default::default(),
        };
        self.meter.update(levels, ui.input(|i| i.stable_dt.min(0.1)));
        // видео задаёт темп само; когда смотрят в другое окно, рисуем реже
        let web = self.audio.as_ref().is_some_and(|a| a.web.is_some());
        if (playing && self.video.is_none() && !web) || (!playing && !self.meter.is_still()) {
            let pace = if self.active { 33 } else { 66 };
            ui.ctx().request_repaint_after(Duration::from_millis(pace));
        }
        Now {
            loaded,
            position,
            shown: self.seeking.unwrap_or(position),
            duration,
            name: path
                .as_deref()
                .map_or("Ничего не играет".into(), |p| self.state.title(p)),
            details: if notice { self.message.clone() } else { details },
            notice,
        }
    }

    fn cover(&self, p: &egui::Painter, rect: Rect, now: &Now) {
        if let Some(cover) = &self.cover {
            let uv = Rect::from_min_max(Pos2::ZERO, pos2(1.0, 1.0));
            let shape = egui::epaint::RectShape::filled(rect, 6.0, Color32::WHITE);
            p.add(shape.with_texture(cover.id(), uv));
        } else {
            let turn = (now.position * 1.6 % std::f64::consts::TAU) as f32;
            theme::disc(p, rect, &now.name, turn);
        }
    }

    /// Время крупно, под ним длительность. Щелчок меняет «прошло» на «осталось».
    fn time(&mut self, ui: &egui::Ui, right_top: Pos2, size: f32, now: &Now) -> Rect {
        let p = ui.painter();
        let left = (self.state.remaining && now.duration > 0.0).then_some(now.duration - now.shown);
        let color = match (now.loaded, look().kind) {
            (false, _) => look().idle,
            (_, Kind::Future) => look().accent,
            _ => look().text,
        };
        let text = left.map_or(clock(now.shown), |l| format!("-{}", clock(l)));
        let rect = p.text(right_top, Align2::RIGHT_TOP, text, theme::digits(size), color);
        let flip = ui.interact(rect, ui.scope_id().with("time"), Sense::click());
        if flip.on_hover_text("Щёлкните: прошло или осталось").clicked() {
            self.state.remaining = !self.state.remaining;
        }
        if now.loaded {
            let whole = if now.duration > 0.0 {
                format!("из {}", clock(now.duration))
            } else {
                "эфир".into()
            };
            let at = pos2(right_top.x, rect.bottom());
            p.text(at, Align2::RIGHT_TOP, whole, theme::regular(10.5), look().dim);
        }
        rect
    }

    fn titles(&self, p: &egui::Painter, at: Pos2, size: f32, width: f32, now: &Now) {
        theme::line(p, at, &now.name, theme::bold(size), look().text, width);
        let color = if now.notice { look().accent } else { look().dim };
        let below = at + vec2(0.0, size * 1.3);
        theme::line(p, below, &now.details, theme::regular(11.0), color, width);
    }

    fn wave(&mut self, ui: &egui::Ui, rect: Rect, now: &Now) {
        let marks = self
            .current_path()
            .and_then(|p| self.state.bookmarks.get(&p).cloned())
            .unwrap_or_default();
        let enabled = now.loaded && now.duration > 0.0;
        self.waveform(ui, rect, enabled, now.shown, now.duration, &marks);
    }

    fn classic_view(&mut self, ui: &mut egui::Ui, now: &Now) {
        let (card, _) = ui.allocate_exact_size(vec2(ui.available_width(), 104.0), Sense::hover());
        let p = ui.painter().clone();
        p.rect_filled(card, 8.0, look().display);
        theme::outline(&p, card, 8, look().edge);
        let inner = card.shrink2(vec2(10.0, 9.0));
        let disc = Rect::from_min_size(inner.min, vec2(38.0, 38.0));
        self.cover(&p, disc, now);
        let time = self.time(ui, pos2(inner.right(), inner.top() - 2.0), 22.0, now);
        // место под время постоянное, чтобы спектр не ездил
        let right = time.left().min(inner.right() - 62.0) - 12.0;
        let mut width = right - disc.right() - 10.0;
        if look().spectrum != Spectrum::Off {
            let bars = Rect::from_min_max(pos2(right - 92.0, inner.top()), pos2(right, disc.bottom()));
            theme::analyzer(&p, bars, &self.meter);
            self.analyzer_click(ui, bars);
            width -= 102.0;
        }
        self.titles(&p, pos2(disc.right() + 10.0, inner.top() + 2.0), 14.5, width, now);
        let wave = Rect::from_min_max(pos2(inner.left(), disc.bottom() + 11.0), inner.max);
        self.wave(ui, wave, now);

        let (row, _) = ui.allocate_exact_size(ui.available_size(), Sense::hover());
        self.controls(ui, row, Some(17.0));
    }

    fn analyzer_click(&mut self, ui: &egui::Ui, rect: Rect) {
        let bars = ui.interact(rect, ui.scope_id().with("analyzer"), Sense::click());
        if bars.on_hover_text("Спектр. Щёлкните, чтобы сменить форму").clicked() {
            self.state.settings.spectrum = self.state.settings.spectrum.next();
            self.apply_settings(false);
        }
    }

    fn future_view(&mut self, ui: &mut egui::Ui, now: &Now) {
        let (stage, _) = ui.allocate_exact_size(vec2(ui.available_width(), 140.0), Sense::hover());
        let p = ui.painter().clone();
        let c = pos2(stage.left() + 68.0, stage.center().y);
        let done = (now.shown / now.duration.max(0.001)).clamp(0.0, 1.0) as f32;
        theme::reactor(&p, c, 39.0, &self.meter, done, now.position);
        self.play_button(ui, c, 23.0, true);
        let x = c.x + 80.0;
        let time = self.time(ui, pos2(stage.right(), stage.top() + 8.0), 25.0, now);
        let width = time.left().min(stage.right() - 74.0) - x - 10.0;
        self.titles(&p, pos2(x, stage.top() + 13.0), 15.0, width, now);
        let wave = Rect::from_min_max(pos2(x, stage.top() + 66.0), stage.right_bottom() - vec2(0.0, 12.0));
        self.wave(ui, wave, now);

        let (row, _) = ui.allocate_exact_size(ui.available_size(), Sense::hover());
        self.controls(ui, row, None);
    }

    fn minimal_view(&mut self, ui: &mut egui::Ui, now: &Now) {
        let (row, _) = ui.allocate_exact_size(vec2(ui.available_width(), 42.0), Sense::hover());
        let p = ui.painter().clone();
        let cover = Rect::from_min_size(row.min, vec2(40.0, 40.0));
        self.cover(&p, cover, now);
        let y = cover.center().y;
        let more = pos2(row.right() - 10.0, y);
        let icon = theme::round_button(ui, more, 11.0, Icon::Sliders, "Повтор, скорость, таймер сна и другое", false, false);
        egui::Popup::menu(&icon).show(|ui| {
            self.mode_menu(ui);
            self.more_menu(ui);
        });
        let sound = Rect::from_min_max(pos2(row.right() - 104.0, y - 10.0), pos2(row.right() - 28.0, y + 10.0));
        self.volume_control(ui, sound);
        let play = pos2(sound.left() - 44.0, y);
        self.play_button(ui, play, 15.0, false);
        self.skip_buttons(ui, [play - vec2(28.0, 0.0), play + vec2(28.0, 0.0)], 12.0);
        let x = cover.right() + 10.0;
        self.titles(&p, pos2(x, row.top() + 4.0), 13.0, play.x - 46.0 - x, now);

        let (line, _) = ui.allocate_exact_size(ui.available_size(), Sense::hover());
        let (y, dim) = (line.top() + 13.0, look().dim);
        let left = p.text(pos2(line.left(), y), Align2::LEFT_CENTER, clock(now.shown), theme::digits(10.0), dim);
        let whole = match self.state.remaining && now.duration > 0.0 {
            true => format!("-{}", clock(now.duration - now.shown)),
            false if now.loaded && now.duration <= 0.0 => "эфир".into(),
            false => clock(now.duration),
        };
        let right = p.text(pos2(line.right(), y), Align2::RIGHT_CENTER, whole, theme::digits(10.0), dim);
        let flip = ui.interact(right, ui.scope_id().with("time"), Sense::click());
        if flip.on_hover_text("Щёлкните: длительность или осталось").clicked() {
            self.state.remaining = !self.state.remaining;
        }
        let track = Rect::from_x_y_ranges(left.right() + 9.0..=right.left() - 9.0, y - 8.0..=y + 8.0);
        self.wave(ui, track, now);
    }

    fn waveform(
        &mut self,
        ui: &egui::Ui,
        rect: Rect,
        enabled: bool,
        shown: f64,
        duration: f64,
        marks: &[f64],
    ) {
        let sense = if enabled {
            Sense::click_and_drag()
        } else {
            Sense::hover()
        };
        let response = ui.interact(rect, ui.scope_id().with("wave"), sense);
        response.widget_info(|| egui::WidgetInfo::slider(enabled, shown, "Позиция"));
        let time_at = |at: Pos2| {
            f64::from(((at.x - rect.left()) / rect.width()).clamp(0.0, 1.0)) * duration
        };
        let x_at = |t: f64| rect.left() + rect.width() * (t / duration.max(0.001)) as f32;
        // перематываем, когда волну отпустили
        if let Some(at) = response.interact_pointer_pos().filter(|_| enabled) {
            if response.drag_stopped() || response.clicked() {
                self.seeking = None;
                self.seek(time_at(at));
            } else if response.dragged() {
                self.seeking = Some(time_at(at));
            }
        }

        let p = ui.painter();
        let (a, b) = match self.ab {
            AbLoop::Off => (None, None),
            AbLoop::Start(a) => (Some(a), None),
            AbLoop::Range(a, b) => (Some(a), Some(b)),
        };
        if let Some(a) = a.filter(|_| enabled) {
            let zone = Rect::from_x_y_ranges(x_at(a)..=x_at(b.unwrap_or(shown.max(a))), rect.y_range());
            p.rect_filled(zone, 3.0, look().accent.gamma_multiply(0.16));
        }

        let step = 4.0;
        let count = (rect.width() / step) as usize;
        let levels = audio::resample(&self.wave.levels, count);
        let hover = response.hover_pos().filter(|_| enabled);
        let now = if enabled { x_at(shown) } else { rect.left() };
        let ready = ui
            .ctx()
            .animate_bool_with_time(ui.scope_id().with("ready"), !self.wave.levels.is_empty(), 0.35);
        if look().kind == Kind::Minimal {
            let groove = Rect::from_x_y_ranges(rect.x_range(), rect.center().y - 1.5..=rect.center().y + 1.5);
            p.rect_filled(groove, 2.0, look().idle);
            p.rect_filled(groove.with_max_x(now), 2.0, look().accent);
        }
        let slim = look().kind == Kind::Minimal;
        for (i, level) in levels.iter().enumerate().filter(|_| !slim) {
            let x = rect.left() + i as f32 * step + 1.2;
            let h = (level * ready * (rect.height() - 4.0)).max(2.0);
            let color = if enabled && x <= now {
                let t = (x - rect.left()) / rect.width();
                look().accent.lerp_to_gamma(look().second, t)
            } else if hover.is_some_and(|h| x <= h.x) {
                look().dim
            } else {
                look().idle
            };
            p.rect_filled(
                Rect::from_center_size(pos2(x, rect.center().y), vec2(2.4, h)),
                1.2,
                color,
            );
        }
        if !enabled {
            return;
        }
        let line = |x: f32, color| {
            p.line_segment(
                [pos2(x, rect.top()), pos2(x, rect.bottom())],
                Stroke::new(1.5, color),
            );
        };
        for (t, letter) in [(a, "A"), (b, "B")] {
            if let Some(t) = t {
                let x = x_at(t);
                line(x, look().accent);
                let tag = Rect::from_center_size(pos2(x, rect.top() - 4.0), vec2(12.0, 11.0));
                p.rect_filled(tag, 4.0, look().accent);
                p.text(tag.center(), Align2::CENTER_CENTER, letter, theme::bold(8.5), look().on_accent);
            }
        }
        let (mut jump, mut delete) = (None, None);
        for (i, &t) in marks.iter().enumerate() {
            let c = pos2(x_at(t), rect.bottom() + 3.0);
            let flag = ui.interact(
                Rect::from_center_size(c, vec2(14.0, 12.0)),
                ui.scope_id().with(("mark", i)),
                Sense::click(),
            );
            flag.widget_info(|| {
                egui::WidgetInfo::labeled(egui::Role::Button, true, format!("Закладка {}", clock(t)))
            });
            let s = if flag.hovered() { 1.0 } else { 0.75 };
            p.add(Shape::convex_polygon(
                vec![
                    c + vec2(0.0, -6.0) * s,
                    c + vec2(5.0, 3.0) * s,
                    c + vec2(-5.0, 3.0) * s,
                ],
                if flag.hovered() { look().accent } else { look().text },
                Stroke::NONE,
            ));
            if flag.clicked() {
                jump = Some(t);
            }
            if flag.secondary_clicked() {
                delete = Some(i);
            }
            flag.on_hover_text(format!("Закладка {}. Правый клик удаляет", clock(t)));
        }
        if slim {
            let r = if response.hovered() || response.dragged() { 5.5 } else { 4.0 };
            p.circle_filled(pos2(now, rect.center().y), r, look().text);
        } else {
            line(now, look().text);
        }
        if let Some(at) = hover {
            let label = p.layout_no_wrap(clock(time_at(at)), theme::digits(10.5), look().text);
            let x = at.x.clamp(rect.left() + 26.0, rect.right() - 26.0);
            let tag = Rect::from_center_size(
                pos2(x, rect.top() - 6.0),
                label.size() + vec2(8.0, 3.0),
            );
            p.rect_filled(tag, 5.0, look().hover);
            p.galley(tag.center() - label.size() / 2.0, label, look().text);
        }
        if let Some(t) = jump {
            self.seek(t);
        }
        if let (Some(i), Some(path)) = (delete, self.current_path()) {
            if let Some(m) = self.state.bookmarks.get_mut(&path) {
                m.remove(i);
                if m.is_empty() {
                    self.state.bookmarks.remove(&path);
                }
            }
            self.save();
        }
    }

    fn play_button(&mut self, ui: &egui::Ui, c: Pos2, r: f32, primary: bool) {
        let playing = self.audio.as_ref().is_some_and(Audio::is_playing);
        let (icon, hint) = if playing {
            (Icon::Pause, "Пауза ({toggle})")
        } else {
            (Icon::Play, "Играть ({toggle})")
        };
        let hint = self.state.settings.fill(hint);
        if theme::round_button(ui, c, r, icon, &hint, primary, false).clicked() {
            self.toggle();
        }
    }

    fn skip_buttons(&mut self, ui: &egui::Ui, at: [Pos2; 2], r: f32) {
        let hint = self.state.settings.fill("Предыдущий ({previous})");
        if theme::round_button(ui, at[0], r, Icon::Previous, &hint, false, false).clicked() {
            self.previous();
        }
        let hint = self.state.settings.fill("Следующий ({next})");
        if theme::round_button(ui, at[1], r, Icon::Next, &hint, false, false).clicked() {
            self.next(true);
        }
    }

    /// Нижний ряд. `play` — размер кнопки «Играть», если она здесь.
    fn controls(&mut self, ui: &mut egui::Ui, row: Rect, play: Option<f32>) {
        let c = row.center();
        let at = |dx: f32| c + vec2(dx, 0.0);
        if let Some(r) = play {
            self.play_button(ui, c, r, true);
        }
        let near = if play.is_some() { 34.0 } else { 14.0 };
        self.skip_buttons(ui, [at(-near), at(near)], 13.0);
        let far = near + 26.0;
        if theme::round_button(ui, at(-far), 11.0, Icon::Stop, "Стоп (⌘.)", false, false).clicked() {
            self.stop();
        }
        let (icon, label) = match self.state.repeat {
            Repeat::Off => (Icon::Repeat, "Повтор выключен. Щёлкните: повторять весь список"),
            Repeat::All => (Icon::Repeat, "Повторяется весь список. Щёлкните: только один трек"),
            Repeat::One => (Icon::RepeatOne, "Повторяется один трек. Щёлкните: выключить повтор"),
        };
        let lit = self.state.repeat != Repeat::Off;
        if theme::round_button(ui, at(far), 11.0, icon, label, false, lit).clicked() {
            self.next_repeat();
        }
        let shuffle = self.state.shuffle;
        let label = if shuffle {
            "Треки идут вперемешку. Щёлкните: по порядку"
        } else {
            "Играть вперемешку, без повторов"
        };
        if theme::round_button(ui, at(-far - 24.0), 11.0, Icon::Shuffle, label, false, shuffle)
            .clicked()
        {
            self.toggle_shuffle();
        }
        let left = Rect::from_min_max(row.min, pos2(c.x - far - 38.0, row.bottom()));
        ui.scope_builder(
            egui::UiBuilder::new()
                .max_rect(left)
                .layout(egui::Layout::left_to_right(egui::Align::Center)),
            |ui| self.small_buttons(ui),
        );
        let volume = Rect::from_min_max(
            pos2((row.right() - 140.0).max(c.x + far + 16.0), c.y - 10.0),
            pos2(row.right() - 5.0, c.y + 10.0),
        );
        self.volume_control(ui, volume);
    }

    /// Отрезок, закладка, скорость и остальное.
    fn small_buttons(&mut self, ui: &mut egui::Ui) {
        ui.spacing_mut().item_spacing.x = 3.0;
        ui.spacing_mut().button_padding = vec2(5.0, 3.0);
        ui.spacing_mut().interact_size.y = 20.0;
        let loaded = self.audio.as_ref().is_some_and(Audio::is_loaded);
        let (text, hint) = match self.ab {
            AbLoop::Off => ("A-B", "Повтор отрезка: нажмите в его начале"),
            AbLoop::Start(_) => ("A-…", "Теперь нажмите в конце отрезка"),
            AbLoop::Range(..) => ("A-B", "Убрать повтор отрезка"),
        };
        let on = self.ab != AbLoop::Off;
        let text = egui::RichText::new(text)
            .font(theme::bold(11.0))
            .color(if on { look().on_accent } else { look().text });
        let button = egui::Button::new(text).fill(if on { look().accent } else { look().raised });
        if ui.add_enabled(loaded, button).on_hover_text(hint).clicked() {
            self.press_ab();
        }
        let mark = ui.add_enabled(loaded, egui::Button::new("   "));
        let color = if loaded { look().text } else { look().idle };
        theme::paint_icon(ui.painter(), mark.rect.center(), 5.0, Icon::Bookmark, color);
        mark.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, loaded, "Закладка"));
        if mark.on_hover_text("Закладка: запомнить это место").clicked() {
            self.add_bookmark();
        }
        let speed = self.speed();
        let color = if speed == 1.0 { look().text } else { look().accent };
        let text = egui::RichText::new(format!("{speed}×")).size(11.0).color(color);
        let button = ui.button(text);
        egui::Popup::menu(&button).show(|ui| self.speed_menu(ui));
        button.on_hover_text(
            self.state.settings.fill("Скорость ({slower} медленнее, {faster} быстрее)"),
        );
        let sleeping = self.sleep.is_some() || self.sleep_after_track;
        let color = if sleeping { look().accent } else { look().text };
        let more = ui.button(egui::RichText::new("…").size(11.0).color(color));
        egui::Popup::menu(&more).show(|ui| self.more_menu(ui));
        let hint = match self.sleep {
            Some(at) => {
                let left = at.saturating_duration_since(Instant::now());
                format!("Музыка выключится через {}", clock(left.as_secs_f64()))
            }
            None => "Таймер сна, громкость треков, подсказки".into(),
        };
        more.on_hover_text(hint);
    }

    fn press_ab(&mut self) {
        let position = self.audio.as_ref().map_or(0.0, |a| a.position());
        self.ab = self.ab.press(position);
        self.forget_ready();
    }

    fn add_bookmark(&mut self) {
        let position = self.audio.as_ref().map_or(0.0, |a| a.position());
        if let Some(path) = self.current_path() {
            let marks = self.state.bookmarks.entry(path).or_default();
            marks.push(position);
            marks.sort_by(f64::total_cmp);
            self.save();
        }
    }

    /// В минималистическом виде эти кнопки живут в меню.
    fn mode_menu(&mut self, ui: &mut egui::Ui) {
        ui.menu_button("Скорость", |ui| self.speed_menu(ui));
        let mut shuffle = self.state.shuffle;
        if ui.checkbox(&mut shuffle, "Перемешать").changed() {
            self.toggle_shuffle();
        }
        ui.menu_button("Повтор", |ui| {
            for (value, name) in [
                (Repeat::Off, "Выключен"),
                (Repeat::All, "Весь список"),
                (Repeat::One, "Один трек"),
            ] {
                if ui.selectable_label(self.state.repeat == value, name).clicked() {
                    self.state.repeat = value;
                    self.forget_ready();
                    self.save();
                    ui.close();
                }
            }
        });
        let text = match self.ab {
            AbLoop::Off => "Начало отрезка A-B",
            AbLoop::Start(_) => "Конец отрезка A-B",
            AbLoop::Range(..) => "Убрать отрезок A-B",
        };
        if ui.button(text).clicked() {
            self.press_ab();
            ui.close();
        }
        if ui.button("Поставить закладку").clicked() {
            self.add_bookmark();
            ui.close();
        }
        if ui.button("Стоп").clicked() {
            self.stop();
            ui.close();
        }
        ui.separator();
    }

    fn more_menu(&mut self, ui: &mut egui::Ui) {
        ui.set_min_width(210.0);
        ui.menu_button("Таймер сна", |ui| {
            let off = self.sleep.is_none() && !self.sleep_after_track;
            if ui.selectable_label(off, "Выключен").clicked() {
                (self.sleep, self.sleep_after_track) = (None, false);
                ui.close();
            }
            for minutes in [15, 30, 45, 60, 90] {
                if ui.button(format!("Через {minutes} минут")).clicked() {
                    self.sleep = Some(Instant::now() + Duration::from_secs(minutes * 60));
                    self.sleep_after_track = false;
                    ui.close();
                }
            }
            if ui.selectable_label(self.sleep_after_track, "После этого трека").clicked() {
                self.forget_ready();
                (self.sleep, self.sleep_after_track) = (None, true);
                ui.close();
            }
        });
        if ui
            .checkbox(&mut self.state.leveling, "Одинаковая громкость")
            .on_hover_text("Тихие треки станут громче, громкие тише")
            .changed()
        {
            self.apply_leveling();
        }
        ui.checkbox(&mut self.state.on_top, "Поверх других окон");
        ui.separator();
        if ui.button("Настройки…").clicked() {
            self.settings = true;
            ui.close();
        }
        if ui.button("Подсказки и клавиши").clicked() {
            self.tips = true;
            ui.close();
        }
    }

    fn apply_leveling(&self) {
        let boost = self.state.settings.boost;
        let level = boost + match self.wave.loudness {
            Some(l) if self.state.leveling => audio::leveling(l),
            _ => 0.0,
        };
        if let Some(a) = &self.audio {
            a.equalizer.set_level(level);
        }
    }

    fn link_row(&mut self, ui: &mut egui::Ui) {
        let Some(mut text) = self.link.take() else {
            return;
        };
        let mut open = true;
        ui.add_space(6.0);
        ui.horizontal(|ui| {
            let field = ui.add(
                egui::TextEdit::singleline(&mut text)
                    .id(egui::Id::unique("link"))
                    .hint_text("Вставьте ссылку: YouTube, радио, видео…")
                    .margin(vec2(8.0, 4.0))
                    .desired_width(ui.available_width() - 84.0),
            );
            if text.is_empty() && !field.has_focus() && !field.lost_focus() {
                field.request_focus();
            }
            let enter = field.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter));
            if ui.button("Открыть").clicked() || enter {
                if self.add_links(&text) {
                    open = false;
                } else {
                    self.message = "Это не похоже на ссылку".into();
                }
            }
            if field.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Escape)) {
                open = false;
            }
        });
        if open {
            self.link = Some(text);
        }
    }

    fn open_buttons(&mut self, ui: &mut egui::Ui) {
        if ui.button("Ссылка").on_hover_text("Открыть ссылку: YouTube, радио, видео (⌘U или ⌘V)").clicked() {
            self.link = match self.link {
                Some(_) => None,
                None => Some(String::new()),
            };
        }
        if ui.button("Папка").on_hover_text("Добавить всю папку (⇧⌘O)").clicked() {
            self.pick_folder();
        }
        if ui.button("Файлы").on_hover_text("Добавить музыку или видео (⌘O)").clicked() {
            self.pick_files();
        }
    }

    fn list_menu(&mut self, ui: &mut egui::Ui) {
        ui.set_min_width(200.0);
        ui.menu_button("Сортировать", |ui| {
            let mut done = true;
            if ui.button("По названию").clicked() {
                self.sort(|s, p| s.state.title(p).to_lowercase());
            } else if ui.button("По исполнителю и альбому").clicked() {
                self.sort(|s, p| {
                    let m = s.state.meta.get(p).cloned().unwrap_or_default();
                    (m.artist.to_lowercase(), m.album.to_lowercase(), p.clone())
                });
            } else if ui.button("По длительности").clicked() {
                self.sort(|s, p| s.duration_of(p));
            } else if ui.button("По папке").clicked() {
                self.sort(|_, p| p.clone());
            } else if ui.button("В обратном порядке").clicked() {
                let order: Vec<usize> = (0..self.state.playlist.len()).rev().collect();
                self.rearrange(&order);
            } else {
                done = false;
            }
            if done {
                ui.close();
            }
        });
        if ui.button("Открыть плейлист…").clicked() {
            ui.close();
            self.open_list();
        }
        if ui.button("Сохранить плейлист…").clicked() {
            ui.close();
            self.save_list();
        }
        ui.separator();
        if ui.button("Убрать пропавшие файлы").clicked() {
            let gone = (0..self.state.playlist.len())
                .filter(|&i| {
                    let p = &self.state.playlist[i];
                    !web::is_link(p) && !p.exists()
                })
                .collect();
            self.remove(&gone);
            ui.close();
        }
        if ui.button("Очистить список").clicked() {
            self.clear();
            ui.close();
        }
    }

    fn toolbar(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let search = ui.add(
                egui::TextEdit::singleline(&mut self.search)
                    .id(egui::Id::unique("search"))
                    .hint_text("Поиск, ⌘F")
                    .margin(vec2(8.0, 4.0))
                    .desired_width((ui.available_width() - 250.0).max(70.0)),
            );
            let (enter, find) = ui.input(|i| {
                let find = i.modifiers.command && i.key_pressed(egui::Key::F);
                (i.key_pressed(egui::Key::Enter), find)
            });
            if find {
                search.request_focus();
            }
            if search.lost_focus() && enter {
                let needle = self.search.to_lowercase();
                let hit = self
                    .state
                    .playlist
                    .iter()
                    .position(|p| self.state.title(p).to_lowercase().contains(&needle));
                if let Some(i) = hit.filter(|_| !needle.is_empty()) {
                    self.play(i);
                }
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let list = ui.button("Список");
                egui::Popup::menu(&list).show(|ui| self.list_menu(ui));
                list.on_hover_text("Сортировка, сохранение, очистка");
                self.open_buttons(ui);
            });
        });
    }

    fn empty_state(&mut self, ui: &mut egui::Ui) {
        let zone = ui.available_rect_before_wrap().shrink2(vec2(0.0, 4.0));
        let r = zone.shrink(1.0);
        let corners = [
            r.left_top(),
            r.right_top(),
            r.right_bottom(),
            r.left_bottom(),
            r.left_top(),
        ];
        ui.painter()
            .extend(Shape::dashed_line(&corners, Stroke::new(1.5, look().idle), 7.0, 6.0));
        let middle = Rect::from_center_size(zone.center(), vec2(400.0, 84.0));
        ui.scope_builder(egui::UiBuilder::new().max_rect(middle), |ui| {
            ui.vertical_centered(|ui| {
                ui.label(
                    egui::RichText::new("Перетащите сюда музыку")
                        .font(theme::bold(14.5))
                        .color(look().text),
                );
                ui.label("Файлы, целые папки или ссылка через ⌘V");
                ui.add_space(2.0);
                ui.horizontal(|ui| {
                    ui.add_space(118.0);
                    self.open_buttons(ui);
                });
            });
        });
    }

    fn playlist(&mut self, ui: &mut egui::Ui) {
        let needle = self.search.to_lowercase();
        let rows: Vec<usize> = (0..self.state.playlist.len())
            .filter(|&i| {
                self.state
                    .title(&self.state.playlist[i])
                    .to_lowercase()
                    .contains(&needle)
            })
            .collect();
        if rows.is_empty() {
            ui.add_space(24.0);
            ui.vertical_centered(|ui| ui.label("Ничего не найдено"));
            return;
        }
        let playing = self.audio.as_ref().is_some_and(|a| a.is_playing());
        let time = ui.input(|i| i.time);
        let (mut start, mut select, mut remove) = (None, None, None);
        let (mut queue, mut target) = (None, None);
        let pointer = ui.input(|i| i.pointer.interact_pos());
        // при поиске видна только часть строк, порядок не меняем
        let can_move = needle.is_empty();
        let two = self.state.settings.two_lines;
        let high = if two { 38.0 } else { 24.0 };
        ui.spacing_mut().item_spacing.y = 1.0;
        egui::ScrollArea::vertical().auto_shrink(false).show_rows(
            ui,
            high,
            rows.len(),
            |ui, range| {
                for &i in &rows[range] {
                    let path = &self.state.playlist[i];
                    let title = self.state.title(path);
                    let (rect, row) =
                        ui.allocate_exact_size(vec2(ui.available_width(), high), Sense::click_and_drag());
                    let (is_current, is_selected) =
                        (self.current == Some(i), self.marked.contains(&i));
                    if row.drag_started() && can_move {
                        if !is_selected {
                            self.marked = BTreeSet::from([i]);
                        }
                        self.moving = true;
                    }
                    if self.moving {
                        if let Some(at) = pointer.filter(|p| rect.y_range().expand(1.0).contains(p.y)) {
                            let below = at.y > rect.center().y;
                            target = Some(i + usize::from(below));
                            let y = if below { rect.bottom() + 1.0 } else { rect.top() - 1.0 };
                            let line = [pos2(rect.left(), y), pos2(rect.right(), y)];
                            ui.painter().line_segment(line, Stroke::new(2.5, look().accent));
                        }
                    }
                    row.widget_info(|| {
                        egui::WidgetInfo::selected(
                            egui::Role::Button,
                            true,
                            is_selected,
                            &title,
                        )
                    });
                    let close = pos2(rect.right() - 14.0, rect.center().y);
                    let x = ui.interact(
                        Rect::from_center_size(close, vec2(22.0, 22.0)),
                        row.id.with("remove"),
                        Sense::click(),
                    );
                    x.widget_info(|| {
                        egui::WidgetInfo::labeled(
                            egui::Role::Button,
                            true,
                            format!("Убрать {title}"),
                        )
                    });
                    let hovered = row.hovered() || x.hovered();
                    let p = ui.painter();
                    if is_selected {
                        p.rect_filled(rect, 5.0, look().raised);
                    } else if hovered {
                        p.rect_filled(rect, 5.0, look().raised.gamma_multiply(0.55));
                    }
                    let number = pos2(rect.left() + 16.0, rect.center().y);
                    if is_current {
                        theme::equalizer(p, number, time, playing);
                    } else if self.state.settings.numbers {
                        p.text(
                            number,
                            Align2::CENTER_CENTER,
                            i + 1,
                            theme::digits(10.5),
                            look().dim,
                        );
                    }
                    let left = rect.left() + if self.state.settings.numbers || is_current { 34.0 } else { 10.0 };
                    let width = rect.right() - 92.0 - left;
                    let is_link = web::is_link(path);
                    let meta = self.state.meta.get(path);
                    let folder = path
                        .parent()
                        .filter(|_| !is_link)
                        .and_then(Path::file_name)
                        .map(|f| f.to_string_lossy().into_owned())
                        .unwrap_or_else(|| path.to_string_lossy().into_owned());
                    let folder = meta.and_then(Meta::by).unwrap_or(folder);
                    let color = if is_current { look().accent } else { look().text };
                    let top = rect.top() + 4.0;
                    let used =
                        theme::line(p, pos2(left, top), &title, theme::regular(12.5), color, width);
                    if two {
                        let below = pos2(left, rect.top() + 20.0);
                        theme::line(p, below, &folder, theme::regular(10.5), look().dim, width);
                    } else if width - used > 50.0 {
                        // в одну строку исполнитель стоит за названием
                        let after = pos2(left + used + 8.0, top + 1.5);
                        let by = meta.and_then(Meta::by).unwrap_or_default();
                        theme::line(p, after, &by, theme::regular(10.5), look().dim, width - used - 8.0);
                    }
                    if hovered {
                        let color = if x.hovered() { look().accent } else { look().dim };
                        theme::paint_icon(p, close, 3.5, Icon::Remove, color);
                    }
                    p.text(
                        pos2(rect.right() - 28.0, rect.center().y),
                        Align2::RIGHT_CENTER,
                        match meta {
                            Some(m) if m.duration > 0.0 => clock(m.duration),
                            _ if is_link => "ссылка".into(),
                            Some(_) => "—".into(),
                            None => "…".into(),
                        },
                        theme::digits(11.0),
                        if is_current { look().accent } else { look().dim },
                    );
                    if row.clicked() {
                        select = Some(i);
                    }
                    if let Some(n) = self.queue.iter().position(|q| q == path) {
                        let badge = pos2(rect.right() - 78.0, rect.center().y);
                        p.circle_filled(badge, 7.0, look().accent);
                        p.text(
                            badge,
                            Align2::CENTER_CENTER,
                            n + 1,
                            theme::bold(9.0),
                            look().on_accent,
                        );
                    }
                    if row.secondary_clicked() && !is_selected {
                        select = Some(i);
                    }
                    row.context_menu(|ui| {
                        if ui.button("Играть").clicked() {
                            start = Some(i);
                            ui.close();
                        }
                        if ui.button("Играть следующим").clicked() {
                            queue = Some(path.clone());
                            ui.close();
                        }
                        if is_link {
                            if ui.button("Скопировать ссылку").clicked() {
                                ui.ctx().copy_text(path.to_string_lossy().into_owned());
                                ui.close();
                            }
                        } else if ui.button("Показать в Finder").clicked() {
                            let _ = std::process::Command::new("open").arg("-R").arg(path).spawn();
                            ui.close();
                        }
                        if ui.button("Убрать из плейлиста").clicked() {
                            remove = Some(i);
                            ui.close();
                        }
                    });
                    if row.double_clicked() {
                        start = Some(i);
                    }
                    if x.clicked() {
                        remove = Some(i);
                    }
                }
            },
        );
        if let Some(path) = queue {
            self.forget_ready();
            if !self.queue.contains(&path) {
                self.queue.push_back(path);
            }
        }
        if self.moving {
            ui.ctx().set_cursor_icon(egui::CursorIcon::Grabbing);
            if !ui.input(|i| i.pointer.any_down()) {
                self.moving = false;
                if let Some(to) = target {
                    let order = library::reorder(self.state.playlist.len(), &self.marked, to);
                    if !order.is_sorted() {
                        self.rearrange(&order);
                    }
                }
            }
        }
        if let Some(i) = select {
            let keys = ui.input(|i| i.modifiers);
            if keys.shift {
                let from = self.selected.unwrap_or(i);
                self.marked = (from.min(i)..=from.max(i)).collect();
            } else {
                if !keys.command {
                    self.marked.clear();
                }
                if !self.marked.insert(i) {
                    self.marked.remove(&i);
                }
                self.selected = Some(i);
            }
        }
        if let Some(i) = start {
            self.play(i);
        }
        if let Some(i) = remove {
            let rows = match self.marked.contains(&i) {
                true => self.marked.clone(),
                false => BTreeSet::from([i]),
            };
            self.remove(&rows);
        }
    }

    /// Подсветка окна, пока над ним держат файлы.
    fn drop_hint(&self, ui: &egui::Ui) {
        if ui.input(|i| i.raw.hovered_files.is_empty()) {
            return;
        }
        let p = ui.ctx().layer_painter(egui::LayerId::new(
            egui::Order::Foreground,
            egui::Id::unique("drop"),
        ));
        let rect = ui.ctx().content_rect();
        p.rect_filled(rect, 0.0, look().display.gamma_multiply(0.85));
        theme::outline(&p, rect.shrink(14.0), 14, look().accent);
        p.text(
            rect.center(),
            Align2::CENTER_CENTER,
            "Отпустите, чтобы добавить",
            theme::bold(16.0),
            look().text,
        );
    }

    fn keys(&mut self, ctx: &egui::Context) {
        // пока набирают текст, клавиши не наши
        if ctx.egui_wants_keyboard_input() {
            return;
        }
        let pasted = ctx.input(|i| {
            i.events.iter().find_map(|e| match e {
                egui::Event::Paste(text) => Some(text.clone()),
                _ => None,
            })
        });
        if pasted.is_some_and(|text| !self.add_links(&text)) {
            self.message = "В буфере нет ссылки".into();
        }
        use egui::Key;
        let (command, shift, pressed) = ctx.input(|i| {
            let pressed: Vec<Key> = i
                .events
                .iter()
                .filter_map(|e| match e {
                    egui::Event::Key { key, pressed: true, .. } => Some(*key),
                    _ => None,
                })
                .collect();
            (i.modifiers.command, i.modifiers.shift, pressed)
        });
        for key in pressed {
            match key {
                Key::Z if command => self.undo(),
                Key::A if command => self.marked = (0..self.state.playlist.len()).collect(),
                _ if command => {}
                Key::Delete | Key::Backspace => self.remove(&self.marked.clone()),
                Key::Enter => {
                    if let Some(i) = self.marked.first().copied() {
                        self.play(i);
                    }
                }
                key => self.act(key, shift),
            }
        }
    }

    /// Клавиши, которые можно переназначить.
    fn act(&mut self, key: egui::Key, shift: bool) {
        let s = &self.state.settings;
        let action = settings::ACTIONS.iter().find(|a| s.key(a.0) == key);
        let step = s.step * if shift { 6.0 } else { 1.0 };
        let louder = s.volume_step;
        let position = self.audio.as_ref().map_or(0.0, |a| a.position());
        match action.map_or("", |a| a.0) {
            "toggle" => self.toggle(),
            "next" => self.next(true),
            "previous" => self.previous(),
            "back" => self.jump(position - step),
            "forward" => self.jump(position + step),
            "louder" => self.change_volume(louder),
            "quieter" => self.change_volume(-louder),
            "mute" => self.mute(),
            "faster" => self.step_speed(true),
            "slower" => self.step_speed(false),
            "full" => self.toggle_full(),
            "subtitles" => self.state.subtitles = !self.state.subtitles,
            "visual" => self.show_visual(self.ambient),
            "tips" => self.tips = !self.tips,
            _ => {}
        }
    }

    fn change_volume(&mut self, by: f32) {
        self.muted = None;
        self.state.volume = (self.state.volume + by).clamp(0.0, 1.0);
        if let Some(a) = &self.audio {
            a.set_volume(self.state.volume);
        }
        self.say(format!("Громкость {:.0}%", self.state.volume * 100.0));
    }

    fn jump(&mut self, to: f64) {
        self.seek(to);
        let at = self.audio.as_ref().map_or(0.0, |a| to.clamp(0.0, a.duration.max(0.0)));
        self.say(clock(at));
    }

    /// Прокрутка над плеером и видео.
    fn wheel(&mut self, ui: &egui::Ui) {
        let turn = ui.input(|i| {
            i.events.iter().fold(0.0, |sum, e| match e {
                egui::Event::MouseWheel { unit, delta, .. } => {
                    let one = if *unit == egui::MouseWheelUnit::Point { 24.0 } else { 1.0 };
                    sum + delta.y / one
                }
                _ => sum,
            })
        });
        if turn == 0.0 || egui::Popup::is_any_open(ui.ctx()) {
            return;
        }
        self.wheel += turn;
        let steps = self.wheel.trunc();
        self.wheel -= steps;
        if steps == 0.0 {
            return;
        }
        match self.state.settings.wheel {
            Wheel::Volume => self.change_volume(steps * self.state.settings.volume_step.min(0.05)),
            Wheel::Seek => {
                let at = self.audio.as_ref().map_or(0.0, |a| a.position());
                self.jump(at + f64::from(steps) * self.state.settings.step);
            }
            Wheel::Nothing => {}
        }
    }
}

impl eframe::App for Sonora {
    // выполняется и когда окно свёрнуто: переход к следующему треку и A-B
    fn logic(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        let known = self.wave.loudness.is_some();
        self.wave.poll();
        if !known && self.wave.loudness.is_some() {
            self.apply_leveling();
        }
        self.poll_scanner();
        self.updater.poll();
        if let Some(id) = self.scenes.poll(ctx) {
            // скачанное сразу включаем: ради этого его и качали
            self.state.settings.ambient = id;
            self.gallery = false;
            self.save();
        }
        self.menu_commands();
        self.open_files();
        self.poll_links();
        if self.sleep.is_some_and(|at| Instant::now() >= at) {
            self.sleep = None;
            if self.audio.as_ref().is_some_and(Audio::is_playing) {
                self.toggle();
            }
            self.message = "Таймер сна: пауза".into();
        }
        self.system_media();
        if self.audio.as_mut().is_some_and(Audio::moved_on) {
            if let Some((path, _)) = self.ready.take() {
                self.message.clear();
                if let Some(i) = self.index_of(&path) {
                    self.now_current(i, path);
                }
            }
        }
        self.prepare_next();
        if let Some(a) = &self.audio {
            if let Some(start) = self.ab.jump_target(a.position()) {
                self.seek(start);
            }
        }
        if self.audio.as_ref().is_some_and(|a| a.finished()) {
            match self.ab {
                // конец отрезка совпал с концом файла
                AbLoop::Range(start, _) => {
                    let ab = self.ab;
                    if let Some(i) = self.current {
                        self.play(i);
                        self.ab = ab;
                        self.seek(start);
                    }
                }
                _ if self.sleep_after_track => {
                    self.sleep_after_track = false;
                    self.stop();
                    self.message = "Таймер сна: пауза".into();
                }
                _ if !self.state.settings.auto_next && self.state.repeat != Repeat::One => self.stop(),
                _ => self.next(false),
            }
        }
        if self.audio.as_ref().is_some_and(|a| a.web.is_some()) {
            ctx.request_repaint_after(Duration::from_millis(330));
        }
        if self.audio.as_ref().is_some_and(|a| a.is_playing()) {
            let left = self
                .audio
                .as_ref()
                
                .filter(|a| a.duration > 0.0)
                .map_or(1.0, |a| a.duration - a.position());
            // точность нужна только на отрезке A-B и у самого конца трека
            let precise = self.ab != AbLoop::Off || left < 0.5;
            ctx.request_repaint_after(Duration::from_millis(if precise { 15 } else { 250 }));
        }
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let (rect, screen) = ui.input(|i| (i.viewport().outer_rect, i.viewport().monitor_size));
        // пока плеер тащат, верим мыши, а не запоздавшему ответу системы
        if let Some(rect) = rect.filter(|_| self.drag.is_none()) {
            if rect != self.main {
                self.moved = Instant::now();
            }
            self.main = rect;
        }
        self.screen = screen.unwrap_or(self.screen);
        let light = ui.ctx().system_theme() == Some(egui::Theme::Light);
        if self.state.settings.mode == Mode::System && look().light != light {
            theme::install(ui.ctx(), &self.state.settings);
        }
        self.fit_window(ui);
        self.shared_input(ui);
        self.wheel(ui);
        egui::CentralPanel::default()
            .frame(
                egui::Frame::new()
                    .fill(look().body)
                    .inner_margin(egui::Margin::symmetric(12, 0)),
            )
            .show(ui, |ui| {
                ui.spacing_mut().item_spacing.y = 0.0;
                let now = self.now(ui);
                let energy = self.meter.bars.iter().sum::<f32>() / self.meter.bars.len() as f32;
                theme::backdrop(ui.painter(), ui.ctx().content_rect(), now.position, energy);
                self.title_bar(ui);
                match look().kind {
                    Kind::Classic => self.classic_view(ui, &now),
                    Kind::Future => self.future_view(ui, &now),
                    Kind::Minimal => self.minimal_view(ui, &now),
                }
            });
        self.drop_hint(ui);
        self.playlist_window();
        self.video_window();
        self.about_window();
        self.equalizer_window();
        self.tips_window();
        self.settings_window();
        self.visual_window();
        windows::keep_on_top(self.state.on_top && !self.is_full());

        let ids = [
            egui::ViewportId::ROOT,
            egui::ViewportId::from_hash_of(PLAYLIST),
            egui::ViewportId::from_hash_of(VIDEO),
            egui::ViewportId::from_hash_of(EQUALIZER),
            egui::ViewportId::from_hash_of(TIPS),
            egui::ViewportId::from_hash_of(SETTINGS),
            egui::ViewportId::from_hash_of(VISUAL),
            egui::ViewportId::from_hash_of(ABOUT),
        ];
        let active = ui.ctx().input(|i| {
            ids.iter().any(|id| {
                i.raw
                    .viewports
                    .get(id)
                    .is_some_and(|v| v.focused.unwrap_or(false))
            })
        });
        if active && !self.active {
            windows::raise_all();
        }
        self.active = active;
    }

    fn on_exit(&mut self) {
        if let Some(before) = self.muted {
            self.state.volume = before;
        }
        self.state.settings.width = self.main.width();
        self.remember_place();
        self.save();
    }
}

fn main() -> eframe::Result {
    let files = system::files();
    let mut options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([460.0, 178.0])
            .with_min_inner_size([350.0, 98.0])
            .with_max_inner_size([1600.0, 440.0])
            .with_position([120.0, 90.0])
            // содержимое заходит под заголовок, кнопки окна остаются
            .with_fullsize_content_view(true)
            .with_titlebar_shown(false)
            .with_title_shown(false)
            // пустой значок: берётся из Sonora.app
            .with_icon(egui::IconData::default()),
        ..Default::default()
    };
    // три окна по очереди ждали бы экран, и видео шло бы рывками
    options.wgpu_options.surface.present_mode = eframe::wgpu::PresentMode::AutoNoVsync;
    eframe::run_native(
        windows::NAME,
        options,
        Box::new(|cc| Ok(Box::new(Sonora::new(&cc.egui_ctx, files)))),
    )
}
