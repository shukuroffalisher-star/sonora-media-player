//! Новые версии: лежат в разделе Releases на GitHub.

use serde_json::Value;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::Duration;

const REPOSITORY: &str = env!("CARGO_PKG_REPOSITORY");
const BUNDLE: &str = "Sonora Media Player.app";
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

#[derive(Clone, Debug, PartialEq)]
pub struct Release {
    pub version: String,
    pub notes: String,
    url: String,
    size: u64,
    sha256: String,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub enum Status {
    #[default]
    Unknown,
    Checking,
    Latest,
    Available(Release),
    /// Скачано, от 0 до 1.
    Loading(f32),
    Installing,
    /// Новая версия на месте, осталось перезапустить.
    Ready,
    Failed(String),
}

pub struct Updater {
    pub status: Status,
    send: Sender<Status>,
    receive: Receiver<Status>,
}

impl Updater {
    pub fn new() -> Self {
        let (send, receive) = channel();
        Updater { status: Status::Unknown, send, receive }
    }

    /// Адрес проекта, если он задан в Cargo.toml.
    pub fn home() -> Option<&'static str> {
        REPOSITORY.starts_with("https://github.com/").then_some(REPOSITORY)
    }

    pub fn busy(&self) -> bool {
        matches!(self.status, Status::Checking | Status::Loading(_) | Status::Installing)
    }

    pub fn poll(&mut self) {
        while let Ok(status) = self.receive.try_recv() {
            self.status = status;
        }
    }

    pub fn check(&mut self, ctx: &eframe::egui::Context) {
        let Some(home) = Self::home().filter(|_| !self.busy()) else {
            return;
        };
        let url = home.replace("https://github.com/", "https://api.github.com/repos/");
        let url = format!("{}/releases/latest", url.trim_end_matches('/'));
        self.status = Status::Checking;
        let (send, ctx) = (self.send.clone(), ctx.clone());
        std::thread::spawn(move || {
            let status = match latest(&url) {
                Ok(Some(r)) if newer(&r.version, VERSION) => Status::Available(r),
                Ok(_) => Status::Latest,
                Err(e) => Status::Failed(e),
            };
            let _ = send.send(status);
            ctx.request_repaint();
        });
    }

    pub fn install(&mut self, ctx: &eframe::egui::Context) {
        let Status::Available(release) = self.status.clone() else {
            return;
        };
        self.status = Status::Loading(0.0);
        let (send, ctx) = (self.send.clone(), ctx.clone());
        std::thread::spawn(move || {
            let tell = |s| {
                let _ = send.send(s);
                ctx.request_repaint();
            };
            let result = bundle().and_then(|app| {
                let folder = work_folder()?;
                let result = download(&release, &folder, |part| tell(Status::Loading(part)))
                    .and_then(|dmg| {
                        tell(Status::Installing);
                        replace(&dmg, &folder, &app)
                    });
                let _ = std::fs::remove_dir_all(&folder);
                result
            });
            tell(match result {
                Ok(()) => Status::Ready,
                Err(e) => Status::Failed(e),
            });
        });
    }
}

/// Запускает новую версию, как только закроется эта.
pub fn relaunch() {
    let Ok(app) = bundle() else { return };
    let script = "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"";
    let _ = Command::new("/bin/sh")
        .args(["-c", script, "sonora", &std::process::id().to_string()])
        .arg(app)
        .spawn();
}

fn run(program: &str, args: &[&std::ffi::OsStr]) -> Result<Vec<u8>, String> {
    let out = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .output()
        .map_err(|e| e.to_string())?;
    if out.status.success() {
        Ok(out.stdout)
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_owned())
    }
}

fn latest(url: &str) -> Result<Option<Release>, String> {
    let out = Command::new("/usr/bin/curl")
        .args(["-sSL", "-m", "20", "-A", "Sonora", "-w", "\n%{http_code}"])
        .args(["-H", "Accept: application/vnd.github+json", url])
        .output()
        .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err("нет связи с GitHub, попробуйте позже".into());
    }
    let text = String::from_utf8_lossy(&out.stdout);
    let (body, code) = text.rsplit_once('\n').unwrap_or((&text, ""));
    match code {
        "404" => return Ok(None), // выпусков ещё нет
        "200" | "000" => {}
        _ => return Err(format!("GitHub ответил ошибкой {code}")),
    }
    let json = serde_json::from_str(body).map_err(|_| "непонятный ответ GitHub")?;
    Ok(parse(&json))
}

