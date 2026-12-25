//! Визуализация музыки и Ambient mode: картинка, под которую хорошо слушать.

use crate::ffmpeg::{Frames, VideoInfo, probe};
use crate::spectrum::{BANDS, Meter};
use crate::theme::glow;
use eframe::egui::{Color32, Mesh, Painter, Pos2, Rect, Stroke, TextureHandle, TextureOptions, Ui, ecolor::Hsva, pos2, vec2};
use std::collections::VecDeque;
use std::f32::consts::{PI, TAU};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, channel};

pub const NAMES: [&str; 8] = [
    "Спектр", "Осциллограф", "Кольцо", "Тоннель", "Звёзды", "Сияние", "Искры", "Горы",
];

fn hue(h: f32, value: f32, alpha: f32) -> Color32 {
    Hsva::new(h.rem_euclid(1.0), 0.92, value, alpha).into()
}

struct Spark {
    at: Pos2,
    speed: eframe::egui::Vec2,
    life: f32,
    hue: f32,
}

#[derive(Default)]
pub struct Visual {
    time: f32,
    /// Скорость растёт с басом, поэтому движение накапливаем отдельно.
    run: f32,
    bass: f32,
    /// Прошлые спектры, новые в начале.
    past: VecDeque<[f32; BANDS]>,
    since: f32,
    sparks: Vec<Spark>,
    seed: u32,
}

impl Visual {
    fn random(&mut self) -> f32 {
        // xorshift: случайность только для красоты
        let mut x = self.seed.max(1);
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        self.seed = x;
        (x >> 8) as f32 / (1u32 << 24) as f32
    }

    pub fn paint(&mut self, p: &Painter, r: Rect, kind: usize, m: &Meter, wave: &[f32], dt: f32) {
        let bass = m.bars[..4].iter().sum::<f32>() / 4.0;
        self.bass += (bass - self.bass) * (dt * 9.0).min(1.0);
        self.time += dt;
        self.run += dt * (0.15 + self.bass * 1.4);
        self.since += dt;
        if self.since > 0.045 {
            self.since = 0.0;
            self.past.push_front(m.bars);
            self.past.truncate(48);
        }
        p.rect_filled(r, 0.0, Color32::from_rgb(5, 6, 12));
        let p = &p.with_clip_rect(r);
        match kind {
            0 => self.spectrum(p, r, m),
            1 => self.scope(p, r, wave),
            2 => self.ring(p, r, m),
            3 => self.tunnel(p, r),
            4 => self.stars(p, r),
            5 => self.aurora(p, r, m),
            6 => self.fountain(p, r, m, dt),
            _ => self.mountains(p, r),
        }
    }

    fn spectrum(&self, p: &Painter, r: Rect, m: &Meter) {
        let n = 64;
        let w = r.width() / n as f32;
        let floor = r.top() + r.height() * 0.74;
        for i in 0..n {
            let t = i as f32 / (n - 1) as f32;
            let h = level(&m.bars, t).powf(1.2) * r.height() * 0.66 + 2.0;
            let color = hue(0.55 + t * 0.4 + self.time * 0.02, 1.0, 1.0);
            let x = r.left() + i as f32 * w;
            column(p, x, w - 2.0, floor, floor - h, color, color.gamma_multiply(0.35));
            // отражение
            column(p, x, w - 2.0, floor + 3.0, floor + 3.0 + h * 0.35, color.gamma_multiply(0.28), Color32::TRANSPARENT);
            let y = floor - level(&m.peaks, t).powf(1.2) * r.height() * 0.66 - 5.0;
            p.rect_filled(Rect::from_min_size(pos2(x, y), vec2(w - 2.0, 2.0)), 0.0, Color32::WHITE);
        }
    }

