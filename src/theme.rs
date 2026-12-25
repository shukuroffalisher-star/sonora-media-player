//! Цвета, шрифты и рисованные элементы интерфейса.

use eframe::egui::{
    self, Align2, Color32, CornerRadius, FontData, FontDefinitions, FontFamily, FontId, Painter,
    Pos2, Rect, Response, Sense, Shape, Stroke, StrokeKind, Ui, Vec2, WidgetInfo, Role, pos2,
    vec2,
};
use crate::spectrum::{BANDS, Meter};
use crate::settings::{Kind, Mode, Settings, Spectrum};
use std::cell::Cell;
use std::sync::Arc;

/// Цвета выбранного вида.
#[derive(Clone, Copy)]
pub struct Look {
    pub kind: Kind,
    pub light: bool,
    pub body: Color32,
    pub display: Color32,
    pub raised: Color32,
    pub hover: Color32,
    pub edge: Color32,
    pub text: Color32,
    pub dim: Color32,
    pub idle: Color32,
    pub accent: Color32,
    /// Второй цвет для переходов.
    pub second: Color32,
    pub on_accent: Color32,
    pub spectrum: Spectrum,
    pub rainbow: bool,
    pub peaks: bool,
}

const fn rgb(hex: u32) -> Color32 {
    Color32::from_rgb((hex >> 16) as u8, (hex >> 8) as u8, hex as u8)
}

const LIGHT_CLASSIC: Look = Look {
    light: true,
    body: rgb(0xe9e7e2),
    display: rgb(0xf8f7f4),
    raised: rgb(0xd9d6cf),
    hover: rgb(0xcbc7be),
    edge: rgb(0xcfccc4),
    text: rgb(0x23242a),
    dim: rgb(0x666870),
    idle: rgb(0xb3b0a8),
    accent: rgb(0xe2621a),
    second: rgb(0xe2621a),
    on_accent: Color32::WHITE,
    ..CLASSIC
};

const LIGHT_FUTURE: Look = Look {
    light: true,
    body: rgb(0xe6ecfb),
    display: rgb(0xf5f8ff),
    raised: rgb(0xd3ddf6),
    hover: rgb(0xbfcdf0),
    edge: rgb(0xaebfe8),
    text: rgb(0x141a3c),
    dim: rgb(0x55618f),
    idle: rgb(0xa7b4d9),
    accent: rgb(0x0084c7),
    second: rgb(0xd0219c),
    on_accent: Color32::WHITE,
    ..FUTURE
};

const LIGHT_MINIMAL: Look = Look {
    light: true,
    body: rgb(0xf6f6f7),
    display: Color32::WHITE,
    raised: rgb(0xe5e5e8),
    hover: rgb(0xd8d8dc),
    edge: rgb(0xdcdce0),
    text: rgb(0x1d1d1f),
    dim: rgb(0x6e6e73),
    idle: rgb(0xc2c2c7),
    accent: rgb(0x1d1d1f),
    second: rgb(0x1d1d1f),
    on_accent: Color32::WHITE,
    ..MINIMAL
};

const CLASSIC: Look = Look {
    kind: Kind::Classic,
    light: false,
    body: rgb(0x1b1d21),
    display: rgb(0x101114),
    raised: rgb(0x2a2d33),
    hover: rgb(0x363a42),
    edge: rgb(0x33363d),
    text: rgb(0xf1efea),
    dim: rgb(0x9b9da3),
    idle: rgb(0x4a4d55),
    accent: rgb(0xff8a3d),
    second: rgb(0xff8a3d),
    on_accent: rgb(0x101114),
    spectrum: Spectrum::Blocks,
    rainbow: true,
    peaks: true,
};

const FUTURE: Look = Look {
    kind: Kind::Future,
    body: rgb(0x080a1c),
    display: rgb(0x0c1030),
    raised: rgb(0x151a42),
    hover: rgb(0x212a66),
    edge: rgb(0x2a3580),
    text: rgb(0xe9f6ff),
    dim: rgb(0x8d9bd0),
    idle: rgb(0x39457f),
    accent: rgb(0x29e6ff),
    second: rgb(0xff3dc8),
    on_accent: rgb(0x080a1c),
    ..CLASSIC
};

