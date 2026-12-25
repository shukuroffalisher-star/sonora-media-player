//! Анализатор спектра: слушает звук по пути к колонкам и раскладывает
//! его на полосы частот.

use crate::eq;
use crate::ffmpeg::Clock;
use rodio::source::SeekError;
use rodio::{ChannelCount, Sample, SampleRate, Source};
use std::f32::consts::PI;
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering::Relaxed};
use std::time::Duration;

const SIZE: usize = 2048;
pub const BANDS: usize = 19;

/// Последние сэмплы. Без блокировок, чтобы не задерживать поток звука.
pub struct Tap {
    ring: Vec<AtomicU32>,
    head: AtomicUsize,
    rate: AtomicU32,
}

impl Tap {
    pub fn new() -> Arc<Self> {
        Arc::new(Tap {
            ring: (0..SIZE).map(|_| AtomicU32::new(0)).collect(),
            head: AtomicUsize::new(0),
            rate: AtomicU32::new(44100),
        })
    }

    fn push(&self, sample: f32) {
        let i = self.head.fetch_add(1, Relaxed);
        self.ring[i % SIZE].store(sample.to_bits(), Relaxed);
    }

    /// Уровни полос от 0 до 1, от низких частот к высоким.
    pub fn bands(&self) -> [f32; BANDS] {
        analyze(&self.samples(), self.rate.load(Relaxed) as f32)
    }

    /// Последние мгновения звука как есть.
    pub fn samples(&self) -> Vec<f32> {
        let head = self.head.load(Relaxed);
        (0..SIZE)
            .map(|i| f32::from_bits(self.ring[(head + i) % SIZE].load(Relaxed)))
            .collect()
    }
}

fn analyze(samples: &[f32], rate: f32) -> [f32; BANDS] {
    let n = samples.len();
    let mut re: Vec<f32> = samples
        .iter()
        .enumerate()
        .map(|(i, s)| s * (0.5 - 0.5 * (2.0 * PI * i as f32 / n as f32).cos()))
        .collect();
    let mut im = vec![0.0; n];
    fft(&mut re, &mut im);

    let (low, high) = (50.0f32, 16000.0f32.min(rate * 0.45));
    let edge = |b: usize| low * (high / low).powf(b as f32 / BANDS as f32) * n as f32 / rate;
    std::array::from_fn(|b| {
        let from = (edge(b) as usize).max(1);
        let to = (edge(b + 1) as usize).clamp(from + 1, n / 2);
        let peak = (from..to)
            .map(|k| re[k].hypot(im[k]))
            .fold(0.0f32, f32::max)
            * 4.0
            / n as f32;
        // высокие частоты в музыке тише, поэтому немного поднимаем их
        let db = 20.0 * peak.max(1e-6).log10() + b as f32 * 0.9;
        ((db + 58.0) / 55.0).clamp(0.0, 1.0)
    })
}