    fn scope(&self, p: &Painter, r: Rect, wave: &[f32]) {
        if wave.len() < 1100 {
            return;
        }
        // начинаем с перехода через ноль, чтобы волна не прыгала
        let start = (1..wave.len() - 1024)
            .find(|&i| wave[i - 1] <= 0.0 && wave[i] > 0.0)
            .unwrap_or(0);
        let points: Vec<Pos2> = (0..512)
            .map(|i| {
                let x = i as f32 / 511.0;
                let fade = (x * PI).sin().powf(0.4);
                let y = wave[start + i * 2] * fade * r.height() * 0.46;
                pos2(r.left() + x * r.width(), r.center().y - y.clamp(-r.height() * 0.48, r.height() * 0.48))
            })
            .collect();
        let h = 0.48 + self.time * 0.02;
        glow(p, r.center(), r.width() * 0.45, hue(h, 1.0, 1.0), 0.03 + self.bass * 0.12);
        for (width, alpha) in [(14.0, 0.05), (7.0, 0.12), (3.0, 0.5)] {
            p.line(points.clone(), Stroke::new(width, hue(h, 1.0, alpha)));
        }
        p.line(points, Stroke::new(1.3, Color32::WHITE));
    }

    fn ring(&self, p: &Painter, r: Rect, m: &Meter) {
        let c = r.center();
        let base = r.height().min(r.width()) * (0.19 + self.bass * 0.05);
        glow(p, c, base * 2.6, hue(0.62 + self.time * 0.03, 1.0, 1.0), 0.06 + self.bass * 0.2);
        // эхо прошлых мгновений расходится наружу
        for (k, past) in self.past.iter().enumerate().step_by(5).skip(1).take(7) {
            let grow = base * (1.0 + k as f32 * 0.045);
            let color = hue(0.62 + k as f32 * 0.012 + self.time * 0.03, 1.0, 0.32 * (1.0 - k as f32 / 40.0));
            let points = (0..=96).map(|i| {
                let a = i as f32 / 96.0 * TAU;
                let t = 1.0 - (i as f32 / 48.0 - 1.0).abs();
                c + vec2(a.sin(), a.cos()) * (grow + level(past, t) * base * 0.55)
            });
            p.line(points.collect(), Stroke::new(1.4, color));
        }
        for i in 0..160 {
            let a = i as f32 / 160.0 * TAU + self.time * 0.08;
            let t = 1.0 - (i as f32 / 80.0 - 1.0).abs();
            let d = vec2(a.sin(), a.cos());
            let long = 3.0 + level(&m.bars, t).powf(1.3) * base * 1.25;
            let color = hue(0.5 + t * 0.4 + self.time * 0.03, 1.0, 1.0);
            p.line_segment([c + d * base, c + d * (base + long)], Stroke::new(2.6, color));
        }
        p.circle_stroke(c, base - 4.0, Stroke::new(1.5, Color32::from_white_alpha(120)));
    }

    fn tunnel(&self, p: &Painter, r: Rect) {
        let far = r.width().hypot(r.height()) * 0.6;
        let sway = vec2((self.time * 0.5).sin(), (self.time * 0.37).cos()) * r.height() * 0.10;
        for k in (0..26).rev() {
            let z = (k as f32 + 1.0 - (self.run * 1.6).fract()) / 26.0;
            let size = far * (1.0 - z).powi(3) + 4.0;
            let c = r.center() + sway * z;
            let bars = self.past.get(k + 1).copied().unwrap_or_default();
            let turn = self.time * 0.2 + z * 2.4;
            let points = (0..=60).map(|i| {
                let a = i as f32 / 60.0 * TAU;
                let t = 1.0 - (i as f32 / 30.0 - 1.0).abs();
                c + vec2((a + turn).cos(), (a + turn).sin()) * size * (1.0 + smooth(&bars, t) * 0.32)
            });
            let near = 1.0 - z;
            let color = hue(0.72 + z * 0.55 + self.time * 0.04, 1.0, (0.15 + near * 0.85) * z.min(0.2) * 5.0);
            p.line(points.collect(), Stroke::new(0.8 + near * 3.4, color));
        }
        glow(p, r.center() + sway, r.height() * 0.22, Color32::WHITE, 0.05 + self.bass * 0.3);
    }

