//! The user's settings and images, and the files of the game.

use std::fs::{self, File, TryLockError};
use std::io::{self, ErrorKind, Write};
use std::path::{Component, Path, PathBuf};
use std::thread::sleep;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

/// The folder that the Electron app uses too, so its settings carry over.
pub fn data_folder() -> PathBuf {
    support_folder().join("kalandra")
}

/// Takes a lock that the system frees when the program ends, or returns none when another program has it.
pub fn lock(name: &str) -> Option<io::Result<File>> {
    let file = File::create(data_folder().join(name));
    let is_taken = matches!(file.as_ref().map(File::try_lock), Ok(Err(TryLockError::WouldBlock)));
    // A disk that cannot hold the lock must not stop the program
    (!is_taken).then_some(file)
}

/// The built page: in the bundle of a Mac app, beside the program elsewhere, or in the repo for a developer.
pub fn page_folder() -> PathBuf {
    let program = std::env::current_exe().unwrap_or_default();
    let places = ["../Resources/page", "page"].map(|place| program.with_file_name("").join(place));
    let built = places.into_iter().find(|place| place.join("index.html").exists());
    built.unwrap_or_else(|| concat!(env!("CARGO_MANIFEST_DIR"), "/../app/renderer/dist").into())
}

/// The program that starts the game with Boost. Only the bundle of a Mac app has it.
pub fn boost_launcher() -> PathBuf {
    std::env::current_exe().unwrap_or_default().with_file_name("start-with-boost")
}

/// Electron's `appData` folder.
fn support_folder() -> PathBuf {
    let home = || PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    if cfg!(windows) {
        std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_default()
    } else if cfg!(target_os = "macos") {
        home().join("Library/Application Support")
    } else {
        std::env::var_os("XDG_CONFIG_HOME").map_or_else(|| home().join(".config"), PathBuf::from)
    }
}

/// The places of a file of the game on this platform: the Mac client, Steam, and the standalone client.
fn game_files(mac: &str, windows: &[&str], linux: &[&str]) -> Vec<PathBuf> {
    let home = PathBuf::from(
        std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).unwrap_or_default(),
    );
    if cfg!(target_os = "macos") {
        vec![support_folder().join("Path of Exile 2").join(mac)]
    } else {
        // An absolute path replaces the home folder
        let places = if cfg!(windows) { windows } else { linux };
        places.iter().map(|place| home.join(place)).collect()
    }
}

pub fn client_log() -> Option<PathBuf> {
    let places = game_files(
        "Cache/Logs/Client.txt",
        &[
            r"C:\Program Files (x86)\Grinding Gear Games\Path of Exile 2\logs\Client.txt",
            r"C:\Program Files (x86)\Steam\steamapps\common\Path of Exile 2\logs\Client.txt",
        ],
        &[
            ".local/share/Steam/steamapps/common/Path of Exile 2/logs/Client.txt",
            ".wine/drive_c/Program Files (x86)/Grinding Gear Games/Path of Exile 2/logs/Client.txt",
        ],
    );
    newest(places).or_else(|| newest(steam_logs()))
}

/// Returns the log in each of the folders that Steam lists, for a game on another drive.
fn steam_logs() -> Vec<PathBuf> {
    let list = game_files(
        "",
        &[r"C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf"],
        &[".local/share/Steam/steamapps/libraryfolders.vdf"],
    );
    let text = list.first().and_then(|list| fs::read_to_string(list).ok()).unwrap_or_default();
    steam_folders(&text)
        .map(|folder| folder.join("steamapps/common/Path of Exile 2/logs/Client.txt"))
        .collect()
}

