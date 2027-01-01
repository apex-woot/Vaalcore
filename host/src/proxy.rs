//! Sends the page's `/proxy/<host>/...` requests to the hosts of `app/main/src/proxy.ts`, and to no other host.

use std::time::Duration;

use wry::cookie::Cookie;
use wry::http::{HeaderMap, Method, Request, Response, StatusCode, Uri, header};

/// The trade sites, each with the folder of its API. With the cookies, any other address is a page of the user's account.
const TRADE_HOSTS: [(&str, &str); 10] = [
    ("www.pathofexile.com", "/api/trade2/"),
    ("ru.pathofexile.com", "/api/trade2/"),
    ("pathofexile.tw", "/api/trade2/"),
    ("poe.kakaogames.com", "/api/trade2/"),
    ("jp.pathofexile.com", "/api/trade2/"),
    ("de.pathofexile.com", "/api/trade2/"),
    ("es.pathofexile.com", "/api/trade2/"),
    ("br.pathofexile.com", "/api/trade2/"),
    ("fr.pathofexile.com", "/api/trade2/"),
    // Path of Exile 2's own trade site, which gets searches only while the user tries it
    ("pathofexile2.com", "/api/trade/"),
];
/// Where Kalandra serves the prices of poe.ninja, one file per league. It is the only request to Kalandra's server, and it
/// says nothing about the user but the league.
const PRICE_HOST: &str = "kalandra.ashoal.com";
const PRICE_FOLDER: &str = "/prices/";
/// The file with which Kalandra's author turns a feature off that Vaalcore does not have.
const SWITCH_FILE: &str = "/prices/switches.json";
const MAX_RESPONSE_BYTES: u64 = 64 << 20;

/// The trade site checks that its cookies come back with the user agent that got them, so the built-in browser has it too.
pub const USER_AGENT: &str = if cfg!(windows) {
    concat!(
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Vaalcore/",
        env!("CARGO_PKG_VERSION")
    )
} else if cfg!(target_os = "macos") {
    concat!(
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Vaalcore/",
        env!("CARGO_PKG_VERSION")
    )
} else {
    concat!(
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko) Vaalcore/",
        env!("CARGO_PKG_VERSION")
    )
};

/// Returns the folder of the API on the trade site of an address, or none for another site.
fn trade_folder(uri: &Uri) -> Option<&'static str> {
    // The authority holds a user name and a port too, so a host with either is not in the list
    let host = uri.authority().filter(|_| uri.scheme_str() == Some("https"))?.as_str();
    TRADE_HOSTS.iter().find(|(site, _)| *site == host).map(|(_, folder)| *folder)
}

pub fn is_trade_site(url: &str) -> bool {
    url.parse().is_ok_and(|uri| trade_folder(&uri).is_some())
}

/// Returns whether a path can lead out of its folder at the remote host, which decodes it.
fn leaves_folder(path: &str) -> bool {
    let path = path.to_ascii_lowercase().replace("%2e", ".");
    path.contains("%2f") || path.contains("%5c") || path.split('/').any(|part| part == "..")
}

/// Returns the address behind the part of a `/proxy/` address after that word, or none for one that the page never needs.
pub fn target(host_and_path: &str) -> Option<String> {
    let url = format!("https://{host_and_path}");
    let uri: Uri = url.parse().ok()?;
    let is_prices = uri.authority()?.as_str() == PRICE_HOST
        && uri.path() != SWITCH_FILE
        && uri.query().is_none();
    let folder = if is_prices { PRICE_FOLDER } else { trade_folder(&uri)? };
    (uri.path().starts_with(folder) && !leaves_folder(uri.path())).then_some(url)
}

/// Returns whether a site may set a cookie for a domain: its own or a parent, but not a whole ending such as `com`.
pub fn may_set_domain(host: &str, domain: &str) -> bool {
    let domain = domain.to_ascii_lowercase();
    domain.contains('.')
        && host.strip_suffix(&*domain).is_some_and(|rest| rest.is_empty() || rest.ends_with('.'))
}

/// Returns whether a browser sends a cookie to an `https` address: same domain or a parent of it, and same folder.
pub fn is_cookie_for(cookie: &Cookie, url: &str) -> bool {
    let Ok(uri) = url.parse::<Uri>() else { return false };
    let host = uri.host().unwrap_or_default();
    let is_host = cookie.domain().is_some_and(|domain| {
        host.strip_suffix(domain).is_some_and(|rest| rest.is_empty() || rest.ends_with('.'))
    });
    let folder = cookie.path().unwrap_or("/");
    let is_folder = uri
        .path()
        .strip_prefix(folder)
        .is_some_and(|rest| rest.is_empty() || rest.starts_with('/') || folder.ends_with('/'));
    is_host && is_folder
}

pub struct Answer {
    pub response: Response<Vec<u8>>,
    /// The `Set-Cookie` lines of a trade site.
    pub cookies: Vec<String>,
}

pub fn agent() -> ureq::Agent {
    ureq::Agent::config_builder()
        .http_status_as_error(false)
        // A redirect can lead to another host, which must not get the cookies
        .max_redirects(0)
        .timeout_global(Some(Duration::from_secs(30)))
        .user_agent(USER_AGENT)
        .build()
        .into()
}