    fn stars(&self, p: &Painter, r: Rect) {
        let c = r.center();
        let far = r.width().max(r.height()) * 0.75;
        glow(p, c, far * 0.5, hue(0.66 + self.time * 0.015, 1.0, 1.0), 0.04 + self.bass * 0.14);
        for i in 0..420u32 {
            // место звезды постоянно и следует из её номера
            let f = |k: u32| (i.wrapping_mul(k) % 1013) as f32 / 1013.0;
            let a = f(397) * TAU + self.time * 0.03;
            let z = (f(211) - self.run * (0.12 + f(577) * 0.12)).rem_euclid(1.0);
            let at = |z: f32| c + vec2(a.cos(), a.sin()) * far * (0.03 + f(733) * 0.25) / (z + 0.05);
            let (head, tail) = (at(z), at(z + 0.012 + self.bass * 0.05));
            let near = (1.0 - z).powi(2);
            let color = hue(0.55 + f(131) * 0.25, 1.0, 1.0).lerp_to_gamma(Color32::WHITE, 0.65);
            p.line_segment([tail, head], Stroke::new(0.6 + near * 2.4, color.gamma_multiply(near)));
        }
    }

    fn aurora(&self, p: &Painter, r: Rect, m: &Meter) {
        for k in 0..5 {
            let band = m.bars[k * 3 + 1] * 0.6 + m.bars[k * 3 + 2] * 0.4;
            let k = k as f32;
            let color = hue(0.36 + k * 0.10 + (self.time * 0.05).sin() * 0.05, 1.0, 0.18 + band * 0.42);
            let mut mesh = Mesh::default();
            for i in 0..=90 {
                let x = i as f32 / 90.0;
                let slow = self.time * (0.22 + k * 0.05);
                let bend = (x * (3.0 + k) + slow).sin() * 0.09 + (x * 7.0 - slow * 1.4 + k).sin() * 0.05;
                let y = r.top() + r.height() * (0.66 - k * 0.07 + bend * (0.6 + band));
                let high = r.height() * (0.10 + band * 0.42) * (0.75 + 0.25 * (x * 23.0 + self.time).sin());
                let x = r.left() + x * r.width();
                mesh.colored_vertex(pos2(x, y - high), Color32::TRANSPARENT);
                mesh.colored_vertex(pos2(x, y), color);
                mesh.colored_vertex(pos2(x, y + high * 0.22 + 6.0), Color32::TRANSPARENT);
                if i > 0 {
                    let b = i * 3;
                    for (a, c, d) in [(b - 3, b - 2, b), (b - 2, b, b + 1), (b - 2, b - 1, b + 1), (b - 1, b + 1, b + 2)] {
                        mesh.add_triangle(a, c, d);
                    }
                }
            }
            p.add(mesh);
        }
    }

    fn fountain(&mut self, p: &Painter, r: Rect, m: &Meter, dt: f32) {
        for band in 0..BANDS {
            let want = (m.bars[band] - 0.35).max(0.0) * dt * 90.0;
            let count = want as usize + usize::from(self.random() < want.fract());
            for _ in 0..count {
                if self.sparks.len() > 1400 {
                    break;
                }
                let t = (band as f32 + self.random()) / BANDS as f32;
                let up = r.height() * (0.55 + m.bars[band] * 0.75) * (0.7 + self.random() * 0.4);
                let side = (self.random() - 0.5) * r.width() * 0.10;
                self.sparks.push(Spark {
                    at: pos2(t, 0.0),
                    speed: vec2(side, up),
                    life: 1.0,
                    hue: 0.95 + t * 0.6,
                });
            }
        }
        let fall = r.height() * 0.75;
        self.sparks.retain_mut(|s| {
            s.at.x += s.speed.x * dt / r.width();
            s.at.y += s.speed.y * dt;
            s.speed.y -= fall * dt;
            s.life -= dt * 0.45;
            s.life > 0.0 && s.at.y > -10.0
        });
        for s in &self.sparks {
            let at = pos2(r.left() + s.at.x * r.width(), r.bottom() - s.at.y);
            let tail = at + vec2(-s.speed.x, s.speed.y) * 0.035;
            let color = hue(s.hue + self.time * 0.02, 1.0, s.life);
            p.line_segment([tail, at], Stroke::new(2.2, color));
            p.circle_filled(at, 1.8, Color32::WHITE.gamma_multiply(s.life));
        }
    }

