//! Answers the addresses of the page in `app/renderer/`, which loads without a local server.

use std::error::Error;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Value, json};
use wry::http::{HeaderValue, Method, Request, Response, StatusCode, header};

use crate::assistant::{Assistant, MAX_QUESTION_BYTES, Question};
use crate::files::{self, ConfigStore};
use crate::proxy;

pub const SCHEME: &str = "vaalcore";
/// Windows gives a custom scheme an `http` address.
pub const ORIGIN: &str =
    if cfg!(windows) { "http://vaalcore.localhost" } else { "vaalcore://localhost" };

/// The rules of `app/renderer/content-security-policy.ts`.
const SECURITY_POLICY: &str = "default-src 'self'; script-src 'self'; \
    style-src 'self' 'unsafe-inline'; img-src 'self' blob: https://web.poecdn.com; font-src 'self'; \
    connect-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'";

/// What the page's requests need from the main thread, which owns the web views and the log.
pub enum Need {
    Log(String),
    /// The cookies of an address, for the header of a request.
    Cookies {
        url: String,
        reply: Sender<String>,
    },
    /// Cookies in the form of `Set-Cookie`, which can leave out the host that sent them.
    StoreCookies {
        host: String,
        lines: Vec<String>,
    },
}

pub struct Page {
    root: PathBuf,
    uploads: PathBuf,
    pub store: Arc<Mutex<ConfigStore>>,
    agent: ureq::Agent,
    assistant: Assistant,
    ask: Box<dyn Fn(Need) + Send + Sync>,
}

type Answer = Response<Vec<u8>>;

fn status(code: StatusCode) -> Answer {
    let mut answer = Response::new(Vec::new());
    *answer.status_mut() = code;
    answer
}

pub fn refusal() -> Answer {
    status(StatusCode::FORBIDDEN)
}

fn with_type(body: Vec<u8>, kind: &'static str) -> Answer {
    let mut answer = Response::new(body);
    answer.headers_mut().insert(header::CONTENT_TYPE, HeaderValue::from_static(kind));
    answer
}

fn json_answer(body: &Value) -> Answer {
    with_type(body.to_string().into_bytes(), "application/json")
}

/// Only a script of the page can send this header, as app/main/src/proxy.ts says.
fn is_from_script(request: &Request<Vec<u8>>) -> bool {
    request.headers().contains_key("x-kalandra-proxy")
}

/// Undoes the `%20` of an address.
fn decode(path: &str) -> String {
    let mut bytes = Vec::with_capacity(path.len());
    let mut rest = path.as_bytes();
    while let [first, tail @ ..] = rest {
        let code = tail.get(..2).and_then(|hex| std::str::from_utf8(hex).ok());
        match code.and_then(|hex| u8::from_str_radix(hex, 16).ok()) {
            Some(byte) if *first == b'%' => {
                bytes.push(byte);
                rest = &tail[2..];
            }
            _ => {
                bytes.push(*first);
                rest = tail;
            }
        }
    }
    String::from_utf8_lossy(&bytes).into_owned()
}

impl Page {
    pub fn new(root: PathBuf, data: &Path, ask: impl Fn(Need) + Send + Sync + 'static) -> Self {
        Page {
            root,
            uploads: data.join("apt-data").join("files"),
            store: Arc::new(Mutex::new(ConfigStore::new(data))),
            agent: proxy::agent(),
            assistant: Assistant::new(),
            ask: Box::new(ask),
        }
    }

    pub fn answer(&self, request: &Request<Vec<u8>>) -> Answer {
        let path = decode(request.uri().path());
        let mut answer = self.route(request, &path).unwrap_or_else(|error| {
            let start: String = path.chars().take(80).collect();
            (self.ask)(Need::Log(format!("error [Page] {start}: {error}")));
            status(StatusCode::BAD_GATEWAY)
        });
        let policy = HeaderValue::from_static(SECURITY_POLICY);
        answer.headers_mut().insert(header::CONTENT_SECURITY_POLICY, policy);
        answer
    }

    fn route(&self, request: &Request<Vec<u8>>, path: &str) -> Result<Answer, Box<dyn Error>> {
        let is_post = *request.method() == Method::POST;
        if path == "/config" {
            return Ok(json_answer(&self.host_state()));
        }
        if path == "/config/import" {
            if !is_post {
                return Ok(json_answer(&json!({ "found": files::can_import() })));
            }
            let imported = self.store.lock().unwrap().import();
            return Ok(json_answer(&json!({ "contents": imported? })));
        }
        if let Some(name) = path.strip_prefix("/uploads/") {
            return if is_post {
                self.upload(request, name)
            } else {
                Ok(file(&self.uploads, name))
            };
        }
        if path.starts_with("/proxy/") {
            return self.proxy(request);
        }
        if path == "/assistant" || path.starts_with("/assistant/") {
            return self.assistant(request, path);
        }
        Ok(file(&self.root, if path == "/" { "index.html" } else { path }))
    }

