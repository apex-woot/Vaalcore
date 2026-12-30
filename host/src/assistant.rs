//! Asks the user's own AI program, with the account that it is signed in to (ADR-0016).

use std::fs;
use std::io::{self, ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::sync::{Mutex, MutexGuard};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const MAX_QUESTION_BYTES: usize = 256 << 10;

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Provider {
    Claude,
    Codex,
}

#[derive(Deserialize)]
pub struct Question {
    /// Each question of the page has a higher one than the questions before it.
    id: u64,
    pub provider: Provider,
    system: String,
    prompt: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Failure {
    Missing,
    SignedOut,
    Limit,
    Timeout,
    /// Another question came, or the user no longer wants the answer.
    Stopped,
    Failed,
}

/// Web search is the only tool: item text and web pages can hold instructions, so nothing here may read a file.
const CLAUDE: [&str; 14] = [
    "-p",
    "--tools=WebSearch",
    "--allowedTools=WebSearch",
    "--strict-mcp-config",
    // The user's own hooks, plugins and instructions are for other work
    "--setting-sources=",
    "--disable-slash-commands",
    "--no-session-persistence",
    "--model",
    "sonnet",
    "--output-format",
    "json",
    "--input-format",
    "text",
    "--system-prompt",
];
/// The same for Codex, which stops with an error when it does not have a feature that this turns off.
const CODEX: [&str; 25] = [
    "exec",
    "--ephemeral",
    "--skip-git-repo-check",
    "--ignore-user-config",
    "--sandbox",
    "read-only",
    "--disable",
    "shell_tool",
    "--disable",
    "view_image",
    "--disable",
    "image_generation",
    "--disable",
    "apps",
    "--disable",
    "plugins",
    "--disable",
    "hooks",
    "--no-subagents",
    "--web-search=live",
    // Without a model here, Codex uses its slower default, since the user's own choice is ignored too
    "--model",
    "gpt-6.1-terra",
    "-c",
    "service_tier=priority",
    "-",
];

/// With one of these the program can use another account than the one that it is signed in to.
const KEYS: [&str; 4] =
    ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CODEX_API_KEY", "OPENAI_API_KEY"];

/// How often a question looks whether its program has ended or has to end.
const LOOK_TIME: Duration = Duration::from_millis(50);
const CLOSE_TIME: Duration = Duration::from_secs(1);

#[derive(Default)]
pub struct Assistant {
    /// Where to look for the programs, in order.
    pub folders: Vec<PathBuf>,
    pub time_limit: Duration,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    /// The questions below this id are stopped. So the newest one stops the others, in whatever order they come.
    lowest: u64,
    /// How many programs run. The question that started one also ends it.
    running: usize,
}

impl State {
    fn stop_below(&mut self, id: u64) {
        self.lowest = self.lowest.max(id);
    }
}

impl Assistant {
    pub fn new() -> Self {
        let path = std::env::var_os("PATH").unwrap_or_default();
        let mut folders: Vec<_> = std::env::split_paths(&path).collect();
        folders.retain(|folder| folder.is_absolute());
        // An app that the Finder opens has only the system's own folders in PATH
        folders.extend(std::env::home_dir().map(|home| home.join(".local/bin")));
        if cfg!(target_os = "macos") {
            folders.extend(["/opt/homebrew/bin", "/usr/local/bin"].map(PathBuf::from));
        }
        Assistant { folders, time_limit: Duration::from_secs(120), ..Assistant::default() }
    }

    pub fn installed(&self) -> Vec<Provider> {
        let mut providers = vec![Provider::Claude, Provider::Codex];
        providers.retain(|provider| self.program(*provider).is_some());
        providers
    }

    fn program(&self, provider: Provider) -> Option<PathBuf> {
        let name = match provider {
            Provider::Claude => "claude",
            Provider::Codex => "codex",
        };
        let endings: &[&str] = if cfg!(windows) { &[".exe", ".cmd"] } else { &[""] };
        let files = self.folders.iter().flat_map(|folder| {
            endings.iter().map(move |ending| folder.join(format!("{name}{ending}")))
        });
        files.into_iter().find(|file| file.is_file())
    }

    /// Stops a question, also one that is still on its way.
    pub fn stop(&self, id: u64) {
        self.state().stop_below(id.saturating_add(1));
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap()
    }

    /// Stops the questions, lets no new one start, and gives the programs a short time to end.
    pub fn close(&self) {
        self.stop(u64::MAX);
        let start = Instant::now();
        while self.state().running > 0 && start.elapsed() < CLOSE_TIME {
            thread::sleep(Duration::from_millis(5));
        }
    }

    pub fn ask(&self, question: &Question) -> Result<String, Failure> {
        // Also when it cannot start its program, the newest question stops the others
        self.state().stop_below(question.id);
        let program = self.program(question.provider).ok_or(Failure::Missing)?;
        let (mut command, input) = self.command(program, question);
        let folder = EmptyFolder::new(&std::env::temp_dir()).map_err(|_| Failure::Failed)?;
        let child = self.start(command.current_dir(&folder.0), question.id)?;
        let output = self.follow(child, input, question.id);
        drop(folder); // close() waits for this too
        self.state().running -= 1;
        let output = output?;
        match question.provider {
            Provider::Claude => claude_answer(&output),
            Provider::Codex => codex_answer(&output),
        }
    }

    /// Returns the command and the text for its standard input.
    fn command(&self, program: PathBuf, question: &Question) -> (Command, String) {
        let mut command = Command::new(program);
        let input = match question.provider {
            Provider::Claude => {
                command.args(CLAUDE).arg(&question.system);
                question.prompt.clone()
            }
            Provider::Codex => {
                command.args(CODEX);
                format!("{}\n\n{}", question.system, question.prompt)
            }
        };
        // Some installs are a script, which finds its interpreter beside it
        if let Ok(path) = std::env::join_paths(&self.folders) {
            command.env("PATH", path);
        }
        for key in KEYS {
            command.env_remove(key);
        }
        (command, input)
    }

    /// Starts and counts the program, unless the question was stopped.
    fn start(&self, command: &mut Command, id: u64) -> Result<Child, Failure> {
        command.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        #[cfg(unix)]
        std::os::unix::process::CommandExt::process_group(command, 0);
        #[cfg(windows)]
        {
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            std::os::windows::process::CommandExt::creation_flags(command, CREATE_NO_WINDOW);
        }
        // Held until the program counts, so that close() either prevents it or waits for it
        let mut state = self.state();
        if state.lowest > id {
            return Err(Failure::Stopped);
        }
        let child = command.spawn().map_err(|_| Failure::Failed)?;
        state.running += 1;
        Ok(child)
    }

    /// Follows a program to its end. No other thread ends it or waits for it.
    fn follow(&self, mut child: Child, input: String, id: u64) -> Result<Output, Failure> {
        let start = Instant::now();
        let mut question = child.stdin.take().zip(Some(input));
        let stdout = read(child.stdout.take());
        let stderr = read(child.stderr.take());
        loop {
            // try_wait() frees the process id, so it comes only when nothing is left to end
            if stdout.is_finished()
                && stderr.is_finished()
                && let Ok(Some(status)) = child.try_wait()
            {
                let bytes = |pipe: Pipe| pipe.join().ok()?.ok();
                let (stdout, stderr) = bytes(stdout).zip(bytes(stderr)).ok_or(Failure::Failed)?;
                return Ok(Output { status, stdout, stderr });
            }
            let failure = if self.state().lowest > id {
                Failure::Stopped
            } else if start.elapsed() >= self.time_limit {
                Failure::Timeout
            } else {
                // Only now, since the user can have stopped it while the program started
                if let Some((mut stdin, input)) = question.take() {
                    // A program that ends early closes it, and its output then says why
                    thread::spawn(move || stdin.write_all(input.as_bytes()));
                }
                thread::sleep(LOOK_TIME);
                continue;
            };
            end(child);
            return Err(failure);
        }
    }
}

type Pipe = JoinHandle<io::Result<Vec<u8>>>;

/// Reads on a thread of its own, since a program waits when a pipe is full.
fn read(pipe: Option<impl Read + Send + 'static>) -> Pipe {
    thread::spawn(move || {
        let mut bytes = Vec::new();
        pipe.map_or(Ok(0), |mut pipe| pipe.read_to_end(&mut bytes))?;
        Ok(bytes)
    })
}

struct EmptyFolder(PathBuf);

impl EmptyFolder {
    /// Creates a folder that was not there, since the drop deletes it.
    fn new(parent: &Path) -> io::Result<Self> {
        let mut number = 0;
        loop {
            let folder = parent.join(format!("vaalcore-ask-{}-{number}", std::process::id()));
            match fs::create_dir(&folder) {
                Err(error) if error.kind() == ErrorKind::AlreadyExists => number += 1,
                created => return created.map(|()| EmptyFolder(folder)),
            }
        }
    }
}

impl Drop for EmptyFolder {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0); // the system empties its temporary folder too
    }
}

