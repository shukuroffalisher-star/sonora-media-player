//! Десятиполосный эквалайзер с предусилением.

use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

pub const BANDS: [f32; 10] = [
    31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];
/// Наибольший подъём и спад, дБ.
pub const RANGE: f32 = 12.0;
const Q: f32 = 1.41;

pub const PRESETS: [(&str, [f32; 10]); 10] = [
    ("Ровный", [0.0; 10]),
    ("Рок", [5.0, 4.0, 3.0, 1.0, -1.0, -1.0, 1.0, 3.0, 4.0, 5.0]),
    ("Поп", [-1.0, 0.0, 2.0, 3.0, 4.0, 3.0, 1.0, 0.0, -1.0, -1.0]),
    ("Джаз", [3.0, 2.0, 1.0, 2.0, -1.0, -1.0, 0.0, 1.0, 2.0, 3.0]),
    ("Классика", [4.0, 3.0, 2.0, 1.0, 0.0, 0.0, 0.0, 2.0, 3.0, 4.0]),
    ("Электроника", [5.0, 5.0, 2.0, 0.0, -2.0, 1.0, 0.0, 2.0, 4.0, 5.0]),
    ("Хип-хоп", [6.0, 5.0, 2.0, 3.0, -1.0, -1.0, 1.0, 0.0, 2.0, 3.0]),
    ("Голос", [-4.0, -3.0, -1.0, 1.0, 3.0, 4.0, 4.0, 3.0, 1.0, -1.0]),
    ("Больше баса", [7.0, 6.0, 5.0, 3.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
    ("Больше верхов", [0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 3.0, 5.0, 6.0, 7.0]),
];

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub on: bool,
    pub pre: f32,
    pub bands: [f32; 10],
}

impl Settings {
    pub fn preset(&self) -> Option<&'static str> {
        PRESETS.iter().find(|p| p.1 == self.bands).map(|p| p.0)
    }

    /// Предусиление и полосы одним списком; выключенный эквалайзер ровный.
    fn gains(&self) -> [f32; 11] {
        let mut g = [0.0; 11];
        if self.on {
            g[0] = self.pre;
            g[1..].copy_from_slice(&self.bands);
        }
        g
    }
}

/// Настройки, общие для окна и звукового потока.
#[derive(Default)]
pub struct Shared {
    settings: Mutex<Settings>,
    version: AtomicU32,
    /// Поправка громкости трека, дБ.
    level: AtomicU32,
    balance: AtomicU32,
    mono: std::sync::atomic::AtomicBool,
}

impl Shared {
    pub fn set_output(&self, balance: f32, mono: bool) {
        self.balance.store(balance.to_bits(), Relaxed);
        self.mono.store(mono, Relaxed);
    }

    pub fn mono(&self) -> bool {
        self.mono.load(Relaxed)
    }

    /// Громкость канала: баланс приглушает противоположную сторону.
    pub fn side(&self, channel: usize, channels: usize) -> f32 {
        let balance = f32::from_bits(self.balance.load(Relaxed));
        match (channels, channel) {
            (2.., 0) => (1.0 - balance).min(1.0),
            (2.., 1) => (1.0 + balance).min(1.0),
            _ => 1.0,
        }
    }

    pub fn set_level(&self, db: f32) {
        self.level.store(db.to_bits(), Relaxed);
        self.version.fetch_add(1, Relaxed);
    }

    pub fn set(&self, settings: Settings) {
        *self.settings.lock().unwrap() = settings;
        self.version.fetch_add(1, Relaxed);
    }
}

#[derive(Clone, Copy, Default)]
struct Biquad {
    b: [f32; 3],
    a: [f32; 2],
}

impl Biquad {
    /// Колокол из «Audio EQ Cookbook».
    fn peak(freq: f32, gain: f32, rate: f32) -> Self {
        if freq > rate * 0.45 {
            return Biquad { b: [1.0, 0.0, 0.0], a: [0.0; 2] };
        }
        let amp = 10f32.powf(gain / 40.0);
        let (sin, cos) = (std::f32::consts::TAU * freq / rate).sin_cos();
        let alpha = sin / (2.0 * Q);
        let a0 = 1.0 + alpha / amp;
        Biquad {
            b: [
                (1.0 + alpha * amp) / a0,
                -2.0 * cos / a0,
                (1.0 - alpha * amp) / a0,
            ],
            a: [-2.0 * cos / a0, (1.0 - alpha / amp) / a0],
        }
    }

    fn run(&self, z: &mut [f32; 2], x: f32) -> f32 {
        let y = self.b[0] * x + z[0];
        z[0] = self.b[1] * x - self.a[0] * y + z[1];
        z[1] = self.b[2] * x - self.a[1] * y;
        y
    }
}

