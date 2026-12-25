//! Длительность, исполнитель и альбом. Читаются в фоне и запоминаются.

use crate::ffmpeg;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex};

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Meta {
    pub duration: f64,
    pub title: String,
    pub artist: String,
    pub album: String,
}

impl Meta {
    pub fn read(path: &std::path::Path) -> Self {
        match ffmpeg::probe(path) {
            Ok(info) => Meta {
                duration: info.duration,
                title: info.title.unwrap_or_default(),
                artist: info.artist,
                album: info.album,
            },
            Err(_) => Meta::default(),
        }
    }

    pub fn by(&self) -> Option<String> {
        match (self.artist.is_empty(), self.album.is_empty()) {
            (true, true) => None,
            (false, true) => Some(self.artist.clone()),
            (true, false) => Some(self.album.clone()),
            _ => Some(format!("{}, {}", self.artist, self.album)),
        }
    }
}

pub struct Scanner {
    ask: Sender<PathBuf>,
    pub answers: Receiver<(PathBuf, Meta)>,
    /// Сколько файлов ещё читается.
    pub left: usize,
}

impl Scanner {
    pub fn new(ready: impl Fn() + Send + Clone + 'static) -> Self {
        let (ask, questions) = channel::<PathBuf>();
        let (send, answers) = channel();
        let questions = Arc::new(Mutex::new(questions));
        for _ in 0..3 {
            let (questions, send, ready) = (questions.clone(), send.clone(), ready.clone());
            std::thread::spawn(move || {
                loop {
                    let next = questions.lock().unwrap().recv();
                    let Ok(path) = next else { break };
                    let meta = Meta::read(&path);
                    if send.send((path, meta)).is_err() {
                        break;
                    }
                    ready();
                }
            });
        }
        Scanner { ask, answers, left: 0 }
    }

    pub fn ask(&mut self, path: PathBuf) {
        if self.ask.send(path).is_ok() {
            self.left += 1;
        }
    }
}