/// Ends a program and the ones that it started. The program keeps its process id until the last line.
fn end(mut child: Child) {
    let id = child.id();
    let mut command = if cfg!(windows) {
        let mut command = Command::new("taskkill");
        command.args(["/T", "/F", "/PID", &id.to_string()]);
        command
    } else {
        let mut command = Command::new("kill");
        command.args(["-s", "KILL", "--", &format!("-{id}")]);
        command
    };
    // It can have ended by itself
    let _ = command.stdout(Stdio::null()).stderr(Stdio::null()).status();
    let _ = child.kill(); // for a system that did not run the command
    let _ = child.wait();
}

fn claude_answer(output: &Output) -> Result<String, Failure> {
    let text = String::from_utf8_lossy(&output.stdout);
    let mut reports = text.lines().rev().filter_map(|line| serde_json::from_str(line).ok());
    let report: Value = reports.find(Value::is_object).unwrap_or_default();
    let result = report["result"].as_str().unwrap_or_default().trim();
    if report["is_error"] == false && !result.is_empty() {
        Ok(result.to_owned())
    } else {
        Err(reason(result))
    }
}

fn codex_answer(output: &Output) -> Result<String, Failure> {
    let text = String::from_utf8_lossy(&output.stdout);
    if output.status.success() && !text.trim().is_empty() {
        return Ok(text.trim().to_owned());
    }
    // It repeats the question there, which can hold any words
    let log = String::from_utf8_lossy(&output.stderr).to_lowercase();
    let errors: Vec<_> = log.lines().filter(|line| line.starts_with("error")).collect();
    Err(reason(&errors.join("\n")))
}

