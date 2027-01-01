//! The web view of the page, and the one of the built-in trade browser over it.

use std::sync::Arc;
use std::time::{Duration, Instant};

use serde::Deserialize;
use serde_json::{Value, json};
use tao::event_loop::EventLoopProxy;
use wry::dpi::{LogicalPosition, LogicalSize};
use wry::{
    BackgroundThrottlingPolicy, NewWindowResponse, PageLoadEvent, WebContext, WebView,
    WebViewBuilder,
};

use crate::app::HostEvent;
use crate::files;
use crate::messages::Rect;
use crate::page::{ORIGIN, Page, SCHEME};
use crate::platform::{self, MiddleClick, Panel};
use crate::proxy::{self, USER_AGENT};

const PAGE_ID: &str = "page";

/// How long a site gets to answer before the page shows an error.
const LOAD_TIME: Duration = Duration::from_secs(30);

/// Chromium's codes, which `page-load.ts` knows.
const TIMED_OUT: i32 = -118;
const BLOCKED: i32 = -20;

/// What `bridge.js` posts.
#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "kebab-case")]
pub enum PageMessage {
    /// The page connects, before it gets any event.
    Open,
    Event {
        text: String,
    },
    BrowserOpen {
        url: String,
    },
    /// Where the page shows the browser. It is empty while the page shows none.
    BrowserPlace {
        place: Rect,
    },
    BrowserClose,
    Close,
}

pub enum BrowserEvent {
    Started(String),
    Finished,
    /// A page that wants its own window, such as a sign-in.
    Window(String),
    Close,
}

pub struct Views {
    pub page: WebView,
    browser: Option<WebView>,
    place: Rect,
    /// The address that loads, and when to give up.
    loading: Option<(String, Instant)>,
    context: &'static mut WebContext,
    proxy: EventLoopProxy<HostEvent>,
}

fn is_web(url: &str) -> bool {
    url.starts_with("https://") || url.starts_with("http://")
}

fn open_outside(url: &str) {
    if is_web(url) {
        platform::open(url);
    }
}

impl Views {
    pub fn new(
        panel: &Panel,
        page: Arc<Page>,
        proxy: EventLoopProxy<HostEvent>,
    ) -> wry::Result<Self> {
        // It lives as long as the program, like the two views that need it
        let context = Box::leak(Box::new(WebContext::new(Some(files::data_folder().join("web")))));
        let events = proxy.clone();
        // The page offers middle clicks as hotkeys only where the host can take them from the game, and a delay of the copy
        // only where nothing tells the host that the clipboard has changed
        let bridge = format!(
            "{}Object.assign(window.vaalcoreHost, {});",
            include_str!("bridge.js"),
            json!({
                "hasMiddleClick": MiddleClick::IS_SUPPORTED,
                "hasCopyDelay": platform::clipboard_count().is_none(),
            })
        );
        let builder = WebViewBuilder::new_with_web_context(context)
            .with_id(PAGE_ID)
            .with_asynchronous_custom_protocol(SCHEME.into(), move |id, request, responder| {
                // On Linux the built-in browser shares the scheme, and its sites must not reach the user's files
                if id != PAGE_ID {
                    return responder.respond(crate::page::refusal());
                }
                let page = page.clone();
                // ponytail: a thread per request; the page sends few after it has loaded
                std::thread::spawn(move || responder.respond(page.answer(&request)));
            })
            .with_initialization_script_for_main_only(bridge, true)
            .with_ipc_handler(move |request| {
                let _ = events.send_event(HostEvent::Page(request.into_body()));
            })
            .with_navigation_handler(|url| {
                let is_page = url.strip_prefix(ORIGIN).is_some_and(|rest| rest.starts_with('/'));
                if !is_page {
                    open_outside(&url);
                }
                is_page
            })
            .with_new_window_req_handler(|url, _| {
                open_outside(&url);
                NewWindowResponse::Deny
            })
            // The page knows from the word Electron that it is in the overlay (Host.isElectron). The word Windows would
            // switch on the reading of the screen, which this host does not have (canCapture).
            .with_user_agent(concat!(
                "Mozilla/5.0 Vaalcore/",
                env!("CARGO_PKG_VERSION"),
                " Electron"
            ))
            .with_url(format!("{SCHEME}://localhost/"));
        let page = panel.page_view(for_overlay(builder))?;
        let place = Rect::default();
        Ok(Views { page, browser: None, place, loading: None, context, proxy })
    }

    pub fn send(&self, name: &str, payload: Value) {
        self.run("receive", &json!({ "name": name, "payload": payload }));
    }

    /// Tells the page that its socket is open.
    pub fn connect(&self) {
        self.run("opened", &Value::Null);
    }

    pub fn set_overlay_key(&self, key: &str) {
        self.run("setOverlayKey", &json!(key));
    }

    fn run(&self, function: &str, argument: &Value) {
        // The page is missing for a moment while it loads, and then asks for its state itself
        let _ = self.page.evaluate_script(&format!("window.vaalcoreHost?.{function}({argument})"));
    }

    fn send_browser_event(&self, name: &str, detail: Value) {
        let script = format!("window.vaalcoreHost?.browserEvent({}, {detail})", json!(name));
        let _ = self.page.evaluate_script(&script);
    }

