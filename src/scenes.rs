//! Сцены Ambient mode. Видео не лежат в приложении: человек выбирает сцену,
//! и она скачивается со страницы проекта на GitHub.

use crate::update::{Updater, fetch};
use crate::visual::best_height;
use eframe::egui::{ColorImage, Context, TextureHandle, TextureOptions};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::mpsc::{Receiver, Sender, channel};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct File {
    pub name: String,
    /// Высота кадра; у звука ноль.
    #[serde(default)]
    pub height: usize,
    pub size: u64,
    pub sha256: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Scene {
    pub id: String,
    pub title: String,
    /// Автор и лицензия.
    #[serde(default)]
    pub credit: String,
    pub videos: Vec<File>,
    #[serde(default)]
    pub sound: Option<File>,
    #[serde(default)]
    pub preview: Option<File>,
}

enum News {
    List(Result<Vec<Scene>, String>),
    Preview(String, ColorImage),
    Part(f32),
    Done(String, Result<(), String>),
}

pub struct Store {
    pub list: Vec<Scene>,
    pub previews: HashMap<String, TextureHandle>,
    /// Что скачивается и какая часть готова.
    pub loading: Option<(String, f32)>,
    pub error: Option<String>,
    pub asking: bool,
    asked: bool,
    cancel: Arc<AtomicBool>,
    send: Sender<News>,
    receive: Receiver<News>,
}

fn folder() -> Option<PathBuf> {
    Some(dirs::data_dir()?.join("Sonora").join("Ambient"))
}

fn base() -> Option<String> {
    // для проверки сцен до публикации
    if let Ok(url) = std::env::var("SONORA_SCENES") {
        return Some(url);
    }
    Some(format!("{}/releases/download/ambient", Updater::home()?.trim_end_matches('/')))
}

/// Имя пришло из интернета, поэтому только простые буквы: никаких путей.
fn safe(name: &str) -> bool {
    let plain = |c: char| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.');
    !name.is_empty() && !name.starts_with('.') && name.chars().all(plain)
}

fn parse(text: &[u8]) -> Result<Vec<Scene>, String> {
    let list: Vec<Scene> = serde_json::from_slice(text).map_err(|_| "непонятный список сцен")?;
    let good = |s: &Scene| {
        let mut files = s.videos.iter().chain(&s.sound).chain(&s.preview);
        !s.videos.is_empty() && files.all(|f| safe(&f.name))
    };
    Ok(list.into_iter().filter(good).collect())
}

/// Самое маленькое видео, которого хватает, иначе самое большое.
pub fn choose(videos: &[File], height: usize) -> Option<&File> {
    let enough = videos.iter().filter(|f| f.height >= height).min_by_key(|f| f.height);
    enough.or_else(|| videos.iter().max_by_key(|f| f.height))
}

impl Scene {
    /// Скачанное видео, лучшее из тех, что есть на диске.
    pub fn file(&self) -> Option<PathBuf> {
        let folder = folder()?;
        let mut have: Vec<&File> = self.videos.iter().collect();
        have.sort_by_key(|f| std::cmp::Reverse(f.height));
        have.iter().map(|f| folder.join(&f.name)).find(|p| p.is_file())
    }

    pub fn sound_file(&self) -> Option<PathBuf> {
        let file = folder()?.join(&self.sound.as_ref()?.name);
        file.is_file().then_some(file)
    }

    /// Что скачать для этого качества; `None`, когда всё уже есть.
    pub fn wanted(&self, quality: usize) -> Option<&File> {
        let height = if quality == 0 { best_height() } else { quality };
        let file = choose(&self.videos, height)?;
        (!folder()?.join(&file.name).is_file()).then_some(file)
    }
}

impl Store {
    pub fn new() -> Self {
        let (send, receive) = channel();
        let saved = folder().and_then(|f| std::fs::read(f.join("scenes.json")).ok());
        Store {
            list: saved.and_then(|s| parse(&s).ok()).unwrap_or_default(),
            previews: HashMap::new(),
            loading: None,
            error: None,
            asking: false,
            asked: false,
            cancel: Arc::default(),
            send,
            receive,
        }
    }

    pub fn get(&self, id: &str) -> Option<&Scene> {
        self.list.iter().find(|s| s.id == id)
    }

    /// Спрашивает свежий список, один раз за запуск или по просьбе.
    pub fn refresh(&mut self, ctx: &Context, again: bool) {
        if self.asking || (self.asked && !again) {
            return;
        }
        self.asked = true;
        let Some(folder) = folder() else { return };
        let base = base();
        (self.asking, self.error) = (true, None);
        let (send, ctx) = (self.send.clone(), ctx.clone());
        std::thread::spawn(move || {
            let tell = |n| {
                let _ = send.send(n);
                ctx.request_repaint();
            };
            let _ = std::fs::create_dir_all(&folder);
            let fresh = match &base {
                Some(base) => download_list(base, &folder),
                None => Err("страница со сценами ещё не открыта".into()),
            };
            let base = base.unwrap_or_default();
            let saved = || std::fs::read(folder.join("scenes.json")).ok().and_then(|s| parse(&s).ok());
            let list = fresh.as_ref().ok().cloned().or_else(saved).unwrap_or_default();
            tell(News::List(fresh));
            for scene in list {
                let Some(file) = &scene.preview else { continue };
                let path = folder.join(&file.name);
                if !path.is_file() && load(&base, &folder, file, |_| {}, &AtomicBool::new(false)).is_err() {
                    continue;
                }
                if let Some(image) = crate::ffmpeg::picture(&path) {
                    tell(News::Preview(scene.id.clone(), image));
                }
            }
        });
    }

    /// Скачивает сцену вместе с её звуком.
    pub fn download(&mut self, id: &str, quality: usize, ctx: &Context) {
        if self.loading.is_some() {
            return;
        }
        let Some((base, folder)) = base().zip(folder()) else { return };
        let Some(scene) = self.get(id).cloned() else { return };
        let Some(video) = scene.wanted(quality).cloned() else { return };
        self.error = None;
        self.loading = Some((id.to_owned(), 0.0));
        self.cancel = Arc::default();
        let (send, ctx, cancel) = (self.send.clone(), ctx.clone(), self.cancel.clone());
        std::thread::spawn(move || {
            let tell = |n| {
                let _ = send.send(n);
                ctx.request_repaint();
            };
            let _ = std::fs::create_dir_all(&folder);
            // звук маленький и необязательный, поэтому он первым и без ошибок
            if let Some(sound) = scene.sound.as_ref().filter(|f| !folder.join(&f.name).is_file()) {
                let _ = load(&base, &folder, sound, |_| {}, &cancel);
            }
            let result = load(&base, &folder, &video, |part| tell(News::Part(part)), &cancel);
            if result.is_ok() {
                // то же видео в другом качестве больше не нужно
                for other in scene.videos.iter().filter(|f| f.name != video.name) {
                    let _ = std::fs::remove_file(folder.join(&other.name));
                }
            }
            tell(News::Done(scene.id, result));
        });
    }

    pub fn cancel(&self) {
        self.cancel.store(true, Relaxed);
    }

    /// Удаляет скачанные файлы сцены. Её можно скачать снова.
    pub fn remove(&mut self, id: &str) {
        let Some((scene, folder)) = self.get(id).zip(folder()) else { return };
        for file in scene.videos.iter().chain(&scene.sound) {
            let _ = std::fs::remove_file(folder.join(&file.name));
        }
    }

    /// Возвращает сцену, которая только что скачалась.
    pub fn poll(&mut self, ctx: &Context) -> Option<String> {
        let mut ready = None;
        while let Ok(news) = self.receive.try_recv() {
            match news {
                News::List(list) => {
                    self.asking = false;
                    match list {
                        Ok(list) => self.list = list,
                        Err(e) => self.error = Some(e),
                    }
                }
                News::Preview(id, image) => {
                    let texture = ctx.load_texture(format!("scene-{id}"), image, TextureOptions::LINEAR);
                    self.previews.insert(id, texture);
                }
                News::Part(part) => {
                    if let Some(l) = &mut self.loading {
                        l.1 = part;
                    }
                }
                News::Done(id, result) => {
                    self.loading = None;
                    match result {
                        Ok(()) => ready = Some(id),
                        Err(_) if self.cancel.load(Relaxed) => {}
                        Err(e) => self.error = Some(e),
                    }
                }
            }
        }
        ready
    }
}

fn download_list(base: &str, folder: &Path) -> Result<Vec<Scene>, String> {
    let out = std::process::Command::new("/usr/bin/curl")
        .args(["-fsSL", "-m", "20", "-A", "Sonora"])
        .arg(format!("{base}/scenes.json"))
        .output()
        .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err("список сцен не загрузился, проверьте интернет".into());
    }
    let list = parse(&out.stdout)?;
    let _ = std::fs::write(folder.join("scenes.json"), &out.stdout);
    Ok(list)
}