    fn host_state(&self) -> Value {
        let (contents, problem) = self.store.lock().unwrap().load();
        if let Some(reason) = problem["reason"].as_str() {
            (self.ask)(Need::Log(format!("error [Config] config.json is not used: {reason}")));
        }
        json!({
            "version": env!("CARGO_PKG_VERSION"),
            "updater": { "state": "initial" },
            "contents": contents,
            "configProblem": problem,
            // This host writes none
            "csvFolder": "",
        })
    }

    fn upload(&self, request: &Request<Vec<u8>>, name: &str) -> Result<Answer, Box<dyn Error>> {
        let Some(extension) = files::image_extension(name) else {
            return Ok(status(StatusCode::UNSUPPORTED_MEDIA_TYPE));
        };
        match request.body().len() {
            0 => Err("the image has no contents".into()),
            size if size > files::MAX_UPLOAD_BYTES => Ok(status(StatusCode::PAYLOAD_TOO_LARGE)),
            _ => {
                let name = files::store_upload(&self.uploads, request.body(), &extension)?;
                Ok(json_answer(&json!({ "name": name })))
            }
        }
    }

    /// Ends the AI program, which does not end with this one.
    pub fn close_assistant(&self) {
        self.assistant.close();
    }

    /// Names the AI programs that the user has, asks one of them, or stops the question of `/assistant/ID`.
    fn assistant(&self, request: &Request<Vec<u8>>, path: &str) -> Result<Answer, Box<dyn Error>> {
        if !is_from_script(request) {
            return Ok(refusal());
        }
        if *request.method() == Method::DELETE {
            let Some(id) = path.strip_prefix("/assistant/").and_then(|id| id.parse().ok()) else {
                return Ok(status(StatusCode::BAD_REQUEST));
            };
            self.assistant.stop(id);
            return Ok(json_answer(&json!({})));
        }
        if *request.method() != Method::POST {
            return Ok(json_answer(&json!({ "providers": self.assistant.installed() })));
        }
        if request.body().len() > MAX_QUESTION_BYTES {
            return Ok(status(StatusCode::PAYLOAD_TOO_LARGE));
        }
        let Ok(question) = serde_json::from_slice::<Question>(request.body()) else {
            return Ok(status(StatusCode::BAD_REQUEST));
        };
        Ok(json_answer(&match self.assistant.ask(&question) {
            Ok(text) => json!({ "text": text }),
            Err(failure) => {
                let provider = question.provider;
                (self.ask)(Need::Log(format!("warn [Assistant] {provider:?}: {failure:?}")));
                json!({ "error": failure })
            }
        }))
    }

    fn proxy(&self, request: &Request<Vec<u8>>) -> Result<Answer, Box<dyn Error>> {
        if !is_from_script(request) {
            return Ok(refusal());
        }
        // The encoded address, since the remote host decodes it
        let address = request.uri().path_and_query().map_or("", |path| path.as_str());
        let host_and_path = address.strip_prefix("/proxy/").unwrap_or_default();
        let Some(target) = proxy::target(host_and_path) else {
            return Ok(refusal());
        };
        let mut cookies = String::new();
        if proxy::is_trade_site(&target) {
            let (reply, answer) = channel();
            (self.ask)(Need::Cookies { url: target.clone(), reply });
            // Without an answer the request goes out as from a user who has not signed in
            cookies = answer.recv_timeout(Duration::from_secs(3)).unwrap_or_default();
        }
        let answer = proxy::send(&self.agent, request, &target, &cookies)?;
        if !answer.cookies.is_empty() {
            let host = host_and_path.split('/').next().unwrap_or_default().to_owned();
            (self.ask)(Need::StoreCookies { host, lines: answer.cookies });
        }
        Ok(answer.response)
    }
}