fn parse(json: &Value) -> Option<Release> {
    let assets = json["assets"].as_array()?;
    let dmg = assets
        .iter()
        .find(|a| a["name"].as_str().is_some_and(|n| n.ends_with(".dmg")))?;
    Some(Release {
        version: json["tag_name"].as_str()?.trim_start_matches('v').to_owned(),
        notes: json["body"].as_str().unwrap_or_default().trim().to_owned(),
        url: dmg["browser_download_url"].as_str()?.to_owned(),
        size: dmg["size"].as_u64()?,
        sha256: dmg["digest"].as_str()?.strip_prefix("sha256:")?.to_owned(),
    })
}

fn newer(version: &str, than: &str) -> bool {
    let numbers = |v: &str| -> Vec<u32> {
        let v = v.split(['-', '+']).next().unwrap_or("");
        v.split('.').map(|n| n.parse().unwrap_or(0)).collect()
    };
    numbers(version) > numbers(than)
}

fn work_folder() -> Result<PathBuf, String> {
    let name = format!("sonora-update-{}", std::process::id());
    let folder = std::env::temp_dir().join(name);
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir(&folder).map_err(|e| e.to_string())?;
    Ok(folder)
}

/// Папка Sonora.app, из которой мы запущены.
fn bundle() -> Result<PathBuf, String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let app = exe.ancestors().nth(3).unwrap_or(Path::new("")).to_path_buf();
    let text = app.to_string_lossy();
    if app.extension().is_none_or(|e| e != "app") {
        return Err("обновлять можно только собранное приложение".into());
    }
    if text.contains("/AppTranslocation/") || text.starts_with("/Volumes/") {
        return Err("сначала перетащите Sonora в папку «Программы»".into());
    }
    Ok(app)
}

fn download(r: &Release, folder: &Path, progress: impl Fn(f32)) -> Result<PathBuf, String> {
    let file = folder.join("Sonora.dmg");
    fetch(&r.url, &file, r.size, &r.sha256, progress, &AtomicBool::new(false))?;
    Ok(file)
}

/// Скачивает файл и сверяет контрольную сумму.
pub fn fetch(
    url: &str,
    file: &Path,
    size: u64,
    sha256: &str,
    progress: impl Fn(f32),
    cancel: &AtomicBool,
) -> Result<(), String> {
    let mut curl = Command::new("/usr/bin/curl")
        .args(["-fsSL", "--retry", "2", "--connect-timeout", "20", "-A", "Sonora", "-o"])
        .arg(file)
        .arg(url)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| e.to_string())?;
    let done = loop {
        if let Some(status) = curl.try_wait().map_err(|e| e.to_string())? {
            break status;
        }
        if cancel.load(Relaxed) {
            let _ = curl.kill();
        }
        let have = std::fs::metadata(file).map_or(0, |m| m.len());
        progress((have as f32 / size.max(1) as f32).min(1.0));
        std::thread::sleep(Duration::from_millis(200));
    };
    if !done.success() {
        return Err("файл не скачался, проверьте интернет".into());
    }
    let sum = run("/usr/bin/shasum", &["-a".as_ref(), "256".as_ref(), file.as_os_str()])?;
    let sum = String::from_utf8_lossy(&sum);
    if sum.split_whitespace().next() != Some(sha256) {
        return Err("файл повреждён, контрольная сумма не совпала".into());
    }
    Ok(())
}