/// Finds the reason in what a program says, since neither has a code for it.
fn reason(said: &str) -> Failure {
    let said = said.to_lowercase();
    let has = |words: &[&str]| words.iter().any(|word| said.contains(word));
    if has(&["not logged in", "/login", "sign in again", "401"]) {
        Failure::SignedOut
    } else if has(&["usage limit", "rate limit", "limit reached", "429"])
        || (said.contains("hit your") && said.contains("limit"))
    {
        Failure::Limit
    } else {
        Failure::Failed
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;

    #[test]
    fn finds_the_reason_of_a_failure() {
        for (said, failure) in [
            ("Not logged in · Please run /login", Failure::SignedOut),
            ("Error: Not logged in. Run `codex login` or set CODEX_API_KEY.", Failure::SignedOut),
            ("API Error: 401 OAuth token has expired", Failure::SignedOut),
            ("You've hit your session limit · resets 3pm", Failure::Limit),
            ("ERROR: You've hit your usage limit. Try again at 5:01 PM.", Failure::Limit),
            ("API Error: 500 Internal server error", Failure::Failed),
            ("", Failure::Failed),
        ] {
            assert_eq!(reason(said), failure, "{said}");
        }
    }

    #[test]
    fn a_missing_program_is_no_answer() {
        let assistant = Assistant::default();
        assert!(assistant.installed().is_empty());
        assert_eq!(assistant.ask(&question(Provider::Codex)), Err(Failure::Missing));
    }

    fn question(provider: Provider) -> Question {
        Question { id: 1, provider, system: "Be brief.".into(), prompt: "What is it worth?".into() }
    }

    #[test]
    fn passes_no_key_of_an_api_account() {
        let assistant = Assistant::default();
        let (command, _) = assistant.command("claude".into(), &question(Provider::Claude));
        let removed = command.get_envs().filter(|(_, value)| value.is_none());
        assert_eq!(removed.map(|(name, _)| name).collect::<Vec<_>>(), KEYS);
    }

    #[cfg(unix)]
    pub use unix::fake;

    #[cfg(unix)]
    mod unix {
        use super::*;
        use crate::files::tests::temporary_folder;
        use std::os::unix::fs::PermissionsExt;

        /// Returns an assistant whose program of this name is a shell script.
        pub fn fake(name: &str, script: &str) -> Assistant {
            let folder = temporary_folder();
            let program = folder.join(name);
            fs::write(&program, format!("#!/bin/sh\n{script}\n")).unwrap();
            fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).unwrap();
            Assistant {
                folders: vec![folder, "/bin".into(), "/usr/bin".into()],
                time_limit: Duration::from_secs(20),
                ..Assistant::default()
            }
        }

        #[test]
        fn gives_claude_the_question_and_returns_its_answer() {
            let assistant = fake(
                "claude",
                r#"for last; do :; done
                echo 'a warning'
                printf '{"is_error":false,"result":"%s|%s|%s"}' "$last" "$(cat)" "$(ls -A)""#,
            );
            assert_eq!(assistant.installed(), [Provider::Claude]);
            let answer = assistant.ask(&question(Provider::Claude));
            assert_eq!(answer.unwrap(), "Be brief.|What is it worth?|");
        }

        #[test]
        fn gives_codex_the_question_and_returns_its_answer() {
            let assistant = fake("codex", "echo progress >&2; cat");
            let answer = assistant.ask(&question(Provider::Codex));
            assert_eq!(answer.unwrap(), "Be brief.\n\nWhat is it worth?");
        }

        #[test]
        fn names_the_reason_of_an_error() {
            let limit =
                r#"echo '{"is_error":true,"result":"You have hit your weekly limit"}'; exit 1"#;
            for (name, script, failure) in [
                ("claude", limit, Failure::Limit),
                ("claude", "echo 'not json'", Failure::Failed),
                ("claude", r#"echo '{"is_error":false}'"#, Failure::Failed),
                ("codex", "echo 'Error: Not logged in' >&2; exit 1", Failure::SignedOut),
                // The question itself is no reason
                ("codex", "echo 'user: is 401 the usage limit?' >&2; exit 1", Failure::Failed),
                ("codex", "exit 0", Failure::Failed),
            ] {
                let provider = if name == "claude" { Provider::Claude } else { Provider::Codex };
                assert_eq!(fake(name, script).ask(&question(provider)), Err(failure), "{script}");
            }
        }

        #[test]
        fn stops_a_program_that_takes_too_long_with_its_children() {
            // The second one ends at once and leaves its child, which holds its output open
            for end in ["wait", "exit"] {
                let file = temporary_folder().join("late");
                let script = format!("(sleep 1; touch '{}') & {end}", file.display());
                let mut assistant = fake("claude", &script);
                assistant.time_limit = Duration::from_millis(300);
                let start = Instant::now();
                assert_eq!(assistant.ask(&question(Provider::Claude)), Err(Failure::Timeout));
                assert!(start.elapsed() < Duration::from_secs(1));
                thread::sleep(Duration::from_millis(1200));
                assert!(!file.exists(), "{end}");
            }
        }

        #[test]
        fn reads_more_than_a_pipe_holds() {
            let assistant = fake("codex", "head -c 300000 /dev/zero >&2; echo done");
            assert_eq!(assistant.ask(&question(Provider::Codex)).unwrap(), "done");
        }

        /// Asks question 5 of a program that would go on for 20 seconds, and returns its answer after `act`.
        fn answer_after(act: impl FnOnce(&Assistant)) -> Result<String, Failure> {
            let file = temporary_folder().join("process");
            let script =
                format!("echo $$ > '{0}.new'; mv '{0}.new' '{0}'; sleep 20", file.display());
            let assistant = fake("claude", &script);
            let codex = assistant.folders[0].join("codex");
            fs::write(&codex, "#!/bin/sh\necho new\n").unwrap();
            fs::set_permissions(&codex, fs::Permissions::from_mode(0o755)).unwrap();
            thread::scope(|threads| {
                let open = Question { id: 5, ..question(Provider::Claude) };
                let answer = threads.spawn(|| assistant.ask(&{ open }));
                while !file.exists() {
                    thread::sleep(Duration::from_millis(10));
                }
                let start = Instant::now();
                act(&assistant);
                let answer = answer.join().unwrap();
                assert!(start.elapsed() < Duration::from_secs(5));
                let id = fs::read_to_string(&file).unwrap();
                assert!(!is_running(id.trim()), "the program is gone when its question returns");
                answer
            })
        }

        fn is_running(id: &str) -> bool {
            let look = Command::new("/bin/ps").args(["-p", id]).output().unwrap();
            look.status.success()
        }

        #[test]
        fn stops_only_the_question_of_that_id() {
            let answer = answer_after(|assistant| {
                assistant.stop(4);
                thread::sleep(LOOK_TIME * 4);
                assert_eq!(assistant.state().running, 1);
                assistant.stop(5);
            });
            assert_eq!(answer, Err(Failure::Stopped));
        }

        #[test]
        fn answers_only_the_newest_question() {
            let answer = answer_after(|assistant| {
                let codex = |id| assistant.ask(&Question { id, ..question(Provider::Codex) });
                assert_eq!(codex(4), Err(Failure::Stopped), "an older one that comes late");
                assert_eq!(assistant.state().running, 1);
                assert_eq!(codex(6).unwrap(), "new");
            });
            assert_eq!(answer, Err(Failure::Stopped));
        }

        #[test]
        fn starts_no_question_that_was_stopped_before_it_came() {
            let assistant = fake("codex", "echo new");
            assistant.stop(1);
            assert_eq!(assistant.ask(&question(Provider::Codex)), Err(Failure::Stopped));
            let next = Question { id: 2, ..question(Provider::Codex) };
            assert_eq!(assistant.ask(&next).unwrap(), "new");
        }

        #[test]
        fn starts_no_program_after_a_stop_just_before_it() {
            let assistant = fake("codex", "");
            let mut command = Command::new(assistant.folders[0].join("codex"));
            assistant.stop(1);
            assert_eq!(assistant.start(&mut command, 1).err(), Some(Failure::Stopped));
            assert_eq!(assistant.state().running, 0);
        }

        #[test]
        fn sends_no_question_after_a_stop_while_the_program_starts() {
            let file = temporary_folder().join("question");
            let script = format!("cat > '{}'; sleep 20", file.display());
            let assistant = fake("codex", &script);
            let mut command = Command::new(assistant.folders[0].join("codex"));
            let child = assistant.start(&mut command, 1).unwrap();
            assert_eq!(assistant.state().running, 1, "close() sees it");
            while !file.exists() {
                thread::sleep(Duration::from_millis(5));
            }
            assistant.stop(1);
            let answer = assistant.follow(child, "secret".into(), 1);
            assert_eq!(answer.err(), Some(Failure::Stopped));
            assert_eq!(fs::read_to_string(&file).unwrap(), "");
        }

        #[test]
        fn ends_the_program_when_it_closes_and_starts_no_other() {
            let answer = answer_after(|assistant| {
                assistant.close();
                assert_eq!(
                    assistant.state().running,
                    0,
                    "close() waits for the end of the program"
                );
                let next = Question { id: 6, ..question(Provider::Codex) };
                assert_eq!(assistant.ask(&next), Err(Failure::Stopped));
            });
            assert_eq!(answer, Err(Failure::Stopped));
        }

        #[test]
        fn uses_no_folder_that_was_there() {
            let parent = temporary_folder();
            let other = parent.join(format!("vaalcore-ask-{}-0", std::process::id()));
            fs::create_dir(&other).unwrap();
            fs::write(other.join("file"), "").unwrap();
            let folder = EmptyFolder::new(&parent).unwrap();
            assert_ne!(folder.0, other);
            let path = folder.0.clone();
            drop(folder);
            assert!(!path.exists());
            assert!(other.join("file").exists());
        }

        /// Asks the real programs, which the account of each program pays for.
        #[test]
        #[ignore = "needs a signed-in program and the network"]
        fn asks_a_real_program() {
            let name = std::env::var("ASK_PROVIDER").unwrap();
            let question: Question = serde_json::from_value(serde_json::json!({
                "id": 1,
                "provider": name,
                "system": std::env::var("ASK_SYSTEM").unwrap(),
                "prompt": std::env::var("ASK_PROMPT").unwrap(),
            }))
            .unwrap();
            println!("{:?}", Assistant::new().ask(&question));
        }
    }
}
