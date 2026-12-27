# host/: Kalandra without Electron

A Rust program that shows the page of `renderer/` over the game with the web view of the system: WebKit on a Mac,
WebView2 on Windows and WebKitGTK on Linux. It does the work of `main/` and keeps its settings in the same folder, so
both apps use the same `config.json`.

## Build

You need [Rust](https://rustup.rs) and Node 24. On Linux, also install the development packages of WebKitGTK 4.1,
Ayatana AppIndicator and libxdo.

```sh
host/package.sh
```

It writes `host/dist/Kalandra.app` on a Mac and the folder `host/dist/Kalandra` elsewhere. Each system builds its own
package. `cargo test` in `host/` runs the tests.

## First start on a Mac

Turn Kalandra on in System Settings, Privacy & Security, Accessibility. Without it macOS drops the key presses that
copy an item. The menu bar icon shows `!` until then, and the app works as soon as the permission is on. If the
Electron app is also installed, quit it first, since only one program can hold a hotkey.

The app finds the log and the config of the Mac game by itself.

## What it does not have

- The prices that read the screen on Windows: stash, expedition and ritual prices.
- Updates by itself, and the collection of item data.
- The status of a page that fails in the built-in browser. The site's own error page shows instead.

On Linux the overlay needs X11 or XWayland, in which the game runs too.

## Layout

- `src/app.rs` connects everything on one thread, and `src/overlay.rs` decides who has the input.
- `src/page.rs` answers the page's requests without a local server, and `src/bridge.js` gives the page its socket.
- `src/platform/` has one module per system, all with the same functions.