/// Достаёт приложение из образа и ставит на место старого. Старое уходит
/// только после того, как новое проверено и лежит рядом.
fn replace(dmg: &Path, folder: &Path, app: &Path) -> Result<(), String> {
    let mount = folder.join("disk");
    std::fs::create_dir_all(&mount).map_err(|e| e.to_string())?;
    let args = ["attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint"];
    let mut args: Vec<&std::ffi::OsStr> = args.iter().map(|a| a.as_ref()).collect();
    args.extend([mount.as_os_str(), dmg.as_os_str()]);
    run("/usr/bin/hdiutil", &args).map_err(|_| "образ обновления не открылся")?;

    let fresh = app.with_extension("app.new");
    let _ = std::fs::remove_dir_all(&fresh);
    let copied = check(&mount.join(BUNDLE)).and_then(|()| {
        let source = mount.join(BUNDLE);
        run("/usr/bin/ditto", &[source.as_os_str(), fresh.as_os_str()])
            .map(drop)
            .map_err(|_| "нет прав заменить приложение в этой папке".to_owned())
    });
    let _ = run(
        "/usr/bin/hdiutil",
        &["detach".as_ref(), "-quiet".as_ref(), "-force".as_ref(), mount.as_os_str()],
    );
    copied?;

    let old = app.with_extension("app.old");
    let _ = std::fs::remove_dir_all(&old);
    let swap = std::fs::rename(app, &old).and_then(|()| {
        std::fs::rename(&fresh, app).inspect_err(|_| {
            let _ = std::fs::rename(&old, app); // вернуть как было
        })
    });
    let _ = std::fs::remove_dir_all(&fresh);
    swap.map_err(|_| "нет прав заменить приложение в этой папке".to_owned())?;
    let _ = std::fs::remove_dir_all(&old);
    Ok(())
}

/// Это действительно целая Sonora?
fn check(app: &Path) -> Result<(), String> {
    let plist = app.join("Contents/Info.plist");
    let id = run(
        "/usr/bin/plutil",
        &[
            "-extract".as_ref(),
            "CFBundleIdentifier".as_ref(),
            "raw".as_ref(),
            plist.as_os_str(),
        ],
    );
    if id.is_ok_and(|id| id.trim_ascii() == b"local.sonora.player") {
        let args = ["--verify", "--deep", "--strict"];
        let mut args: Vec<&std::ffi::OsStr> = args.iter().map(|a| a.as_ref()).collect();
        args.push(app.as_os_str());
        if run("/usr/bin/codesign", &args).is_ok() {
            return Ok(());
        }
    }
    Err("в обновлении нет целого приложения Sonora".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions() {
        assert!(newer("0.10.0", "0.9.9"));
        assert!(newer("1.0", "0.9.9"));
        assert!(!newer("0.3.0", "0.3.0"));
        assert!(!newer("0.2.9", "0.3.0"));
        assert!(!newer("мусор", "0.3.0"));
    }

    #[test]
    fn release_without_checksum_is_refused() {
        let mut json = serde_json::json!({
            "tag_name": "v0.4.0", "body": "Новое",
            "assets": [{"name": "Sonora-0.4.0.dmg", "size": 5,
                "browser_download_url": "https://example.com/a.dmg", "digest": "sha256:abc"}]
        });
        assert_eq!(parse(&json).unwrap().version, "0.4.0");
        json["assets"][0]["digest"] = Value::Null;
        assert_eq!(parse(&json), None);
    }

    /// Настоящая установка из готового образа во временную папку:
    /// SONORA_DMG=build/Sonora-0.3.0.dmg cargo test -- --ignored
    #[test]
    #[ignore]
    fn installs_from_image() {
        let dmg = std::fs::canonicalize(std::env::var("SONORA_DMG").unwrap()).unwrap();
        let folder = work_folder().unwrap();
        let app = folder.join(BUNDLE);
        std::fs::create_dir_all(app.join("старое")).unwrap();
        let sum = run("/usr/bin/shasum", &["-a".as_ref(), "256".as_ref(), dmg.as_os_str()]).unwrap();
        let mut r = Release {
            version: "9.0.0".into(),
            notes: String::new(),
            url: format!("file://{}", dmg.display()),
            size: 1,
            sha256: "0".repeat(64),
        };
        assert!(download(&r, &folder, |_| {}).unwrap_err().contains("сумма"));
        assert!(app.join("старое").exists());
        r.sha256 = String::from_utf8_lossy(&sum)[..64].to_owned();
        let file = download(&r, &folder, |_| {}).unwrap();
        replace(&file, &folder, &app).unwrap();
        check(&app).unwrap();
        assert!(!app.join("старое").exists() && !app.with_extension("app.old").exists());
        std::fs::remove_dir_all(folder).unwrap();
    }
}
