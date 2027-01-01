//! Follows the game's `Client.txt`.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::PathBuf;
use std::time::SystemTime;

/// How much of the end is searched for the area. A long stay in one area fills it with chat.
const TAIL_BYTES: u64 = 4 << 20;
/// `Client.txt` lines are far shorter; a longer one would grow the kept bytes without limit.
const MAX_LINE_BYTES: usize = 64 * 1024;

/// Joins the bytes of a growing log into whole lines and keeps a partial line for the next bytes.
#[derive(Default)]
struct LineSplitter {
    pending: Vec<u8>,
    is_skipping: bool,
}

impl LineSplitter {
    fn push(&mut self, chunk: &[u8]) -> Vec<String> {
        self.pending.extend_from_slice(chunk);
        let Some(end) = self.pending.iter().rposition(|byte| *byte == b'\n') else {
            if self.pending.len() > MAX_LINE_BYTES {
                self.pending.clear();
                self.is_skipping = true;
            }
            return Vec::new();
        };
        let rest = self.pending.split_off(end + 1);
        let whole = std::mem::replace(&mut self.pending, rest);
        let text = String::from_utf8_lossy(&whole);
        let skipped = usize::from(std::mem::take(&mut self.is_skipping));
        let lines = text.lines().skip(skipped).map(str::trim).filter(|line| !line.is_empty());
        lines.map(str::to_owned).collect()
    }
}

/// Returns the line of the area the player is in, or none when the log names none since the game started.
fn last_area(log: &str) -> Option<&str> {
    let is_area = |line: &str| line.contains("] Generating level ");
    log.lines()
        .rfind(|line| is_area(line) || line.contains("[STARTUP] Game Start"))
        .filter(|line| is_area(line))
        .map(str::trim)
}

/// An open log. `read` runs a few times per second; it costs one look at the file's size when nothing is new.
struct ClientLog {
    path: PathBuf,
    file: File,
    created: Option<SystemTime>,
    offset: u64,
    lines: LineSplitter,
}

impl ClientLog {
    /// Opens the log at its end and returns the line of the area the player is in.
    fn open(path: PathBuf) -> std::io::Result<(Self, Option<String>)> {
        let mut file = File::open(&path)?;
        let details = file.metadata()?;
        let size = details.len();
        file.seek(SeekFrom::Start(size.saturating_sub(TAIL_BYTES)))?;
        let mut tail = Vec::new();
        file.by_ref().take(TAIL_BYTES.min(size)).read_to_end(&mut tail)?;
        let area = last_area(&String::from_utf8_lossy(&tail)).map(str::to_owned);
        let created = details.created().ok();
        Ok((ClientLog { path, file, created, offset: size, lines: LineSplitter::default() }, area))
    }

    /// Returns the lines that the game added since the last call.
    fn read(&mut self) -> std::io::Result<Vec<String>> {
        let details = match std::fs::metadata(&self.path) {
            // Between a delete and the game writing the file again
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            other => other?,
        };
        let is_replaced = details.created().ok() != self.created;
        if is_replaced || details.len() < self.offset {
            self.file = File::open(&self.path)?;
            self.created = details.created().ok();
            self.offset = 0;
            self.lines = LineSplitter::default();
        }
        if details.len() == self.offset {
            return Ok(Vec::new());
        }
        self.file.seek(SeekFrom::Start(self.offset))?;
        let mut new = Vec::new();
        self.offset += self.file.read_to_end(&mut new)? as u64;
        Ok(self.lines.push(&new))
    }
}

/// Reads the log at a path, which can be missing until the game starts for the first time.
#[derive(Default)]
pub struct LogFollower {
    path: Option<PathBuf>,
    log: Option<ClientLog>,
}

impl LogFollower {
    pub fn follow(&mut self, path: Option<PathBuf>) {
        if path != self.path {
            *self = LogFollower { path, log: None };
        }
    }

    /// Whether the log cannot be read, as before the game starts for the first time.
    pub fn is_missing(&self) -> bool {
        self.path.as_ref().is_some_and(|path| self.log.is_none() && !path.exists())
    }

    /// Returns the line of the area after opening the log, and the lines since the last call.
    pub fn read(&mut self) -> (Option<String>, Vec<String>) {
        if let Some(log) = &mut self.log {
            return match log.read() {
                Ok(lines) => (None, lines),
                Err(_) => {
                    self.log = None;
                    (None, Vec::new())
                }
            };
        }
        let opened = self.path.clone().and_then(|path| ClientLog::open(path).ok());
        let (log, area) = opened.map_or((None, None), |(log, area)| (Some(log), area));
        self.log = log;
        (area, Vec::new())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::files::tests::temporary_folder;
    use std::io::Write;

    #[test]
    fn joins_lines() {
        let mut lines = LineSplitter::default();
        assert_eq!(lines.push(b"one\r\ntw"), ["one"]);
        assert_eq!(lines.push(b"o\n\nthree"), ["two"]);
        assert_eq!(lines.push(b"\n"), ["three"]);
        assert!(lines.push(&vec![b'a'; MAX_LINE_BYTES + 1]).is_empty());
        assert_eq!(lines.push(b"end\nnext\n"), ["next"]);
    }

    #[test]
    fn finds_the_last_area() {
        let area = r#"2026/12/27 09:44:57 1 8e [DEBUG Client 1] Generating level 65 area "HideoutShoreline" with seed 1"#;
        assert_eq!(last_area(&format!("x\n{area}\r\nchat\n")), Some(area));
        assert_eq!(last_area(&format!("{area}\n1 [INFO Client 1] [STARTUP] Game Start\n")), None);
    }

    #[test]
    fn follows_a_growing_and_emptied_log() {
        let path = temporary_folder().join("Client.txt");
        std::fs::write(&path, "old\n").unwrap();
        let (mut log, area) = ClientLog::open(path.clone()).unwrap();
        assert_eq!(area, None);
        assert!(log.read().unwrap().is_empty());
        let mut file = File::options().append(true).open(&path).unwrap();
        file.write_all(b"new\npart").unwrap();
        assert_eq!(log.read().unwrap(), ["new"]);
        std::fs::write(&path, "a\n").unwrap();
        assert_eq!(log.read().unwrap(), ["a"]);
        std::fs::remove_file(&path).unwrap();
        assert!(log.read().unwrap().is_empty());
    }
}