const MINIMAL: Look = Look {
    kind: Kind::Minimal,
    body: rgb(0x202022),
    display: rgb(0x161617),
    raised: rgb(0x2f2f32),
    hover: rgb(0x3c3c40),
    edge: rgb(0x38383b),
    text: rgb(0xf5f5f7),
    dim: rgb(0x98989d),
    idle: rgb(0x505054),
    accent: rgb(0xf5f5f7),
    second: rgb(0xf5f5f7),
    on_accent: rgb(0x161617),
    ..CLASSIC
};

thread_local! {
    static LOOK: Cell<Look> = const { Cell::new(CLASSIC) };
}

pub fn look() -> Look {
    LOOK.get()
}

/// Цвета вида, как он выглядит сам по себе: для карточек в настройках.
pub fn sample(kind: Kind, light: bool) -> Look {
    match (kind, light) {
        (Kind::Classic, false) => CLASSIC,
        (Kind::Future, false) => FUTURE,
        (Kind::Minimal, false) => MINIMAL,
        (Kind::Classic, true) => LIGHT_CLASSIC,
        (Kind::Future, true) => LIGHT_FUTURE,
        (Kind::Minimal, true) => LIGHT_MINIMAL,
    }
}

/// Окно видео и визуализации остаётся тёмным и в светлом цвете.
pub fn darkly<R>(paint: impl FnOnce() -> R) -> R {
    let before = look();
    if before.light {
        LOOK.set(Look {
            accent: before.accent,
            second: before.second,
            on_accent: before.on_accent,
            ..sample(before.kind, false)
        });
        if before.kind == Kind::Minimal {
            LOOK.set(MINIMAL);
        }
    }
    let result = paint();
    LOOK.set(before);
    result
}

pub fn regular(size: f32) -> FontId {
    FontId::proportional(size)
}
pub fn bold(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("bold".into()))
}
pub fn digits(size: f32) -> FontId {
    FontId::monospace(size)
}

/// Системный шрифт macOS; если его нет, остаются встроенные шрифты.
fn fonts(kind: Kind) -> FontDefinitions {
    // в футуристическом виде тот же шрифт, но широкий
    let wide = if kind == Kind::Future { 122.0 } else { 100.0 };
    let mut defs = FontDefinitions::default();
    let mut files = std::collections::HashMap::new();
    let mut add = |name: &str, file: &str, weight: f32, family: FontFamily, base: FontFamily| {
        let mut chain = defs.families.get(&base).cloned().unwrap_or_default();
        let loaded = files.entry(file.to_owned()).or_insert_with(|| {
            let data = std::fs::read(file).ok().map(FontData::from_owned);
            data.map(|d| d.font)
        });
        // начертания делят один файл в памяти
        if let Some(blob) = loaded {
            let mut data = FontData::from_blob(blob.clone(), 0);
            data.tweak.coords = egui::epaint::text::VariationCoords::new([
                (b"wght", weight),
                (b"wdth", if weight > 600.0 { wide } else { 100.0 }),
            ]);
            defs.font_data.insert(name.into(), Arc::new(data));
            chain.insert(0, name.into());
        }
        defs.families.insert(family, chain);
    };
    let (sans, mono) = (
        "/System/Library/Fonts/SFNS.ttf",
        "/System/Library/Fonts/SFNSMono.ttf",
    );
    use FontFamily::{Monospace, Name, Proportional};
    add("sf-bold", sans, 680.0, Name("bold".into()), Proportional);
    add("sf", sans, 420.0, Proportional, Proportional);
    add("sf-mono", mono, 400.0, Monospace, Monospace);
    defs
}

