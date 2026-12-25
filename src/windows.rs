//! Окна, которые примагничиваются к плееру: плейлист снизу, видео сверху.

use eframe::egui::{Pos2, Rect, Vec2, pos2, vec2};
use serde::{Deserialize, Serialize};

/// Название программы, оно же заголовок главного окна.
pub const NAME: &str = "Sonora Media Player";
pub const GAP: f32 = 4.0;
const PULL: f32 = 26.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Win {
    Main,
    Playlist,
    Video,
}

/// Положение окна, которое сохраняется между запусками.
#[derive(Clone, Copy, Serialize, Deserialize)]
#[serde(default)]
pub struct Panel {
    pub open: bool,
    pub docked: bool,
    pub pos: [f32; 2],
    pub size: [f32; 2],
}

impl Default for Panel {
    fn default() -> Self {
        Panel {
            open: true,
            docked: true,
            pos: [200.0, 200.0],
            size: [460.0, 210.0],
        }
    }
}

impl Panel {
    /// Где окно должно стоять, если оно примагничено.
    pub fn docked_rect(&self, win: Win, main: Rect) -> Rect {
        let size = vec2(main.width(), self.size[1]);
        let y = match win {
            Win::Video => main.top() - GAP - size.y,
            _ => main.bottom() + GAP,
        };
        Rect::from_min_size(pos2(main.left(), y), size)
    }

    /// Окно тащат в точку `to`: прилипнуть или оторваться.
    pub fn drag_to(&mut self, win: Win, main: Rect, to: Pos2) {
        let height = self.size[1];
        // сравниваем края, которыми окна соприкасаются
        let distance = match win {
            Win::Video => to.y + height + GAP - main.top(),
            _ => to.y - GAP - main.bottom(),
        };
        let beside = to.x < main.right() && to.x + self.size[0] > main.left();
        self.docked = distance.abs() < PULL && beside;
        if !self.docked {
            self.pos = to.into();
        }
    }
}

/// Положение мыши на экране. Не зависит от окна, которое само едет за мышью.
#[cfg(target_os = "macos")]
pub fn mouse() -> Option<Vec2> {
    let p = objc2_app_kit::NSEvent::mouseLocation();
    Some(vec2(p.x as f32, -p.y as f32)) // у macOS ось вверх
}

#[cfg(not(target_os = "macos"))]
pub fn mouse() -> Option<Vec2> {
    None
}

/// Поднимает все окна плеера вместе, если щёлкнули по одному из них.
pub fn raise_all() {
    #[cfg(target_os = "macos")]
    {
        use objc2_app_kit::{NSApplicationActivationOptions, NSRunningApplication};
        NSRunningApplication::currentApplication()
            .activateWithOptions(NSApplicationActivationOptions::ActivateAllWindows);
    }
}

/// Прямое управление окнами. Прилипшие окна становятся дочерними, и macOS
/// двигает всю связку сама, одним куском и без рывков.
#[cfg(target_os = "macos")]
mod native {
    use super::Pos2;
    use objc2::MainThreadMarker;
    use objc2::rc::Retained;
    use objc2_app_kit::{NSApplication, NSScreen, NSWindow, NSWindowOrderingMode};
    use objc2_foundation::NSPoint;

    fn find(title: &str) -> Option<Retained<NSWindow>> {
        let app = NSApplication::sharedApplication(MainThreadMarker::new()?);
        app.windows().iter().find(|w| w.title().to_string() == title)
    }

    pub fn attach(title: &str) {
        let (Some(child), Some(main)) = (find(title), find(super::NAME)) else {
            return;
        };
        if child.parentWindow().is_none() && child.isVisible() {
            unsafe { main.addChildWindow_ordered(&child, NSWindowOrderingMode::Above) };
        }
    }

    pub fn detach(title: &str) {
        let Some(child) = find(title) else { return };
        if let Some(parent) = child.parentWindow() {
            parent.removeChildWindow(&child);
        }
    }

    /// Левый верхний угол, считая от верха главного экрана.
    pub fn move_to(title: &str, to: Pos2) {
        let Some(mtm) = MainThreadMarker::new() else { return };
        let Some(screen) = NSScreen::screens(mtm).iter().next() else { return };
        if let Some(window) = find(title) {
            let y = screen.frame().size.height - f64::from(to.y);
            window.setFrameTopLeftPoint(NSPoint::new(to.x.into(), y));
        }
    }

    /// Видна ли хоть часть окна. Закрытое другими рисовать незачем.
    pub fn shown(title: &str) -> bool {
        find(title).is_none_or(|w| w.occlusionState().contains(objc2_app_kit::NSWindowOcclusionState::Visible))
    }

    pub fn keep_on_top(on: bool) {
        let Some(mtm) = MainThreadMarker::new() else { return };
        let level = if on { 3 } else { 0 };
        for title in [super::NAME, "Визуализация", "Плейлист", "Видео", "Эквалайзер", "Настройки Sonora"] {
            let app = NSApplication::sharedApplication(mtm);
            for w in app.windows().iter().filter(|w| w.title().to_string() == title) {
                if w.level() != level {
                    w.setLevel(level);
                }
            }
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod native {
    use super::Pos2;
    pub fn attach(_: &str) {}
    pub fn detach(_: &str) {}
    pub fn move_to(_: &str, _: Pos2) {}
    pub fn shown(_: &str) -> bool {
        true
    }
    pub fn keep_on_top(_: bool) {}
}

pub use native::{attach, detach, keep_on_top, move_to, shown};

impl Win {
    pub fn title(self) -> &'static str {
        match self {
            Win::Main => NAME,
            Win::Playlist => "Плейлист",
            Win::Video => "Видео",
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn magnet() {
        let main = Rect::from_min_size(pos2(100.0, 400.0), vec2(760.0, 336.0));
        let mut p = Panel::default();
        let home = p.docked_rect(Win::Playlist, main);
        assert_eq!(home.min, pos2(100.0, 736.0 + GAP));
        p.drag_to(Win::Playlist, main, home.min + vec2(40.0, 15.0));
        assert!(p.docked);
        p.drag_to(Win::Playlist, main, home.min + vec2(0.0, 80.0));
        assert!(!p.docked && p.pos == [100.0, 816.0 + GAP]);
        // рядом по высоте, но в стороне
        p.drag_to(Win::Playlist, main, pos2(1200.0, 742.0));
        assert!(!p.docked);

        let mut v = Panel { size: [760.0, 300.0], ..p };
        let home = v.docked_rect(Win::Video, main);
        assert_eq!(home.bottom(), 400.0 - GAP);
        v.drag_to(Win::Video, main, home.min - vec2(0.0, 20.0));
        assert!(v.docked);
        v.drag_to(Win::Video, main, home.min - vec2(0.0, 40.0));
        assert!(!v.docked);
    }
}