/// Reads lines such as `"path"  "E:\\Games\\Steam"`, in which each backslash is doubled.
fn steam_folders(list: &str) -> impl Iterator<Item = PathBuf> {
    let paths = list.lines().filter_map(|line| line.trim().strip_prefix("\"path\""));
    paths.map(|path| path.trim().trim_matches('"').replace(r"\\", r"\").into())
}

/// Returns the file that the game wrote last, for a user with two installs.
fn newest(places: Vec<PathBuf>) -> Option<PathBuf> {
    let changed = |place: &PathBuf| fs::metadata(place).and_then(|file| file.modified()).ok();
    places.into_iter().filter(|place| changed(place).is_some()).max_by_key(changed)
}

/// Returns the file at a URL path inside a folder, or none when the path leaves the folder.
pub fn file_inside(folder: &Path, url_path: &str) -> Option<PathBuf> {
    let relative = Path::new(url_path.trim_start_matches('/'));
    let is_inside = relative.components().all(|part| matches!(part, Component::Normal(_)));
    // On Windows a colon starts a drive or an alternate data stream
    let is_plain = !url_path.contains(['\0', '\\', ':']);
    (is_inside && is_plain && !relative.as_os_str().is_empty()).then(|| folder.join(relative))
}

fn is_json_object(text: &str) -> bool {
    serde_json::from_str::<Value>(text).is_ok_and(|value| value.is_object())
}

/// Returns why a text is no config, or its version: a JSON object with a number as its version and a list of widgets.
fn config_version(text: &str) -> Result<f64, &'static str> {
    let config: Value = serde_json::from_str(text).map_err(|_| "it is not JSON")?;
    let version = config["configVersion"].as_f64().ok_or("its configVersion is no number")?;
    if config["widgets"].is_array() { Ok(version) } else { Err("its widgets are no list") }
}

/// Writes a file so that a crash leaves either the old or the new contents.
fn replace_file(file: &Path, contents: &[u8]) -> io::Result<()> {
    fs::create_dir_all(file.parent().unwrap_or(Path::new("")))?;
    let mut name = file.as_os_str().to_owned();
    name.push(".new");
    let new = PathBuf::from(name);
    let mut handle = fs::File::create(&new)?;
    handle.write_all(contents)?;
    handle.sync_all()?;
    drop(handle);
    rename_with_retry(&new, file)
}

/// Windows cannot rename over a file that another program has open, such as a backup tool, so that one gets 750 ms.
fn rename_with_retry(from: &Path, to: &Path) -> io::Result<()> {
    for pause in [50, 100, 200, 400] {
        if fs::rename(from, to).is_ok() {
            return Ok(());
        }
        sleep(Duration::from_millis(pause));
    }
    fs::rename(from, to)
}

/// Reads and writes the settings, with the rules of `app/main/src/host-files/ConfigStore.ts`.
pub struct ConfigStore {
    file: PathBuf,
    /// Set while the last read failed: the page then has the defaults, and a save would replace the user's file.
    has_failed: bool,
    /// Set while the page has a config of which it replaced a part: the next save first copies the file.
    pub is_repaired: bool,
}

impl ConfigStore {
    pub fn new(folder: &Path) -> Self {
        ConfigStore {
            file: folder.join("apt-data").join("config.json"),
            has_failed: false,
            is_repaired: false,
        }
    }

    /// Returns the saved text or null, and why there is none when the file exists.
    pub fn load(&mut self) -> (Value, Value) {
        let file = self.file.display().to_string();
        let error = match fs::read_to_string(&self.file) {
            Ok(text) if config_version(&text).is_ok() => {
                self.has_failed = false;
                return (Value::String(text), Value::Null);
            }
            Err(error) if error.kind() == ErrorKind::NotFound => {
                self.has_failed = false;
                return (Value::Null, Value::Null);
            }
            Err(error) if error.kind() != ErrorKind::InvalidData => error,
            // Text that is no config, or bytes that are not text
            _ => {
                let backup = self.backup_file("broken");
                match fs::rename(&self.file, &backup) {
                    Ok(()) => {
                        self.has_failed = false;
                        let backup = backup.display().to_string();
                        let problem =
                            json!({"reason": "no-config", "file": file, "backup": backup});
                        return (Value::Null, problem);
                    }
                    Err(error) => error,
                }
            }
        };
        self.has_failed = true;
        let message = error.to_string();
        (Value::Null, json!({"reason": "unreadable", "file": file, "message": message}))
    }

    pub fn save(&mut self, contents: &str) -> io::Result<()> {
        if self.has_failed {
            return Err(io::Error::other("the last read of the config failed"));
        }
        let new = config_version(contents).map_err(io::Error::other)?;
        // The file can have changed since the page got it
        let old = match fs::read(&self.file) {
            Err(error) if error.kind() == ErrorKind::NotFound => None,
            read => Some(str::from_utf8(&read?).map_or(Err("it is not text"), config_version)),
        };
        if self.is_repaired {
            self.back_up("before-repair")?;
            self.remove_old_repairs();
            self.is_repaired = false;
        }
        match old {
            // An older version of the app cannot read the new one
            Some(Ok(old)) if old < new => self.back_up("before-upgrade")?,
            Some(Err(_)) => self.back_up("broken")?,
            _ => {}
        }
        replace_file(&self.file, contents.as_bytes())
    }

    fn backup_file(&self, kind: &str) -> PathBuf {
        let time = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis();
        self.file.with_file_name(format!("config-{kind}-{time}.json"))
    }

    /// Deletes the oldest copies from before a repair, and leaves one that it cannot delete.
    fn remove_old_repairs(&self) {
        const KEPT: usize = 5;
        let entries = fs::read_dir(self.file.with_file_name("")).into_iter().flatten().flatten();
        let mut copies: Vec<PathBuf> = entries.map(|entry| entry.path()).collect();
        copies.retain(|path| {
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            name.starts_with("config-before-repair-")
        });
        copies.sort();
        for path in copies.iter().take(copies.len().saturating_sub(KEPT)) {
            let _ = fs::remove_file(path);
        }
    }

    /// Copies the saved config to a file beside it, unless there is none.
    fn back_up(&self, kind: &str) -> io::Result<()> {
        match fs::copy(&self.file, self.backup_file(kind)) {
            Err(error) if error.kind() != ErrorKind::NotFound => Err(error),
            _ => Ok(()),
        }
    }

    /// Returns the settings of Exiled Exchange 2 and copies its images. A copy of the current settings stays.
    pub fn import(&self) -> io::Result<String> {
        let source = import_folder();
        let text = fs::read_to_string(source.join("config.json"))?;
        if !is_json_object(&text) {
            return Err(io::Error::other("the settings are not JSON"));
        }
        self.back_up("before-import")?;
        let images = uploads_folder();
        fs::create_dir_all(&images)?;
        if let Ok(entries) = fs::read_dir(source.join("files")) {
            for entry in entries {
                let entry = entry?;
                let copy = images.join(entry.file_name());
                if !copy.exists() {
                    fs::copy(entry.path(), copy)?;
                }
            }
        }
        Ok(text)
    }
}

fn import_folder() -> PathBuf {
    support_folder().join("exiled-exchange-2").join("apt-data")
}

pub fn can_import() -> bool {
    import_folder().join("config.json").exists()
}

/// The images of the image strip widget.
pub fn uploads_folder() -> PathBuf {
    data_folder().join("apt-data").join("files")
}

pub const MAX_UPLOAD_BYTES: usize = 16_000_000;

/// Returns the extension of an image that the page can show, in lower case.
pub fn image_extension(name: &str) -> Option<String> {
    const IMAGES: [&str; 10] =
        ["apng", "avif", "bmp", "gif", "ico", "jfif", "jpeg", "jpg", "png", "webp"];
    let extension = Path::new(name).extension()?.to_str()?.to_lowercase();
    IMAGES.contains(&extension.as_str()).then_some(extension)
}

/// Stores an image under the hash of its contents, as the Electron app does, and returns that name.
pub fn store_upload(folder: &Path, contents: &[u8], extension: &str) -> io::Result<String> {
    let name = format!("{:x}.{extension}", md5::compute(contents));
    replace_file(&folder.join(&name), contents)?;
    Ok(name)
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::messages::tests::{contract, field_names};

    pub fn temporary_folder() -> PathBuf {
        static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let number = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let folder = std::env::temp_dir().join(format!("vaalcore-{}-{number}", std::process::id()));
        fs::create_dir_all(&folder).unwrap();
        folder
    }

    pub fn config(version: u32) -> String {
        format!(r#"{{"configVersion":{version},"widgets":[]}}"#)
    }

    #[test]
    fn reads_the_folders_of_steam() {
        let list = "\"0\"\n{\n\t\"path\"\t\t\"E:\\\\Games\\\\Steam\"\n\t\"label\"\t\"\"\n}";
        assert_eq!(steam_folders(list).collect::<Vec<_>>(), [Path::new(r"E:\Games\Steam")]);
    }

    #[test]
    fn keeps_files_inside_their_folder() {
        let folder = Path::new("/page");
        assert_eq!(file_inside(folder, "/data/en/a.js"), Some(PathBuf::from("/page/data/en/a.js")));
        for wrong in ["", "/", "../x", "a/../../x", "/a/../x", "a\\..\\x", "C:/x", "a\0"] {
            assert_eq!(file_inside(folder, wrong), None, "{wrong:?}");
        }
    }

    #[test]
    fn keeps_a_users_config() {
        let folder = temporary_folder();
        let mut store = ConfigStore::new(&folder);
        assert_eq!(store.load(), (Value::Null, Value::Null));
        store.save(&config(64)).unwrap();
        for wrong in ["not json", "[]", r#"{"configVersion":64}"#, r#"{"widgets":[]}"#] {
            assert!(store.save(wrong).is_err(), "{wrong}");
        }
        assert_eq!(store.load().0, config(64));

        fs::write(&store.file, "broken").unwrap();
        let (contents, problem) = store.load();
        assert_eq!((contents, &problem["reason"]), (Value::Null, &json!("no-config")));
        assert_eq!(fs::read_to_string(problem["backup"].as_str().unwrap()).unwrap(), "broken");
        assert!(store.save(&config(86)).is_ok());
    }

    #[test]
    fn copies_a_config_before_an_upgrade_and_a_repair() {
        let folder = temporary_folder();
        let mut store = ConfigStore::new(&folder);
        let copies = |kind: &str| -> Vec<String> {
            let entries = fs::read_dir(folder.join("apt-data")).unwrap().flatten();
            let start = format!("config-before-{kind}-");
            entries
                .filter(|entry| entry.file_name().to_string_lossy().starts_with(&start))
                .map(|entry| fs::read_to_string(entry.path()).unwrap())
                .collect()
        };
        store.save(&config(64)).unwrap();
        store.save(&config(64)).unwrap();
        assert!(copies("upgrade").is_empty());
        store.save(&config(86)).unwrap();
        store.save(&config(86)).unwrap();
        assert_eq!(copies("upgrade"), [config(64)]);

        assert!(copies("repair").is_empty());
        for _ in 0..7 {
            store.is_repaired = true;
            store.save(&config(86)).unwrap();
            store.save(&config(86)).unwrap();
            sleep(Duration::from_millis(2)); // the name of a copy has its time
        }
        assert_eq!(copies("repair").len(), 5);
    }

    #[test]
    fn copies_a_file_that_is_no_config_before_a_save() {
        let folder = temporary_folder();
        let mut store = ConfigStore::new(&folder);
        store.save(&config(64)).unwrap();
        for broken in [&b"{\"configVersion\":64"[..], b"\xff\xfe{\0}\0"] {
            fs::write(&store.file, broken).unwrap();
            store.save(&config(86)).unwrap();
            let entries = fs::read_dir(folder.join("apt-data")).unwrap().flatten();
            let copies: Vec<_> = entries
                .filter(|entry| entry.file_name().to_string_lossy().starts_with("config-broken-"))
                .map(|entry| fs::read(entry.path()).unwrap())
                .collect();
            assert!(copies.iter().any(|copy| copy == broken), "{copies:?}");
            assert_eq!(store.load().0, config(86));
            sleep(Duration::from_millis(2)); // the name of a copy has its time
        }
    }

    #[cfg(unix)]
    #[test]
    fn saves_nothing_over_a_file_it_cannot_read() {
        let folder = temporary_folder();
        let mut store = ConfigStore::new(&folder);
        store.save(&config(64)).unwrap();
        // A read through this link fails, also for root, while a rename would replace the link
        fs::remove_file(&store.file).unwrap();
        std::os::unix::fs::symlink(&folder, &store.file).unwrap();
        assert!(store.save(&config(86)).is_err());
        assert!(store.file.is_symlink());
    }

    #[test]
    fn never_replaces_a_config_it_cannot_read() {
        let folder = temporary_folder();
        let mut store = ConfigStore::new(&folder);
        // Reading a folder fails with another error than a missing file
        fs::create_dir_all(&store.file).unwrap();
        assert_eq!(store.load().1["reason"], "unreadable");
        assert!(store.save(&config(86)).is_err());
        assert!(store.file.is_dir());
    }

    #[test]
    fn names_a_config_problem_as_the_page_expects() {
        let folder = temporary_folder();
        let mut store = ConfigStore::new(&folder);
        fs::create_dir_all(&store.file).unwrap();
        let unreadable = store.load().1;
        fs::remove_dir(&store.file).unwrap();
        fs::write(&store.file, "broken").unwrap();
        let broken = store.load().1;

        for (problem, example) in
            [unreadable, broken].iter().zip(contract()["configProblems"].as_array().unwrap())
        {
            assert_eq!(problem["reason"], example["reason"]);
            assert_eq!(field_names(problem), field_names(example));
        }
    }

    #[test]
    fn names_images_by_their_contents() {
        let folder = temporary_folder();
        assert_eq!(image_extension("a.PNG").as_deref(), Some("png"));
        assert_eq!(image_extension("a.svg"), None);
        let name = store_upload(&folder, &[1, 2, 3], "png").unwrap();
        assert_eq!(name, "5289df737df57326fcdd22597afb1fac.png");
        assert_eq!(fs::read(folder.join(name)).unwrap(), [1, 2, 3]);
    }
}