/// Применяет вид и цвета. Вызывается при запуске и после каждой настройки.
pub fn install(ctx: &egui::Context, settings: &Settings) {
    let light = match settings.mode {
        Mode::Dark => false,
        Mode::Light => true,
        Mode::System => ctx.system_theme() == Some(egui::Theme::Light),
    };
    let mut look = sample(settings.kind, light);
    if let Some([r, g, b]) = settings.accent {
        look.accent = Color32::from_rgb(r, g, b);
        if settings.kind != Kind::Future {
            look.second = look.accent;
        }
        let bright = 0.3 * f32::from(r) + 0.59 * f32::from(g) + 0.11 * f32::from(b);
        look.on_accent = if bright > 120.0 { CLASSIC.display } else { Color32::WHITE };
    }
    look.spectrum = settings.spectrum;
    look.rainbow = settings.rainbow;
    look.peaks = settings.peaks;
    LOOK.set(look);
    let shown = egui::Id::unique("fonts");
    if ctx.data(|d| d.get_temp::<u8>(shown)) != Some(settings.kind as u8) {
        ctx.data_mut(|d| d.insert_temp(shown, settings.kind as u8));
        ctx.set_fonts(fonts(settings.kind));
    }
    let round = if settings.kind == Kind::Future { 3 } else { 6 };
    ctx.set_theme(if light { egui::Theme::Light } else { egui::Theme::Dark });
    ctx.all_styles_mut(|style| {
        for (text_style, font) in &mut style.text_styles {
            if matches!(text_style, egui::TextStyle::Body | egui::TextStyle::Button) {
                font.size = 12.0;
            }
        }
        style.spacing.button_padding = vec2(8.0, 3.0);
        style.spacing.item_spacing = vec2(5.0, 5.0);
        style.spacing.interact_size.y = 23.0;
        style.interaction.tooltip_delay = if settings.hints { 0.3 } else { 1e6 };
        let v = &mut style.visuals;
        v.panel_fill = look.body;
        v.window_fill = look.raised;
        v.text_edit_bg_color = Some(look.display);
        v.selection.bg_fill = look.accent.gamma_multiply(0.35);
        v.selection.stroke = Stroke::new(1.0, look.accent);
        let w = &mut v.widgets;
        for (state, fill, text) in [
            (&mut w.noninteractive, look.body, look.dim),
            (&mut w.inactive, look.raised, look.text),
            (&mut w.hovered, look.hover, look.text),
            (&mut w.active, look.edge, look.text),
            (&mut w.open, look.hover, look.text),
        ] {
            state.bg_fill = fill;
            state.weak_bg_fill = fill;
            state.bg_stroke = match settings.kind {
                Kind::Future => Stroke::new(1.0, look.edge),
                _ => Stroke::NONE,
            };
            state.fg_stroke = Stroke::new(1.0, text);
            state.corner_radius = CornerRadius::same(round);
            state.expansion = 0.0;
        }
    });
}

/// Текст в одну строку с многоточием. Возвращает занятую ширину.
pub fn line(p: &Painter, pos: Pos2, text: &str, font: FontId, color: Color32, max: f32) -> f32 {
    let mut job = egui::text::LayoutJob::simple_singleline(text.to_owned(), font, color);
    job.wrap.max_width = max.max(0.0);
    job.wrap.max_rows = 1;
    job.wrap.break_anywhere = true;
    let galley = p.layout_job(job);
    let width = galley.size().x;
    p.galley(pos, galley, color);
    width
}

#[derive(Clone, Copy, PartialEq)]
pub enum Icon {
    Play,
    Pause,
    Stop,
    Previous,
    Next,
    Repeat,
    RepeatOne,
    Shuffle,
    Remove,
    Expand,
    Shrink,
    Pin,
    Bookmark,
    Speaker,
    Muted,
    Camera,
    Spark,
    Moon,
    List,
    Sliders,
    Gear,
    Film,
}