    pub fn open_in_browser(&mut self, panel: &Panel, url: &str) -> wry::Result<()> {
        self.loading = Some((url.to_owned(), Instant::now() + LOAD_TIME));
        if let Some(browser) = &self.browser {
            return browser.load_url(url);
        }
        let events = self.proxy.clone();
        let post = move |event| {
            let _ = events.send_event(HostEvent::Browser(event));
        };
        let (posts_key, posts_load, posts_window) = (post.clone(), post.clone(), post);
        let builder = WebViewBuilder::new_with_web_context(self.context)
            .with_initialization_script_for_main_only(include_str!("browser.js"), true)
            .with_ipc_handler(move |request| {
                if request.body() == "close" {
                    posts_key(BrowserEvent::Close);
                }
            })
            .with_navigation_handler(|url| is_web(&url) || url.starts_with("about:"))
            .with_new_window_req_handler(move |url, _| {
                posts_window(BrowserEvent::Window(url));
                NewWindowResponse::Deny
            })
            .with_on_page_load_handler(move |event, url| {
                posts_load(match event {
                    PageLoadEvent::Started => BrowserEvent::Started(url),
                    PageLoadEvent::Finished => BrowserEvent::Finished,
                });
            })
            .with_user_agent(USER_AGENT)
            .with_bounds(bounds(self.place))
            .with_visible(is_shown(self.place))
            .with_url(url);
        self.browser = Some(panel.child_view(for_overlay(builder))?);
        Ok(())
    }

    pub fn place_browser(&mut self, place: Rect) {
        self.place = place;
        if let Some(browser) = &self.browser {
            let _ = browser.set_visible(is_shown(place));
            if is_shown(place) {
                let _ = browser.set_bounds(bounds(place));
            }
        }
    }

    /// Ends the browser's process too. The sign-in stays, because the cookies belong to the context.
    pub fn close_browser(&mut self) {
        self.browser = None;
        self.loading = None;
    }

    /// Deletes what the sites of the built-in browser stored, with the sign-in to the trade site.
    pub fn delete_browser_data(&mut self) -> wry::Result<()> {
        self.close_browser();
        self.page.clear_all_browsing_data()
    }

    pub fn browser_event(&mut self, panel: &Panel, event: BrowserEvent) {
        match event {
            BrowserEvent::Started(url) => {
                self.loading = None;
                // ponytail: the web view does not tell the status, so the site's own error page shows instead
                self.send_browser_event(
                    "did-navigate",
                    json!({"url": url, "httpResponseCode": 200}),
                );
            }
            BrowserEvent::Finished => self.send_browser_event("did-stop-loading", json!({})),
            // One that was on its way while the browser closed must not open it again
            BrowserEvent::Window(url) if is_web(&url) && self.browser.is_some() => {
                let _ = self.open_in_browser(panel, &url);
            }
            _ => {}
        }
    }

    /// Tells the page about a site that has not answered.
    pub fn check_load(&mut self) {
        if let Some((url, _)) = self.loading.take_if(|(_, end)| *end < Instant::now()) {
            self.fail_load(&url, TIMED_OUT);
        }
    }

    /// Opens nothing and tells the page so, which otherwise waits for the site.
    pub fn refuse_load(&mut self, url: &str) {
        self.close_browser();
        self.fail_load(url, BLOCKED);
    }

    fn fail_load(&self, url: &str, code: i32) {
        let detail = json!({
            "errorCode": code, "errorDescription": "", "validatedURL": url, "isMainFrame": true,
        });
        self.send_browser_event("did-fail-load", detail);
    }

    /// The value of a `Cookie` header, with what the user's sign-in in the built-in browser left.
    pub fn cookies(&self, url: &str) -> String {
        // ponytail: `cookies_for_url` of a Mac leaves out the cookies of a parent domain
        let mut cookies = self.page.cookies().unwrap_or_default();
        cookies.retain(|cookie| proxy::is_cookie_for(cookie, url));
        let pairs = cookies.iter().map(|cookie| format!("{}={}", cookie.name(), cookie.value()));
        pairs.collect::<Vec<_>>().join("; ")
    }

    pub fn store_cookies(&self, host: &str, lines: &[String]) {
        for line in lines {
            let Ok(mut cookie) = wry::cookie::Cookie::parse(line.clone()) else { continue };
            if cookie.domain().is_some_and(|domain| !proxy::may_set_domain(host, domain)) {
                continue;
            }
            // wry takes off one dot, and without a dot the cookie would not reach the subdomains
            let domain = cookie.domain().map_or(host.to_owned(), |domain| format!("..{domain}"));
            cookie.set_domain(domain);
            if cookie.path().is_none() {
                cookie.set_path("/");
            }
            let _ = self.page.set_cookie(&cookie); // the site then sends it again
        }
    }
}

fn is_shown(place: Rect) -> bool {
    place.width > 1.0 && place.height > 1.0
}

fn bounds(place: Rect) -> wry::Rect {
    wry::Rect {
        position: LogicalPosition::new(place.x, place.y).into(),
        size: LogicalSize::new(place.width, place.height).into(),
    }
}

fn for_overlay(builder: WebViewBuilder) -> WebViewBuilder {
    let builder = builder
        .with_transparent(true)
        // A view that starts with the focus makes this app active, which takes a Mac out of the full screen game
        .with_focused(false)
        .with_accept_first_mouse(true)
        // The page handles events while its window is hidden
        .with_background_throttling(BackgroundThrottlingPolicy::Disabled);
    #[cfg(windows)]
    let builder = wry::WebViewBuilderExtWindows::with_browser_accelerator_keys(builder, false);
    builder
}