/// Быстрое преобразование Фурье на месте; длина — степень двойки.
fn fft(re: &mut [f32], im: &mut [f32]) {
    let n = re.len();
    let shift = usize::BITS - n.trailing_zeros();
    for i in 0..n {
        let j = i.reverse_bits() >> shift;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let mut len = 2;
    while len <= n {
        for k in 0..len / 2 {
            let (s, c) = (-2.0 * PI * k as f32 / len as f32).sin_cos();
            for a in (k..n).step_by(len) {
                let b = a + len / 2;
                let (x, y) = (re[b] * c - im[b] * s, re[b] * s + im[b] * c);
                (re[b], im[b]) = (re[a] - x, im[a] - y);
                re[a] += x;
                im[a] += y;
            }
        }
        len *= 2;
    }
}

/// Следующий трек, который начнётся встык с текущим.
#[derive(Default)]
pub struct Chain {
    next: Mutex<Option<Box<dyn Source + Send>>>,
    switched: AtomicU32,
}

impl Chain {
    pub fn set(&self, next: Option<Box<dyn Source + Send>>) {
        *self.next.lock().unwrap() = next;
    }
    /// Сколько раз трек сменился сам.
    pub fn switched(&self) -> u32 {
        self.switched.load(Relaxed)
    }
}

/// Пропускает звук без изменений, отдаёт копию анализатору и считает время.
pub struct Tapped {
    inner: Box<dyn Source + Send>,
    tap: Arc<Tap>,
    chain: Arc<Chain>,
    /// Часы ведём сами, если их не ведёт источник.
    clock: Option<Arc<Clock>>,
    equalizer: Arc<eq::Shared>,
    filter: eq::Filter,
    sum: f32,
    left: u16,
    channels: u16,
    /// Второй канал в режиме моно: равен уже отданному первому.
    twin: Option<f32>,
}

impl Tapped {
    pub fn new(
        inner: Box<dyn Source + Send>,
        tap: Arc<Tap>,
        chain: Arc<Chain>,
        clock: Option<Arc<Clock>>,
        equalizer: Arc<eq::Shared>,
    ) -> Self {
        Tapped {
            inner,
            tap,
            chain,
            clock,
            equalizer,
            filter: eq::Filter::default(),
            sum: 0.0,
            left: 0,
            channels: 1,
            twin: None,
        }
    }

    fn switch(&mut self) -> Option<Sample> {
        self.inner = self.chain.next.lock().unwrap().take()?;
        if let Some(clock) = &self.clock {
            clock.set(0.0);
        }
        self.chain.switched.fetch_add(1, Relaxed);
        (self.sum, self.left) = (0.0, 0);
        self.inner.next()
    }
}

impl Iterator for Tapped {
    type Item = Sample;

    fn next(&mut self) -> Option<Sample> {
        let mut sample = match self.twin.take().or_else(|| self.inner.next()) {
            Some(sample) => sample,
            None => self.switch()?,
        };
        if self.left == 0 {
            self.channels = self.inner.channels().get();
            self.left = self.channels;
            let rate = self.inner.sample_rate().get();
            self.tap.rate.store(rate, Relaxed);
            if let Some(clock) = &self.clock {
                clock.set_rate(rate);
            }
            self.filter
                .frame(&self.equalizer, rate, usize::from(self.channels));
            if self.channels == 2 && self.equalizer.mono() {
                sample = (sample + self.inner.next().unwrap_or(sample)) / 2.0;
                self.twin = Some(sample);
            }
        }
        let channel = usize::from(self.channels - self.left);
        let side = self.equalizer.side(channel, usize::from(self.channels));
        let sample = self.filter.run(channel, sample) * side;
        self.sum += sample;
        self.left -= 1;
        if self.left == 0 {
            self.tap.push(self.sum / f32::from(self.channels));
            self.sum = 0.0;
            if let Some(clock) = &self.clock {
                clock.tick();
            }
        }
        Some(sample)
    }

    fn size_hint(&self) -> (usize, Option<usize>) {
        (self.inner.size_hint().0, None)
    }
}

impl Source for Tapped {
    fn current_span_len(&self) -> Option<usize> {
        self.inner.current_span_len()
    }
    fn channels(&self) -> ChannelCount {
        self.inner.channels()
    }
    fn sample_rate(&self) -> SampleRate {
        self.inner.sample_rate()
    }
    fn total_duration(&self) -> Option<Duration> {
        None
    }
    fn try_seek(&mut self, pos: Duration) -> Result<(), SeekError> {
        self.twin = None;
        self.inner.try_seek(pos)?;
        if let Some(clock) = &self.clock {
            clock.set(pos.as_secs_f64());
        }
        Ok(())
    }
}

/// Столбики на экране: взлетают сразу, опадают плавно, пики держатся дольше.
#[derive(Default)]
pub struct Meter {
    pub bars: [f32; BANDS],
    pub peaks: [f32; BANDS],
    speed: [f32; BANDS],
}

impl Meter {
    pub fn update(&mut self, levels: [f32; BANDS], dt: f32) {
        for (i, level) in levels.into_iter().enumerate() {
            self.bars[i] = level.max(self.bars[i] - 1.9 * dt);
            if self.bars[i] >= self.peaks[i] {
                self.peaks[i] = self.bars[i];
                self.speed[i] = 0.0;
            } else {
                self.speed[i] += 1.1 * dt;
                self.peaks[i] = (self.peaks[i] - self.speed[i] * dt).max(self.bars[i]);
            }
        }
    }

    pub fn is_still(&self) -> bool {
        self.peaks.iter().all(|&p| p <= 0.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn loudest(hz: f32) -> usize {
        let samples: Vec<f32> = (0..SIZE)
            .map(|i| 0.5 * (2.0 * PI * hz * i as f32 / 44100.0).sin())
            .collect();
        let bands = analyze(&samples, 44100.0);
        (0..BANDS)
            .max_by(|&a, &b| bands[a].total_cmp(&bands[b]))
            .unwrap()
    }

    #[test]
    fn tone_lands_in_its_band() {
        // границы полос: 50 Гц * 320^(b/19)
        for hz in [440.0f32, 1000.0, 8000.0] {
            let band = ((hz / 50.0).ln() / 320f32.ln() * BANDS as f32) as usize;
            assert_eq!(loudest(hz), band, "{hz} Гц");
        }
        assert_eq!(analyze(&[0.0; SIZE], 44100.0), [0.0; BANDS]);
    }

    #[test]
    fn next_track_starts_without_gap() {
        use rodio::buffer::SamplesBuffer;
        let track = |v: f32, n: usize| -> Box<dyn Source + Send> {
            Box::new(SamplesBuffer::new(
                ChannelCount::new(2).unwrap(),
                SampleRate::new(1000).unwrap(),
                vec![v; n],
            ))
        };
        let (chain, clock) = (Arc::new(Chain::default()), Arc::new(Clock::default()));
        chain.set(Some(track(0.5, 40)));
        let mut t = Tapped::new(track(0.1, 20), Tap::new(), chain.clone(), Some(clock.clone()), Arc::default());
        let first: Vec<f32> = t.by_ref().take(20).collect();
        assert_eq!((first, chain.switched()), (vec![0.1; 20], 0));
        assert_eq!(clock.seconds(), 0.01);
        // сразу следующий трек, ни одного лишнего сэмпла тишины
        assert_eq!(t.by_ref().take(4).collect::<Vec<_>>(), vec![0.5; 4]);
        assert_eq!((chain.switched(), clock.seconds()), (1, 0.002));
        assert_eq!(t.count(), 36);
    }

    #[test]
    fn meter_falls_to_zero() {
        let mut m = Meter::default();
        m.update([1.0; BANDS], 0.03);
        m.update([0.0; BANDS], 0.03);
        assert!(m.bars[0] < 1.0 && m.peaks[0] > m.bars[0]);
        for _ in 0..200 {
            m.update([0.0; BANDS], 0.03);
        }
        assert!(m.is_still());
    }
}