pub fn paint_icon(p: &Painter, c: Pos2, s: f32, icon: Icon, color: Color32) {
    let tri = |x0: f32, x1: f32| {
        Shape::convex_polygon(
            vec![
                c + vec2(x0 * s, -s),
                c + vec2(x1 * s, 0.0),
                c + vec2(x0 * s, s),
            ],
            color,
            Stroke::NONE,
        )
    };
    let bar = |x: f32, w: f32| {
        p.rect_filled(
            Rect::from_center_size(c + vec2(x * s, 0.0), vec2(w * s, 2.0 * s)),
            1.0,
            color,
        );
    };
    let stroke = Stroke::new(1.8, color);
    match icon {
        Icon::Play => {
            p.add(tri(-0.65, 1.05));
        }
        Icon::Pause => {
            bar(-0.5, 0.55);
            bar(0.5, 0.55);
        }
        Icon::Stop => {
            p.rect_filled(Rect::from_center_size(c, Vec2::splat(1.7 * s)), 2.0, color);
        }
        Icon::Previous => {
            p.add(tri(0.9, -0.7));
            bar(-0.95, 0.32);
        }
        Icon::Next => {
            p.add(tri(-0.9, 0.7));
            bar(0.95, 0.32);
        }
        Icon::Shuffle => {
            for d in [1.0, -1.0] {
                let at = |x: f32, y: f32| c + vec2(x * s, y * s * d);
                p.line(
                    vec![at(-1.3, -0.7), at(-0.6, -0.7), at(0.4, 0.7), at(0.9, 0.7)],
                    stroke,
                );
                p.add(Shape::convex_polygon(
                    vec![at(0.75, 0.15), at(1.45, 0.7), at(0.75, 1.25)],
                    color,
                    Stroke::NONE,
                ));
            }
        }
        Icon::Expand | Icon::Shrink => {
            // четыре уголка: наружу или внутрь
            let (edge, arm) = if icon == Icon::Expand { (1.05, 0.35) } else { (0.35, 1.05) };
            for (dx, dy) in [(1.0, 1.0), (1.0, -1.0), (-1.0, 1.0), (-1.0, -1.0)] {
                let at = |x: f32, y: f32| c + vec2(x * s * dx, y * s * dy);
                p.line(vec![at(arm, edge), at(edge, edge), at(edge, arm)], stroke);
            }
        }
        Icon::Pin => {
            p.circle_filled(c - vec2(0.0, 0.45 * s), 0.6 * s, color);
            p.line_segment([c, c + vec2(0.0, 1.2 * s)], stroke);
        }
        Icon::Bookmark => {
            let at = |x: f32, y: f32| c + vec2(x * s, y * s);
            p.add(Shape::closed_line(
                vec![at(-0.7, -1.0), at(0.7, -1.0), at(0.7, 1.0), at(0.0, 0.4), at(-0.7, 1.0)],
                stroke,
            ));
        }
        Icon::Camera => {
            let body = Rect::from_center_size(c + vec2(0.0, 0.1 * s), vec2(2.4 * s, 1.7 * s));
            p.rect_stroke(body, 2.0, stroke, StrokeKind::Middle);
            p.circle_stroke(body.center(), 0.45 * s, stroke);
        }
        Icon::Speaker | Icon::Muted => {
            let at = |x: f32, y: f32| c + vec2(x * s, y * s);
            p.rect_filled(Rect::from_min_max(at(-1.2, -0.45), at(-0.6, 0.45)), 1.0, color);
            p.add(Shape::convex_polygon(
                vec![at(-0.7, -0.4), at(0.1, -1.0), at(0.1, 1.0), at(-0.7, 0.4)],
                color,
                Stroke::NONE,
            ));
            if icon == Icon::Muted {
                p.line_segment([at(0.45, -0.45), at(1.3, 0.45)], stroke);
                p.line_segment([at(0.45, 0.45), at(1.3, -0.45)], stroke);
            } else {
                for r in [0.6, 1.15] {
                    let arc = (-4..=4).map(|k| {
                        let a = k as f32 * 0.2;
                        at(0.1 + r * a.cos(), r * a.sin())
                    });
                    p.line(arc.collect(), stroke);
                }
            }
        }
        Icon::Moon => {
            // полумесяц: внешняя дуга и внутренняя, обе между теми же рогами
            let arc = |center: Pos2, radius: f32, from: f32, to: f32| {
                (0..=16)
                    .map(|i| {
                        let a = from + (to - from) * i as f32 / 16.0;
                        center + vec2(a.cos(), a.sin()) * radius
                    })
                    .collect::<Vec<_>>()
            };
            let r = s * 0.95;
            let (from, to) = (-1.25_f32, -5.65_f32);
            let mut line = arc(c, r, from, to);
            let (a, b) = (line[0], line[16]);
            let middle = a + (b - a) * 0.5;
            let bow = (c - middle).normalized() * r * 0.62;
            for i in (0..16).rev() {
                let t = i as f32 / 16.0;
                line.push(a + (b - a) * t + bow * (4.0 * t * (1.0 - t)));
            }
            p.line(line, stroke);
        }
        Icon::Spark => {
            for (x, h) in [(-1.0, 0.45), (-0.5, 1.0), (0.0, 0.6), (0.5, 0.95), (1.0, 0.35)] {
                p.line_segment([c + vec2(x * s, -h * s), c + vec2(x * s, h * s)], stroke);
            }
        }
        Icon::List => {
            for y in [-0.8, 0.0, 0.8] {
                p.circle_filled(c + vec2(-s, y * s), 0.2 * s, color);
                p.line_segment([c + vec2(-0.5 * s, y * s), c + vec2(1.1 * s, y * s)], stroke);
            }
        }
        Icon::Sliders => {
            for (x, y) in [(-0.8, 0.35), (0.0, -0.4), (0.8, 0.1)] {
                p.line_segment([c + vec2(x * s, -s), c + vec2(x * s, s)], stroke);
                p.circle_filled(c + vec2(x * s, y * s), 0.36 * s, color);
            }
        }
        Icon::Gear => {
            for k in 0..8 {
                let a = k as f32 * std::f32::consts::FRAC_PI_4;
                let d = vec2(a.cos(), a.sin()) * s;
                p.line_segment([c + d * 0.7, c + d * 1.15], Stroke::new(0.42 * s, color));
            }
            p.circle_stroke(c, 0.6 * s, Stroke::new(0.36 * s, color));
        }
        Icon::Film => {
            let body = Rect::from_center_size(c, vec2(2.3 * s, 1.8 * s));
            p.rect_stroke(body, 1.5, stroke, StrokeKind::Middle);
            p.add(Shape::convex_polygon(
                vec![c + vec2(-0.3 * s, -0.45 * s), c + vec2(0.5 * s, 0.0), c + vec2(-0.3 * s, 0.45 * s)],
                color,
                Stroke::NONE,
            ));
        }
        Icon::Remove => {
            p.line_segment([c + vec2(-s, -s), c + vec2(s, s)], stroke);
            p.line_segment([c + vec2(-s, s), c + vec2(s, -s)], stroke);
        }
        Icon::Repeat | Icon::RepeatOne => {
            let (w, h) = (1.25 * s, 0.8 * s);
            // две половины петли и по стрелке на каждой
            for d in [1.0, -1.0] {
                let at = |x: f32, y: f32| c + vec2(x * d, y * d);
                p.line(
                    vec![
                        at(-w, 0.15 * s),
                        at(-w, -0.4 * s),
                        at(-w + 0.4 * s, -h),
                        at(w - 0.1 * s, -h),
                    ],
                    stroke,
                );
                p.add(Shape::convex_polygon(
                    vec![
                        at(w - 0.35 * s, -h - 0.55 * s),
                        at(w + 0.35 * s, -h),
                        at(w - 0.35 * s, -h + 0.55 * s),
                    ],
                    color,
                    Stroke::NONE,
                ));
            }
            if icon == Icon::RepeatOne {
                let badge = c + vec2(1.55 * s, -1.35 * s);
                p.circle_filled(badge, 6.5, look().accent);
                p.text(badge, Align2::CENTER_CENTER, "1", bold(9.5), look().on_accent);
            }
        }
    }
}