/// Качает в соседний файл и ставит на место только целый.
fn load(base: &str, folder: &Path, file: &File, progress: impl Fn(f32), cancel: &AtomicBool) -> Result<(), String> {
    let part = folder.join(format!("{}.part", file.name));
    let url = format!("{base}/{}", file.name);
    let result = fetch(&url, &part, file.size, &file.sha256, progress, cancel)
        .and_then(|()| std::fs::rename(&part, folder.join(&file.name)).map_err(|e| e.to_string()));
    if result.is_err() {
        let _ = std::fs::remove_file(&part);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file(name: &str, height: usize) -> File {
        File { name: name.into(), height, size: 1, sha256: String::new() }
    }

    #[test]
    fn quality_picks_a_file() {
        let videos = [file("a", 2160), file("b", 1080)];
        assert_eq!(choose(&videos, 720).unwrap().name, "b");
        assert_eq!(choose(&videos, 1440).unwrap().name, "a");
        assert_eq!(choose(&videos, 4320).unwrap().name, "a");
        assert!(choose(&[], 1080).is_none());
    }

    #[test]
    fn list_refuses_paths() {
        let json = |name: &str| {
            format!(r#"[{{"id":"x","title":"Х","videos":[{{"name":"{name}","height":1080,"size":1,"sha256":""}}]}}]"#)
        };
        assert_eq!(parse(json("fire-1080.mp4").as_bytes()).unwrap().len(), 1);
        for bad in ["../x.mp4", "/etc/x", ".hidden", ""] {
            assert!(parse(json(bad).as_bytes()).unwrap().is_empty(), "{bad}");
        }
        assert!(parse(b"<html>").is_err());
    }
}
