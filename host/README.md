# host/: Vaalcore, the app without Electron

A Rust program that shows the page of `app/renderer/` over the game with the web view of the system: WebKit on a Mac,
WebView2 on Windows and WebKitGTK on Linux. It does the work of `app/main/` and keeps its settings in the `kalandra`
folder of the Electron app, so both apps use the same `config.json`.

## Build

You need [Rust](https://rustup.rs) and Node 24. On Linux, also install the development packages of WebKitGTK 4.1,
Ayatana AppIndicator and libxdo. On a Mac, also install the command line tools of Xcode (`xcode-select --install`).

```sh
host/package.sh
```

It writes `host/dist/Vaalcore.app` on a Mac and the folder `host/dist/Vaalcore` elsewhere. Each system builds its own
package. `cargo test` in `host/` runs the tests. The version in `Cargo.toml` is only for this app, so it can differ from
the one in `app/main/package.json`.

## First start on a Mac

Turn Vaalcore on in System Settings, Privacy & Security, Accessibility. Without it macOS drops the key presses that
copy an item, and a middle click cannot be a hotkey. The menu bar icon shows `!` until then, and the app works as soon as the permission is on. If the
Electron app is also installed, quit it first, since only one program can hold a hotkey.

The app finds the log of the Mac game by itself.

## Settings

"Settings..." in the menu of the icon opens all settings, also without the game.
The page "Config file" there edits `config.json` as text, for values without a control.

A setting or a hotkey that the app cannot read is left out, and the rest works. The log names it in an `error [Config]`
line.

Before a new version changes the form of a saved config, the app copies the old file to
`config-before-upgrade-<time>.json` beside it, since an older version cannot read the new one. To go back to the older
version:

1. Choose "Open Config Folder" in the menu of the icon, and then quit the app.
2. That folder is `kalandra` in `~/Library/Application Support` on a Mac, in `%APPDATA%` on Windows and in `~/.config` on
   Linux.
3. In its folder `apt-data`, rename `config.json`, and copy `config-before-upgrade-<time>.json` to `config.json`. With
   more than one copy, take the one with the highest number.
4. Start the older version. It has the settings from before the upgrade, without later changes.

A `config.json` that is no config, such as one that another program cut off, stays as `config-broken-<time>.json`. When a
save fails, the Settings window says why, and the app saves the settings again when the overlay closes.

## Start the game with Boost

On a Mac, "Start Path of Exile 2 with Boost" in the menu of the icon starts the game with PoE2 Mac Boost, for more
frames per second. It is for Macs with Apple silicon and the client from the game's own site, not for Steam. Quit the
game first. Start the game in the usual way to play without it.

**You can get banned for this.** Boost loads its own code into the running game, and the terms of use of Grinding Gear
Games forbid changes to the game client. It changes how the game gives work to the graphics chip. It does not play for
you and shows nothing that the game hides, but nobody can promise that this is safe for your account. Vaalcore never
starts the game with Boost by itself.

- Boost is part of `Vaalcore.app`, so no other app is needed.
- It changes one file of the game: on a Mac with a notch, the height of the picture in the game's config.
- Its log is `~/Library/Logs/poe2-mac-boost.log`. Its settings are in
  `~/Library/Application Support/poe2-mac-boost/settings.json`, and without that file every part is on.
- The game keeps running when you quit Vaalcore. Quit the game before you replace or move `Vaalcore.app`. If the game
  restarts after an update and the library is no longer at its place, it starts without Boost.

The code in `boost/` came from [poe2-mac-boost-standalone](https://github.com/apex-woot/poe2-mac-boost-standalone),
a fork of [PoE2 Mac Boost](https://github.com/Hoipang/poe2-mac-boost) by Hoipang under the MIT License. Change it in
`boost/` ([ADR-0026](../docs/dev/adr/ADR-0026-boost-is-part-of-the-mac-app.md)).

## Start with the game

Turn on "Start Vaalcore when Path of Exile 2 starts" in Settings, General. At each login the system then starts the
program with `--wait-for-game`. That watcher takes about 2.5 MB, has no page, and opens the app each time the game
starts. It is a launch agent on a Mac, a `Run` value in the registry on Windows, and a file in `~/.config/autostart` on
Linux. On a Mac it knows only the native game. Elsewhere it looks for a window with the title "Path of Exile 2".

After you move the app, open it once, so that the system gets the new place.

## Ask AI

The chat about an item starts the user's own `claude` or `codex` program for each question, so each user needs one of
them installed and signed in. The app looks for it in the folders of `PATH` and in `~/.local/bin`, and on a Mac also in
`/opt/homebrew/bin` and `/usr/local/bin`. The program can only search the web
([ADR-0025](../docs/dev/adr/ADR-0025-ask-the-users-own-ai-program.md)).

## What it does not have

- What needs a picture of the game on Windows: Expedition prices, the check of a currency flip, and the price of a whole
  stash tab at once. Stash and Ritual prices work with a click on each item.
- Kalandra's account, shared price checks and browser extension. The page hides their settings, and the app sends
  nothing to Kalandra's website but the request for the price file of a league.
- The appraiser, which prices items without a click. Kalandra can turn it off for everybody through a file on its
  server, and Vaalcore does not ask for that file ([ADR-0018](../docs/dev/adr/ADR-0018-appraiser-can-be-removed.md)).
- Updates by itself, the Library widget, which records items, and the log of all key presses. The page hides their
  settings and keeps what is saved.
- The switches for valuable and trash items on the page "Stash prices". An item that you click always shows its price or
  the mark for trash.
- The delay before the first look at the clipboard, on a Mac and on Windows. The system tells the app when the game has
  copied an item.
- The status of a page that fails in the built-in browser. The site's own error page shows instead.

On Linux the overlay needs X11 or XWayland, in which the game runs too.

## Layout

- `src/app.rs` connects everything on one thread, and `src/overlay.rs` decides who has the input.
- `src/page.rs` answers the page's requests without a local server, and `src/bridge.js` gives the page its socket.
- `src/messages.rs` reads the messages of the page. `src/contract.json` has an example of each one. The page's test
  `app/renderer/specs/web/host-contract.test.ts` writes it, and the tests here read it
  ([ipc.md](../docs/dev/modules/ipc.md#invariants)).
- `src/assistant.rs` starts the AI program and reads its answer.
- `package.sh` builds the launcher and the library of `../boost` into the Mac app, and `src/menu.rs` shows the menu item
  only when the launcher is there. A run without a bundle does not have it.
- `src/platform/` has one module per system, all with the same functions. Only the Mac's `middle_click.rs` takes clicks from
  the game: those with the exact keys of a hotkey, while the hotkeys are on.