/// Sends a request with the cookies of its trade site.
pub fn send(
    agent: &ureq::Agent,
    request: &Request<Vec<u8>>,
    target: &str,
    cookies: &str,
) -> Result<Answer, ureq::Error> {
    let mut remote = Request::builder().method(request.method()).uri(target);
    for name in [header::ACCEPT, header::ACCEPT_LANGUAGE, header::CONTENT_TYPE] {
        if let Some(value) = request.headers().get(&name) {
            remote = remote.header(name, value);
        }
    }
    if !cookies.is_empty() {
        remote = remote.header(header::COOKIE, cookies);
    }
    let has_body = *request.method() == Method::POST;
    let mut answer = if has_body {
        agent.run(remote.body(request.body().as_slice())?)?
    } else {
        agent.run(remote.body(())?)?
    };
    let body = answer.body_mut().with_config().limit(MAX_RESPONSE_BYTES).read_to_vec()?;
    let is_trade = is_trade_site(target);
    let cookies = set_cookies(answer.headers()).filter(|_| is_trade).collect();
    let mut response = Response::new(body);
    *response.status_mut() = answer.status();
    // A page follows a redirect of its own host, which then has no such file
    if answer.status().is_redirection() {
        *response.status_mut() = StatusCode::BAD_GATEWAY;
    }
    *response.headers_mut() = page_headers(answer.headers());
    Ok(Answer { response, cookies })
}

fn set_cookies(headers: &HeaderMap) -> impl Iterator<Item = String> {
    let lines = headers.get_all(header::SET_COOKIE).iter();
    lines.filter_map(|line| line.to_str().ok()).map(str::to_owned)
}

/// Leaves out the cookies, which belong to the remote host, and the headers of the encoding that is already undone.
fn page_headers(headers: &HeaderMap) -> HeaderMap {
    let mut kept = headers.clone();
    for name in [
        header::SET_COOKIE,
        header::CONTENT_ENCODING,
        header::CONTENT_LENGTH,
        header::TRANSFER_ENCODING,
        header::CONNECTION,
    ] {
        kept.remove(name);
    }
    kept
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_site_sets_cookies_only_for_its_own_domain() {
        assert!(may_set_domain("www.pathofexile.com", "pathofexile.com"));
        assert!(may_set_domain("www.pathofexile.com", "WWW.pathofexile.com"));
        for other in ["com", "exile.com", "jp.pathofexile.com", "poe.kakaogames.com"] {
            assert!(!may_set_domain("www.pathofexile.com", other), "{other}");
        }
    }

    #[test]
    fn reaches_only_known_hosts() {
        let search = "www.pathofexile.com/api/trade2/search?q=%7B%22a%22%7D";
        assert_eq!(target(search), Some(format!("https://{search}")));
        assert!(target("kalandra.ashoal.com/prices/x.json").is_some());
        assert!(target("pathofexile2.com/api/trade/search/poe2/Standard").is_some());
        for wrong in [
            "pathofexile2.com/account",
            "pathofexile2.com/api/trade2/search",
            "www.pathofexile2.com/api/trade/search",
            "www.pathofexile.com/my-account",
            "www.pathofexile.com/api/trade2/../../my-account",
            "www.pathofexile.com/api/trade2/%2E%2e/my-account",
            "www.pathofexile.com/api/trade2/..%2fmy-account",
            "example.com/",
            "www.pathofexile.com.example.com/",
            "www.pathofexile.com@example.com/",
            "example.com@www.pathofexile.com/",
            "www.pathofexile.com:8080/",
            "",
            "kalandra.ashoal.com/",
            "kalandra.ashoal.com/api/v1/me",
            "kalandra.ashoal.com/prices/switches.json",
            "kalandra.ashoal.com/prices/standard.json?id=1",
        ] {
            assert_eq!(target(wrong), None, "{wrong}");
        }
        assert!(is_trade_site("https://www.pathofexile.com/trade2"));
        assert!(is_trade_site("https://pathofexile2.com/trade/search/poe2/Standard"));
        assert!(!is_trade_site("http://www.pathofexile.com/trade2"));
        assert!(!is_trade_site("https://pathofexile2.com.example.com/trade"));
        assert!(!is_trade_site("https://kalandra.ashoal.com/"));
    }

    #[test]
    fn knows_the_link_of_a_search() {
        // As the bridge sends it, with the spaces and quotes encoded
        let link = "https://www.pathofexile.com/trade2/search/poe2/Rise%20of%20It?q={%22query%22:{%22a%22:[1]}}";
        assert!(is_trade_site(link));
    }

    #[test]
    fn sends_cookies_as_a_browser_does() {
        let url = "https://www.pathofexile.com/api/trade2/search";
        for (line, is_sent) in [
            ("a=b; Domain=.pathofexile.com; Path=/", true),
            ("a=b; Domain=www.pathofexile.com; Path=/api", true),
            ("a=b; Domain=www.pathofexile.com; Path=/ap", false),
            ("a=b; Domain=ru.pathofexile.com; Path=/", false),
            ("a=b; Domain=exile.com; Path=/", false),
        ] {
            assert_eq!(is_cookie_for(&Cookie::parse(line).unwrap(), url), is_sent, "{line}");
        }
    }

    #[test]
    #[ignore = "needs the network"]
    fn reaches_the_price_server() {
        let request = Request::get("/").body(Vec::new()).unwrap();
        let target = target("kalandra.ashoal.com/prices/standard.json").unwrap();
        let answer = send(&agent(), &request, &target, "").unwrap();
        assert_eq!(answer.response.status(), StatusCode::OK);
    }

    #[test]
    fn keeps_cookies_from_the_page() {
        let mut headers = HeaderMap::new();
        headers.insert(header::SET_COOKIE, "a=b".parse().unwrap());
        headers.insert("x-rate-limit-ip", "8:10:60".parse().unwrap());
        let kept = page_headers(&headers);
        assert!(kept.get(header::SET_COOKIE).is_none());
        assert!(kept.get("x-rate-limit-ip").is_some());
        assert_eq!(set_cookies(&headers).collect::<Vec<_>>(), ["a=b"]);
    }
}