/// Круглая кнопка со значком. `primary` — большая акцентная.
pub fn round_button(
    ui: &Ui,
    center: Pos2,
    radius: f32,
    icon: Icon,
    label: &str,
    primary: bool,
    lit: bool,
) -> Response {
    let rect = Rect::from_center_size(center, Vec2::splat(radius * 2.0));
    let id = ui.scope_id().with(("round", center.x.to_bits(), radius.to_bits()));
    let response = ui.interact(rect, id, Sense::click());
    response.widget_info(|| WidgetInfo::labeled(Role::Button, true, label));
    let hover = ui.ctx().animate_bool(id, response.hovered());
    let p = ui.painter();
    let r = if response.is_pointer_button_down_on() {
        radius * 0.95
    } else {
        radius
    };
    let color = if primary && look().kind == Kind::Future {
        glow(p, center, r * 1.5, look().accent, 0.10 + hover * 0.10);
        p.circle_filled(center, r, look().display);
        p.circle_stroke(center, r, Stroke::new(1.8, look().accent));
        look().accent.lerp_to_gamma(look().text, hover * 0.6)
    } else if primary {
        p.circle_filled(center, r + 2.5, look().display);
        p.circle_filled(center, r, look().accent.lerp_to_gamma(Color32::WHITE, hover * 0.18));
        look().display
    } else {
        p.circle_filled(center, r, look().hover.gamma_multiply(hover));
        if lit { look().accent } else { look().dim.lerp_to_gamma(look().text, 0.5 + hover * 0.5) }
    };
    if response.has_focus() {
        p.circle_stroke(center, radius + 2.0, Stroke::new(1.5, look().text));
    }
    paint_icon(p, center, radius * if primary { 0.34 } else { 0.42 }, icon, color);
    response.on_hover_text(label)
}