    fn mountains(&self, p: &Painter, r: Rect) {
        let rows = 34;
        for k in (0..rows).rev() {
            let near = 1.0 - k as f32 / rows as f32;
            let bars = self.past.get(k).copied().unwrap_or_default();
            let y = r.top() + r.height() * (0.24 + 0.70 * near.powf(1.6));
            let half = r.width() * (0.22 + 0.34 * near);
            let high = r.height() * 0.30 * (0.35 + near * 0.65);
            let points: Vec<Pos2> = (0..=80)
                .map(|i| {
                    let x = i as f32 / 40.0 - 1.0;
                    let v = level(&bars, x.abs()) * (1.0 - x.abs().powi(3));
                    pos2(r.center().x + x * half, y - v.powf(1.4) * high)
                })
                .collect();
            // передняя гряда закрывает заднюю
            let mut fill = Mesh::default();
            let ground = Color32::from_rgb(5, 6, 12);
            for (i, at) in points.iter().enumerate() {
                fill.colored_vertex(*at, ground);
                fill.colored_vertex(pos2(at.x, y + r.height() * 0.05), ground);
                if i > 0 {
                    let b = i as u32 * 2;
                    fill.add_triangle(b - 2, b - 1, b);
                    fill.add_triangle(b - 1, b, b + 1);
                }
            }
            p.add(fill);
            let color = hue(0.52 + (1.0 - near) * 0.35 + self.time * 0.02, 1.0, 0.25 + near * 0.75);
            p.line(points, Stroke::new(1.0 + near, color));
        }
    }
}

/// Плавное значение между полосами спектра, `t` от 0 до 1.
fn level(bars: &[f32; BANDS], t: f32) -> f32 {
    let x = t.clamp(0.0, 1.0) * (BANDS - 1) as f32;
    let i = (x as usize).min(BANDS - 2);
    let f = x - i as f32;
    let f = f * f * (3.0 - 2.0 * f);
    bars[i] * (1.0 - f) + bars[i + 1] * f
}

/// То же, но без острых углов: среднее с соседями.
fn smooth(bars: &[f32; BANDS], t: f32) -> f32 {
    [-0.08, -0.04, 0.0, 0.04, 0.08].iter().map(|d| level(bars, t + d)).sum::<f32>() / 5.0
}

fn column(p: &Painter, x: f32, w: f32, y0: f32, y1: f32, near: Color32, far: Color32) {
    let mut mesh = Mesh::default();
    for (at, color) in [(pos2(x, y0), near), (pos2(x + w, y0), near), (pos2(x + w, y1), far), (pos2(x, y1), far)] {
        mesh.colored_vertex(at, color);
    }
    mesh.add_triangle(0, 1, 2);
    mesh.add_triangle(0, 2, 3);
    p.add(mesh);
}

/// Наибольшая высота кадра, с которой справится этот Mac.
pub fn best_height() -> usize {
    static BEST: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
    *BEST.get_or_init(|| {
        let out = std::process::Command::new("/usr/sbin/sysctl")
            .args(["-n", "machdep.cpu.brand_string"])
            .output();
        let name = out.map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned());
        height_for(&name.unwrap_or_default())
    })
}

fn height_for(chip: &str) -> usize {
    match chip.strip_prefix("Apple M").map(|rest| rest.split(' ').collect::<Vec<_>>()) {
        // первый M1 без приставки
        Some(parts) if parts == ["1"] => 1440,
        Some(_) => 2160,
        None => 1080,
    }
}