/// Обработка звука. Ползунки доезжают плавно, чтобы не было щелчков.
#[derive(Default)]
pub struct Filter {
    seen: Option<u32>,
    target: [f32; 11],
    now: [f32; 11],
    rate: u32,
    filters: [Biquad; 10],
    volume: f32,
    memory: Vec<[[f32; 2]; 10]>,
    until_step: u32,
}

impl Filter {
    /// Вызывается в начале каждого кадра, то есть раз на все каналы.
    pub fn frame(&mut self, shared: &Shared, rate: u32, channels: usize) {
        if self.until_step > 0 && self.rate == rate && self.memory.len() == channels {
            self.until_step -= 1;
            return;
        }
        self.until_step = 63;
        let version = shared.version.load(Relaxed);
        if self.seen != Some(version) {
            // звуковой поток не ждёт окно: не вышло сейчас, выйдет через миг
            if let Ok(s) = shared.settings.try_lock() {
                self.target = s.gains();
                self.target[0] += f32::from_bits(shared.level.load(Relaxed));
                if self.seen.is_none() {
                    self.now = self.target;
                    self.rate = 0;
                }
                self.seen = Some(version);
            }
        }
        let fresh = self.rate != rate || self.memory.len() != channels;
        if fresh {
            self.rate = rate;
            self.memory = vec![[[0.0; 2]; 10]; channels];
        }
        if fresh || self.now != self.target {
            for (now, target) in self.now.iter_mut().zip(self.target) {
                *now += (target - *now) * 0.12;
                if (target - *now).abs() < 0.02 {
                    *now = target;
                }
            }
            self.volume = 10f32.powf(self.now[0] / 20.0);
            for (i, f) in self.filters.iter_mut().enumerate() {
                *f = Biquad::peak(BANDS[i], self.now[i + 1], rate as f32);
            }
        }
    }

    pub fn run(&mut self, channel: usize, x: f32) -> f32 {
        if self.now == [0.0; 11] {
            return x; // ровный эквалайзер звук не трогает
        }
        let mut y = x * self.volume;
        for ((f, z), gain) in self
            .filters
            .iter()
            .zip(&mut self.memory[channel])
            .zip(&self.now[1..])
        {
            if *gain != 0.0 {
                y = f.run(z, y);
            }
        }
        // громкие места мягко прижимаем, чтобы не хрипело
        const KNEE: f32 = 0.85;
        if y.abs() > KNEE {
            let over = (y.abs() - KNEE) / (1.0 - KNEE);
            y = y.signum() * (KNEE + (1.0 - KNEE) * over.tanh());
        }
        y
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn balance_quiets_the_other_side() {
        let s = Shared::default();
        assert_eq!((s.side(0, 2), s.side(1, 2)), (1.0, 1.0));
        s.set_output(0.25, true);
        assert_eq!((s.side(0, 2), s.side(1, 2), s.side(0, 1)), (0.75, 1.0, 1.0));
        assert!(s.mono());
    }

    /// Во сколько раз, в дБ, меняется синус заданной частоты.
    fn gain(s: Settings, freq: f32) -> f32 {
        let shared = Shared::default();
        shared.set(s);
        let mut f = Filter::default();
        let (mut before, mut after) = (0.0, 0.0);
        for i in 0..48000 {
            let x = (std::f32::consts::TAU * freq * i as f32 / 48000.0).sin() * 0.1;
            f.frame(&shared, 48000, 1);
            let y = f.run(0, x);
            if i > 24000 {
                before += x * x;
                after += y * y;
            }
        }
        10.0 * (after / before as f32).log10()
    }

    #[test]
    fn bands_change_only_their_sound() {
        let mut s = Settings { on: true, ..Default::default() };
        s.bands[5] = 6.0;
        assert!((gain(s, 1000.0) - 6.0).abs() < 0.2);
        assert!(gain(s, 62.0).abs() < 0.3);
        s.pre = -6.0;
        assert!(gain(s, 1000.0).abs() < 0.2);
        s.on = false;
        assert_eq!(gain(s, 1000.0), 0.0);
    }

    #[test]
    fn never_clips() {
        let shared = Shared::default();
        shared.set(Settings { on: true, pre: 12.0, bands: [12.0; 10] });
        let mut f = Filter::default();
        for i in 0..20000 {
            f.frame(&shared, 44100, 2);
            let x = if i / 50 % 2 == 0 { 1.0 } else { -1.0 };
            assert!(f.run(0, x).abs() <= 1.0 && f.run(1, -x).abs() <= 1.0);
        }
    }
}