/// Кнопка с надписью и, если нужно, значком. `right` — где её правый край.
pub fn pill(ui: &Ui, right: Pos2, icon: Option<Icon>, text: &str, hint: &str, lit: bool) -> Response {
    let color = if lit { look().on_accent } else { look().text };
    let galley = ui.painter().layout_no_wrap(text.into(), bold(11.0), color);
    let mark = if icon.is_some() { 17.0 } else { 0.0 };
    let size = vec2(galley.size().x + mark + 16.0, 22.0);
    let rect = Rect::from_min_size(pos2(right.x - size.x, right.y - size.y / 2.0), size);
    let response = ui.interact(rect, ui.scope_id().with(("pill", hint)), Sense::click());
    response.widget_info(|| WidgetInfo::labeled(Role::Button, true, text));
    let fill = match (lit, response.hovered()) {
        (true, _) => look().accent,
        (_, true) => look().hover,
        _ => look().raised,
    };
    ui.painter().rect_filled(rect, 6.0, fill);
    if let Some(icon) = icon {
        paint_icon(ui.painter(), pos2(rect.left() + 14.0, right.y), 4.5, icon, color);
    }
    let at = pos2(rect.left() + 8.0 + mark, right.y - galley.size().y / 2.0);
    ui.painter().galley(at, galley, color);
    response.on_hover_text(hint)
}

/// Громкость. Возвращает (изменилась, отпущена).
pub fn volume(ui: &Ui, rect: Rect, value: &mut f32) -> (bool, bool) {
    let track = Rect::from_min_max(pos2(rect.left() + 24.0, rect.top()), rect.max);
    let response = ui.interact(track, ui.scope_id().with("volume"), Sense::click_and_drag());
    let mut changed = false;
    if let Some(at) = response.interact_pointer_pos() {
        let new = ((at.x - track.left()) / track.width()).clamp(0.0, 1.0);
        changed = new != *value;
        *value = new;
    }
    response.widget_info(|| WidgetInfo::slider(true, f64::from(*value), "Громкость"));
    let p = ui.painter();
    let y = track.center().y;
    let x = track.left() + track.width() * *value;
    let groove = Rect::from_min_max(pos2(track.left(), y - 1.5), pos2(track.right(), y + 1.5));
    p.rect_filled(groove, 2.0, look().idle);
    let full = if look().kind == Kind::Future { look().accent } else { look().text };
    p.rect_filled(groove.with_max_x(x), 2.0, full);
    p.circle_filled(
        pos2(x, y),
        if response.hovered() || response.dragged() { 6.0 } else { 4.5 },
        look().text,
    );
    response.on_hover_text(format!("Громкость {:.0}%", *value * 100.0));
    let released = ui.input(|i| i.pointer.any_released());
    (changed, released)
}

/// Пластинка вместо обложки: цвет зависит от названия, метка идёт по кругу.
pub fn disc(p: &Painter, rect: Rect, title: &str, angle: f32) {
    const LABELS: [Color32; 6] = [
        Color32::from_rgb(0xff, 0x8a, 0x3d),
        Color32::from_rgb(0xe8, 0x5d, 0x5d),
        Color32::from_rgb(0xe9, 0xc4, 0x6a),
        Color32::from_rgb(0x5f, 0xb4, 0x9c),
        Color32::from_rgb(0x6a, 0x9f, 0xd8),
        Color32::from_rgb(0xd9, 0xd3, 0xc7),
    ];
    let hash = title
        .bytes()
        .fold(7usize, |h, b| h.wrapping_mul(31).wrapping_add(b.into()));
    let label = LABELS[hash % LABELS.len()];
    let (c, r) = (rect.center(), rect.width() / 2.0);
    p.circle_filled(c, r, Color32::from_rgb(0x25, 0x27, 0x2c));
    for k in 0..7 {
        let ring = r * (0.94 - k as f32 * 0.075);
        p.circle_stroke(c, ring, Stroke::new(1.0, Color32::from_rgb(0x17, 0x18, 0x1c)));
    }
    // блик на дорожках поворачивается вместе с пластинкой
    for base in [0.0, std::f32::consts::PI] {
        for k in 0..6 {
            let ring = r * (0.9 - k as f32 * 0.075);
            let arc = (0..=8)
                .map(|j| {
                    let a = angle + base + (j as f32 - 4.0) * 0.07;
                    c + vec2(a.cos(), a.sin()) * ring
                })
                .collect();
            p.line(arc, Stroke::new(1.2, Color32::from_white_alpha(38)));
        }
    }
    p.circle_filled(c, r * 0.38, label);
    let a = angle + 0.9;
    p.circle_filled(c + vec2(a.cos(), a.sin()) * r * 0.25, r * 0.045, look().display);
    p.circle_filled(c, r * 0.06, look().display);
}