/// Зацикленное видео Ambient mode.
#[derive(Default)]
pub struct Scene {
    path: PathBuf,
    /// Размер, под который готовятся кадры.
    size: (f32, usize),
    info: Option<VideoInfo>,
    probing: Option<Receiver<Option<VideoInfo>>>,
    frames: Option<Frames>,
    picture: Option<TextureHandle>,
    clock: f64,
    since: f32,
    pub failed: bool,
}

impl Scene {
    /// Освобождает декодер, когда на сцену никто не смотрит.
    pub fn rest(&mut self) {
        *self = Scene::default();
    }

    /// Рисует кадр на всю область, лишнее по краям обрезается.
    pub fn paint(&mut self, ui: &Ui, rect: Rect, path: &Path, height: usize, dim: f32, dt: f32) {
        if self.path != path {
            let picture = self.picture.take(); // старый кадр остаётся, пока грузится новый
            *self = Scene { path: path.into(), picture, ..Default::default() };
            let (send, receive) = channel();
            let (path, ctx) = (path.to_path_buf(), ui.ctx().clone());
            std::thread::spawn(move || {
                let _ = send.send(probe(&path).ok().and_then(|i| i.video));
                ctx.request_repaint();
            });
            self.probing = Some(receive);
        }
        if let Some(info) = self.probing.as_ref().and_then(|r| r.try_recv().ok()) {
            self.probing = None;
            self.failed = info.is_none();
            self.info = info.map(|i| VideoInfo { looped: true, ..i });
        }
        if let Some(info) = &self.info {
            // кадр не больше окна и не больше выбранного качества
            let aspect = info.width as f32 / info.height as f32;
            let wide = rect.width().max(rect.height() * aspect) * ui.ctx().pixels_per_point();
            let wide = wide.min(height as f32 * aspect);
            self.since += dt;
            let other = self.size.1 != height || (wide / self.size.0.max(1.0) - 1.0).abs() > 0.15;
            if self.frames.is_none() || (other && self.since > 0.6) {
                self.since = 0.0;
                self.size = (wide, height);
                self.clock = 0.0;
                self.frames = Frames::start(&self.path, &info.fitted(wide), 0.0).ok();
                self.failed = self.frames.is_none();
            }
        }
        if let Some(frames) = &mut self.frames {
            if let Some(frame) = frames.take(self.clock) {
                match &mut self.picture {
                    Some(t) => t.set(frame.image, TextureOptions::LINEAR),
                    None => {
                        let t = ui.ctx().load_texture("ambient", frame.image, TextureOptions::LINEAR);
                        self.picture = Some(t);
                    }
                }
            }
            // часы ждут, пока декодер не выдаст следующий кадр
            if frames.next_in(self.clock) > 0.0 || !frames.is_waiting() {
                self.clock += f64::from(dt);
            }
        }
        ui.painter().rect_filled(rect, 0.0, Color32::BLACK);
        if let Some(t) = &self.picture {
            let [w, h] = t.resolution();
            let scale = (rect.width() / w as f32).max(rect.height() / h as f32);
            let part = rect.size() / (vec2(w as f32, h as f32) * scale);
            let uv = Rect::from_center_size(pos2(0.5, 0.5), part);
            let light = Color32::from_gray((255.0 * (1.0 - dim)) as u8);
            ui.painter().image(t.id(), rect, uv, light);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quality_follows_the_chip() {
        assert_eq!(height_for("Apple M4"), 2160);
        assert_eq!(height_for("Apple M2 Pro"), 2160);
        assert_eq!(height_for("Apple M10"), 2160);
        assert_eq!(height_for("Apple M1"), 1440);
        assert_eq!(height_for("Intel(R) Core(TM) i5"), 1080);
    }

    #[test]
    fn levels_pass_through_bands() {
        let mut bars = [0.0; BANDS];
        bars[0] = 1.0;
        bars[BANDS - 1] = 0.5;
        assert_eq!((level(&bars, 0.0), level(&bars, 1.0)), (1.0, 0.5));
        assert!(level(&bars, 0.5) < 0.01);
    }
}
