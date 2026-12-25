//! Меню вверху экрана и файлы, которые открывают из Finder.

use eframe::egui::Context;
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Mutex, OnceLock};

static FILES: OnceLock<Mutex<Sender<PathBuf>>> = OnceLock::new();
static WAKE: OnceLock<Context> = OnceLock::new();

/// Файлы из Finder. Вызывать до запуска окна: первый файл macOS присылает рано.
pub fn files() -> Receiver<PathBuf> {
    let (send, receive) = channel();
    let _ = FILES.set(Mutex::new(send));
    #[cfg(target_os = "macos")]
    mac::accept_files();
    receive
}

pub struct Menu {
    pub chosen: Receiver<String>,
    #[cfg(target_os = "macos")]
    _menu: muda::Menu,
}

impl Menu {
    pub fn new(ctx: &Context) -> Self {
        let _ = WAKE.set(ctx.clone());
        let (send, chosen) = channel();
        #[cfg(target_os = "macos")]
        {
            let (send, ctx) = (Mutex::new(send), ctx.clone());
            muda::MenuEvent::set_event_handler(Some(std::sync::Arc::new(move |e: muda::MenuEvent| {
                let _ = send.lock().unwrap().send(e.id.0);
                ctx.request_repaint();
            })));
            Menu { chosen, _menu: mac::menu() }
        }
        #[cfg(not(target_os = "macos"))]
        {
            drop(send);
            Menu { chosen }
        }
    }
}

#[cfg(target_os = "macos")]
mod mac {
    use super::{FILES, WAKE};
    use block2::RcBlock;
    use muda::{Menu, MenuItem, PredefinedMenuItem, Submenu};
    use objc2::runtime::{AnyObject, Imp, Sel};
    use objc2::{MainThreadMarker, sel};
    use objc2_app_kit::NSApplication;
    use objc2_foundation::{NSArray, NSNotification, NSNotificationCenter, NSString, NSURL};
    use std::ptr::NonNull;

    pub fn menu() -> Menu {
        let item = |id: &str, text: &str, keys: &str| {
            let keys = (!keys.is_empty()).then(|| keys.parse().expect("клавиши"));
            MenuItem::with_id(id, text, true, keys)
        };
        let group = |title: &str, items: &[(&str, &str, &str)]| {
            let menu = Submenu::new(title, true);
            for (id, text, keys) in items {
                let _ = match *id {
                    "-" => menu.append(&PredefinedMenuItem::separator()),
                    _ => menu.append(&item(id, text, keys)),
                };
            }
            menu
        };
        let app = Submenu::new(crate::windows::NAME, true);
        let _ = app.append_items(&[
            &item("about", "О программе Sonora Media Player", ""),
            &item("settings", "Настройки…", "Cmd+,"),
            &item("update", "Проверить обновления…", ""),
            &PredefinedMenuItem::separator(),
            &PredefinedMenuItem::hide(Some("Скрыть Sonora")),
            &PredefinedMenuItem::hide_others(Some("Скрыть остальные")),
            &PredefinedMenuItem::show_all(Some("Показать все")),
            &PredefinedMenuItem::separator(),
            &PredefinedMenuItem::quit(Some("Завершить Sonora")),
        ]);
        let file = group("Файл", &[
            ("files", "Открыть файлы…", "Cmd+O"),
            ("folder", "Открыть папку…", "Cmd+Shift+O"),
            ("link", "Открыть ссылку…", "Cmd+U"),
            ("-", "", ""),
            ("open-list", "Открыть плейлист…", ""),
            ("save-list", "Сохранить плейлист…", "Cmd+S"),
        ]);
        let play = group("Воспроизведение", &[
            ("toggle", "Играть или пауза", "Cmd+P"),
            ("next", "Следующий", "Cmd+Right"),
            ("previous", "Предыдущий", "Cmd+Left"),
            ("stop", "Стоп", "Cmd+."),
            ("-", "", ""),
            ("faster", "Быстрее", "Cmd+]"),
            ("slower", "Медленнее", "Cmd+["),
            ("normal", "Обычная скорость", "Cmd+0"),
            ("-", "", ""),
            ("shuffle", "Перемешать", ""),
            ("repeat", "Повтор", ""),
            ("mute", "Выключить или включить звук", ""),
        ]);
        let video = group("Видео", &[
            ("full", "На весь экран", "Cmd+Ctrl+F"),
            ("subtitles", "Показать или скрыть субтитры", ""),
            ("subtitle-file", "Загрузить субтитры…", ""),
            ("snapshot", "Снимок кадра", "Cmd+Shift+S"),
        ]);
        let window = group("Окно", &[
            ("playlist", "Плейлист", "Cmd+1"),
            ("equalizer", "Эквалайзер", "Cmd+2"),
            ("video", "Видео", "Cmd+3"),
            ("visual", "Визуализация", "Cmd+4"),
            ("ambient", "Ambient mode", "Cmd+5"),
            ("-", "", ""),
            ("bigger", "Крупнее", "Cmd+="),
            ("smaller", "Мельче", "Cmd+-"),
            ("pin", "Поверх других окон", "Cmd+T"),
        ]);
        let help = group("Справка", &[("tips", "Подсказки и клавиши", "")]);
        let menu = Menu::new();
        let _ = menu.append_items(&[&app, &file, &play, &video, &window, &help]);
        menu.init_for_nsapp();
        menu
    }

    unsafe extern "C-unwind" fn open_urls(
        _: *mut AnyObject,
        _: Sel,
        _: *mut AnyObject,
        urls: NonNull<NSArray<NSURL>>,
    ) {
        for url in unsafe { urls.as_ref() } {
            let path = if url.isFileURL() { url.path() } else { url.absoluteString() };
            if let (Some(path), Some(send)) = (path, FILES.get()) {
                let _ = send.lock().unwrap().send(path.to_string().into());
            }
        }
        if let Some(ctx) = WAKE.get() {
            ctx.request_repaint();
        }
    }

    /// Окном управляет чужая библиотека, а про файлы она не знает: добавляем
    /// её делегату недостающий метод, как только он появится.
    pub fn accept_files() {
        let block = RcBlock::new(|_: NonNull<NSNotification>| {
            let Some(mtm) = MainThreadMarker::new() else {
                return;
            };
            let Some(delegate) = NSApplication::sharedApplication(mtm).delegate() else {
                return;
            };
            let object: &AnyObject = delegate.as_ref();
            unsafe {
                let imp: Imp = std::mem::transmute::<
                    unsafe extern "C-unwind" fn(
                        *mut AnyObject,
                        Sel,
                        *mut AnyObject,
                        NonNull<NSArray<NSURL>>,
                    ),
                    Imp,
                >(open_urls);
                objc2::ffi::class_addMethod(
                    (object.class() as *const objc2::runtime::AnyClass).cast_mut(),
                    sel!(application:openURLs:),
                    imp,
                    c"v@:@@".as_ptr(),
                );
            }
        });
        let name = NSString::from_str("NSApplicationWillFinishLaunchingNotification");
        unsafe {
            let token = NSNotificationCenter::defaultCenter()
                .addObserverForName_object_queue_usingBlock(Some(&name), None, None, &block);
            std::mem::forget(token);
        }
    }
}