/// Цвет спектра на высоте `t` от 0 до 1.
fn heat(t: f32) -> Color32 {
    if !look().rainbow {
        return look().accent.lerp_to_gamma(look().second, t);
    }
    let stops = [0x2fc44f, 0x8fd63a, 0xf4d035, 0xff8a2a, 0xf03a2e].map(rgb);
    let t = t.clamp(0.0, 1.0) * (stops.len() - 1) as f32;
    let i = (t as usize).min(stops.len() - 2);
    stops[i].lerp_to_gamma(stops[i + 1], t - i as f32)
}

/// Спектр: внизу зелёный, вверху красный, пики медленно падают.
pub fn analyzer(p: &Painter, rect: Rect, meter: &Meter) {
    const ROWS: usize = 11;
    let (w, h) = (rect.width() / BANDS as f32, rect.height() / ROWS as f32);
    let top = |v: f32| rect.bottom() - v * rect.height();
    match look().spectrum {
        Spectrum::Off => return,
        Spectrum::Line => {
            let at = |b: usize| pos2(rect.left() + (b as f32 + 0.5) * w, top(meter.bars[b].max(0.02)));
            for b in 1..BANDS {
                let color = heat((meter.bars[b - 1] + meter.bars[b]) / 2.0);
                p.line_segment([at(b - 1), at(b)], Stroke::new(1.8, color));
            }
        }
        shape => {
            for band in 0..BANDS {
                let x = rect.left() + band as f32 * w;
                let cell = |y0: f32, y1: f32| Rect::from_min_max(pos2(x, y0), pos2(x + w - 1.2, y1));
                let lit = (meter.bars[band] * ROWS as f32).round() as usize;
                for row in 0..ROWS {
                    let y = rect.bottom() - (row + 1) as f32 * h;
                    let color = heat(row as f32 / (ROWS - 1) as f32);
                    let gap = if shape == Spectrum::Blocks { 1.0 } else { 0.0 };
                    if row < lit {
                        p.rect_filled(cell(y, y + h - gap), 0.5, color);
                    } else if shape == Spectrum::Blocks {
                        p.rect_filled(cell(y, y + h - gap), 0.5, color.gamma_multiply(0.10));
                    }
                }
            }
        }
    }
    if look().peaks {
        for band in 0..BANDS {
            let peak = meter.peaks[band];
            if peak > 0.02 {
                let at = pos2(rect.left() + band as f32 * w, (top(peak) - 1.0).max(rect.top()));
                let cap = Rect::from_min_size(at, vec2(w - 1.2, 1.5));
                p.rect_filled(cap, 0.0, look().text);
            }
        }
    }
}

/// Мягкое свечение.
pub fn glow(p: &Painter, c: Pos2, r: f32, color: Color32, strength: f32) {
    let mut mesh = egui::Mesh::default();
    mesh.colored_vertex(c, color.gamma_multiply(strength * 2.0));
    for k in 0..=40 {
        let a = k as f32 / 40.0 * std::f32::consts::TAU;
        mesh.colored_vertex(c + vec2(a.cos(), a.sin()) * r, Color32::TRANSPARENT);
        if k > 0 {
            mesh.add_triangle(0, k, k + 1);
        }
    }
    p.add(mesh);
}

/// Фон окна. Обычные виды ровные, футуристический с туманностью и сеткой,
/// которая уходит к горизонту и едет вместе с музыкой.
pub fn backdrop(p: &Painter, rect: Rect, position: f64, energy: f32) {
    if look().kind != Kind::Future {
        return;
    }
    let l = look();
    let mut sky = egui::Mesh::default();
    let corners = if l.light {
        [0xdfe9ff, 0xf1e3fb, 0xf3f6ff, 0xeaf6ff]
    } else {
        [0x0b0d2a, 0x150a30, 0x05060f, 0x05060f]
    };
    let places = [rect.left_top(), rect.right_top(), rect.right_bottom(), rect.left_bottom()];
    for (at, color) in places.into_iter().zip(corners) {
        sky.colored_vertex(at, rgb(color));
    }
    sky.add_triangle(0, 1, 2);
    sky.add_triangle(0, 2, 3);
    p.add(sky);
    let far = rect.width() * 0.45;
    glow(p, rect.left_top() + vec2(rect.width() * 0.18, rect.height() * 0.5), far, l.accent, 0.06 + energy * 0.08);
    glow(p, rect.right_top() + vec2(-rect.width() * 0.1, 0.0), far, l.second, 0.06 + energy * 0.06);
    let depth = (rect.height() * 0.42).min(110.0);
    let horizon = rect.bottom() - depth;
    let line = |a: Pos2, b: Pos2, fade: f32| {
        p.line_segment([a, b], Stroke::new(1.0, l.second.gamma_multiply(fade)));
    };
    for k in -12..=12 {
        let x = rect.center().x + k as f32 * rect.width() * 0.03;
        let near = rect.center().x + k as f32 * rect.width() * 0.13;
        line(pos2(x, horizon), pos2(near, rect.bottom()), 0.10);
    }
    let run = (position * 0.7).fract() as f32;
    for k in 0..8 {
        let t = (k as f32 + run) / 8.0;
        let y = horizon + depth * t * t;
        line(pos2(rect.left(), y), pos2(rect.right(), y), 0.04 + 0.20 * t);
    }
}