fn file(folder: &Path, path: &str) -> Answer {
    let Some(file) = files::file_inside(folder, path) else {
        return status(StatusCode::NOT_FOUND);
    };
    let Ok(contents) = fs::read(&file) else {
        return status(StatusCode::NOT_FOUND);
    };
    let kind = match file.extension().and_then(|extension| extension.to_str()) {
        Some("html") => "text/html",
        Some("js") => "text/javascript",
        Some("css") => "text/css",
        Some("json") => "application/json",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        Some("jpg" | "jpeg" | "jfif") => "image/jpeg",
        Some("webp") => "image/webp",
        Some("gif") => "image/gif",
        Some("woff2") => "font/woff2",
        Some("ttf") => "font/ttf",
        _ => "application/octet-stream",
    };
    with_type(contents, kind)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::files::tests::{config, temporary_folder};
    use crate::messages::tests::{contract, field_names};

    fn page() -> Page {
        let folder = temporary_folder();
        fs::write(folder.join("index.html"), "<!doctype html>").unwrap();
        Page::new(folder.clone(), &folder.join("data"), |_| {})
    }

    fn send(page: &Page, method: Method, path: &str, body: &[u8]) -> Answer {
        let uri = format!("{ORIGIN}{path}");
        let request = Request::builder().method(method).uri(uri).body(body.to_vec()).unwrap();
        page.answer(&request)
    }

    fn send_from_script(page: &Page, method: Method, path: &str, body: &[u8]) -> Answer {
        let request = Request::builder().method(method).uri(format!("{ORIGIN}{path}"));
        let request = request.header("x-kalandra-proxy", "1").body(body.to_vec()).unwrap();
        page.answer(&request)
    }

    #[test]
    fn serves_the_page_and_nothing_beside_it() {
        let page = page();
        let index = send(&page, Method::GET, "/", b"");
        assert_eq!(index.headers()[header::CONTENT_TYPE], "text/html");
        assert_eq!(index.headers()[header::CONTENT_SECURITY_POLICY], SECURITY_POLICY);
        for wrong in ["/none", "/%2e%2e/x", "/..%2f..%2fetc%2fhosts", "/uploads/..%2fconfig.json"] {
            assert_eq!(send(&page, Method::GET, wrong, b"").status(), 404, "{wrong}");
        }
    }

    #[test]
    fn has_the_security_policy_of_the_renderer() {
        let source = include_str!("../../app/renderer/content-security-policy.ts");
        let rules =
            source.lines().filter_map(|line| line.trim().strip_prefix('"')?.strip_suffix("\","));
        assert_eq!(rules.collect::<Vec<_>>().join("; "), SECURITY_POLICY);
    }

    #[test]
    fn stores_images_and_refuses_other_files() {
        let page = page();
        assert_eq!(send(&page, Method::POST, "/uploads/a.html", b"x").status(), 415);
        let big = vec![0; files::MAX_UPLOAD_BYTES + 1];
        assert_eq!(send(&page, Method::POST, "/uploads/a.png", &big).status(), 413);
        let stored = send(&page, Method::POST, "/uploads/my%20map.png", b"image");
        let name = serde_json::from_slice::<Value>(stored.body()).unwrap()["name"].clone();
        let path = format!("/uploads/{}", name.as_str().unwrap());
        assert_eq!(send(&page, Method::GET, &path, b"").body(), b"image");
    }

    #[test]
    fn refuses_other_hosts() {
        assert_eq!(send(&page(), Method::GET, "/proxy/example.com/", b"").status(), 403);
    }

    #[test]
    fn asks_only_for_a_script_of_the_page() {
        let mut page = page();
        page.assistant.folders.clear();
        let question = br#"{"id":1,"provider":"claude","system":"","prompt":""}"#;
        for method in [Method::GET, Method::POST, Method::DELETE] {
            assert_eq!(send(&page, method, "/assistant", question).status(), 403);
        }
        let ask = |body: &[u8]| send_from_script(&page, Method::POST, "/assistant", body);
        assert_eq!(ask(&vec![b' '; MAX_QUESTION_BYTES + 1]).status(), 413);
        assert_eq!(ask(br#"{"id":1,"provider":"other","system":"","prompt":""}"#).status(), 400);
        assert_eq!(ask(question).body(), br#"{"error":"missing"}"#);
        assert_eq!(send_from_script(&page, Method::DELETE, "/assistant/x", b"").status(), 400);
        let installed = send_from_script(&page, Method::GET, "/assistant", b"");
        assert_eq!(installed.body(), br#"{"providers":[]}"#);
    }

    #[cfg(unix)]
    #[test]
    fn logs_no_word_of_a_question() {
        use crate::assistant::tests::fake;
        let (log, lines) = channel();
        let folder = temporary_folder();
        let mut page = Page::new(folder.clone(), &folder, move |need| {
            if let Need::Log(line) = need {
                log.send(line).unwrap();
            }
        });
        let question = br#"{"id":1,"provider":"codex","system":"secret","prompt":"secret"}"#;
        page.assistant = fake("codex", "cat");
        let answer = send_from_script(&page, Method::POST, "/assistant", question);
        assert_eq!(answer.body(), br#"{"text":"secret\n\nsecret"}"#);
        page.assistant = fake("codex", "cat >&2; exit 1");
        send_from_script(&page, Method::POST, "/assistant", question);
        assert_eq!(lines.try_iter().collect::<Vec<_>>(), ["warn [Assistant] Codex: Failed"]);
    }

    #[cfg(unix)]
    #[test]
    fn stops_a_question_that_the_user_cleared() {
        let mut page = page();
        page.assistant = crate::assistant::tests::fake("codex", "echo new");
        let ask = |id| {
            let question = format!(r#"{{"id":{id},"provider":"codex","system":"","prompt":""}}"#);
            send_from_script(&page, Method::POST, "/assistant", question.as_bytes())
        };
        assert_eq!(send_from_script(&page, Method::DELETE, "/assistant/7", b"").body(), b"{}");
        assert_eq!(ask(7).body(), br#"{"error":"stopped"}"#);
        assert_eq!(ask(8).body(), br#"{"text":"new"}"#);
    }

    #[test]
    fn sends_the_saved_config() {
        let page = page();
        page.store.lock().unwrap().save(&config(86)).unwrap();
        let state: Value =
            serde_json::from_slice(send(&page, Method::GET, "/config", b"").body()).unwrap();
        assert_eq!(state["contents"], config(86));
        assert_eq!(state["configProblem"], Value::Null);
        let example = &contract()["hostState"];
        assert_eq!(field_names(&state), field_names(example));
        assert_eq!(state["updater"], example["updater"]);
    }
}