/// Сердце футуристического вида: кольцо времени, вокруг него спектр.
pub fn reactor(p: &Painter, c: Pos2, r: f32, meter: &Meter, done: f32, turn: f64) {
    use std::f32::consts::{PI, TAU};
    let l = look();
    let energy = meter.bars.iter().sum::<f32>() / BANDS as f32;
    glow(p, c, r * (1.7 + energy * 0.7), l.accent, 0.10 + energy * 0.25);
    let at = |a: f32, r: f32| c + vec2(a.sin(), -a.cos()) * r;
    // спектр симметричный: басы внизу, верха сверху
    if l.spectrum != Spectrum::Off {
        for band in 0..BANDS {
            let t = (band as f32 + 0.5) / BANDS as f32;
            let color = if l.rainbow { l.second.lerp_to_gamma(l.accent, t) } else { heat(t) };
            let long = 2.0 + meter.bars[band] * r * 0.42;
            for side in [-1.0, 1.0] {
                let a = side * (PI - t * PI);
                let ends = [at(a, r + 7.0), at(a, r + 7.0 + long)];
                p.line_segment(ends, Stroke::new(5.0, color.gamma_multiply(0.18)));
                p.line_segment(ends, Stroke::new(2.0, color));
            }
        }
    }
    let arc = |from: f32, to: f32, r: f32, stroke: Stroke| {
        let n = ((to - from).abs() * 12.0) as usize + 2;
        let points = (0..=n).map(|k| at(from + (to - from) * k as f32 / n as f32, r));
        p.line(points.collect(), stroke);
    };
    arc(0.0, TAU, r, Stroke::new(2.0, l.idle.gamma_multiply(0.7)));
    // медленные засечки внутри
    let turn = (turn * 0.25 % std::f64::consts::TAU) as f32;
    for k in 0..3 {
        let a = turn + k as f32 * TAU / 3.0;
        arc(a, a + 0.9, r - 6.0, Stroke::new(1.2, l.second.gamma_multiply(0.7)));
    }
    let steps = 48;
    for k in 0..steps {
        let (a, b) = (k as f32 / steps as f32, (k + 1) as f32 / steps as f32);
        if a >= done {
            break;
        }
        let color = l.accent.lerp_to_gamma(l.second, a);
        arc(a * TAU, b.min(done) * TAU, r, Stroke::new(6.0, color.gamma_multiply(0.18)));
        arc(a * TAU, b.min(done) * TAU, r, Stroke::new(2.6, color));
    }
    let head = at(done * TAU, r);
    glow(p, head, 9.0, l.text, 0.3);
    p.circle_filled(head, 2.8, l.text);
}

/// Три столбика у играющего трека.
pub fn equalizer(p: &Painter, c: Pos2, time: f64, playing: bool) {
    for i in 0..3 {
        let h = if playing {
            4.0 + 9.0 * ((time * (5.0 + i as f64 * 1.7) + i as f64 * 2.0).sin().abs() as f32)
        } else {
            4.0
        };
        let h = h * 0.75;
        let x = c.x + (i as f32 - 1.0) * 4.0;
        p.rect_filled(
            Rect::from_min_max(pos2(x - 1.0, c.y + 5.0 - h), pos2(x + 1.0, c.y + 5.0)),
            1.0,
            look().accent,
        );
    }
}

pub fn outline(p: &Painter, rect: Rect, radius: u8, color: Color32) {
    p.rect_stroke(
        rect,
        CornerRadius::same(radius),
        Stroke::new(1.0, color),
        StrokeKind::Inside,
    );
}
