# ADR-0017: Boost is part of the Mac app

**Status:** Accepted (2026-12-29)

## Context

The native Mac client of Path of Exile 2 has fewer frames per second than the Mac can give.
[PoE2 Mac Boost](https://github.com/Hoipang/poe2-mac-boost) by Hoipang, under the MIT License, is a library that runs
inside the game and changes how the game gives work to the graphics chip.
[poe2-mac-boost-standalone](https://github.com/apex-woot/poe2-mac-boost-standalone) is a fork of it with a launcher for
the client from the game's own site. As a separate app, it is a second thing to build, install and update.

## Decision

**1. `boost/` holds the source of the fork, added with `git subtree add --squash`.** The folder is never edited here. A
change is made in the fork and comes in with `git subtree pull --prefix boost --squash`. Reason: a checkout has all the
code that the app is built from, and each update is one commit that can be read and reverted.

**2. `host/package.sh` builds the library and the launcher on a Mac and puts them in `Vaalcore.app`.** The build fails
when one of them does not build. Both get the same signature as the app. The build does not use the installer or the
Steam parts of the folder. Reason: an app without Boost must not look like a finished one.

**3. Only a click starts the game with Boost.** The menu item "Start Path of Exile 2 with Boost" runs the launcher,
which asks the system to open the game with the library in `DYLD_INSERT_LIBRARIES`. No setting does it at login, and
Vaalcore does not add the library to a game that already runs. Reason: the user takes a risk, so the user decides each
time.

**4. The user takes the risk of a ban, and the user docs say so in plain words.** Boost runs its own code inside the
game and replaces some of its graphics calls. On a Mac with a notch it also changes the height of the picture in the
game's config. The terms of use of Grinding Gear Games forbid changes to the client. Boost sends no input and no network
traffic, and shows nothing that the game hides, but that is no permission.

**5. `boost/` keeps its MIT License.** `boost/LICENSE` stays unchanged, the app has a copy in
`Contents/Resources/LICENSES/poe2-mac-boost.txt`, and the README names the project. The MIT License allows its code in
an app under the AGPL v3 ([ADR-0002](ADR-0002-agpl-with-mit-notice.md)).

**6. The repo's own rules do not apply to `boost/`.** The pre-commit hooks and the checks of `scripts/` skip it. Reason:
a change to follow them would conflict with each update.

## Consequences

- The game is not a child of Vaalcore, so it keeps running when Vaalcore ends.
- The library finds its own place again when the game restarts itself after an update. When the file is gone or moved,
  the game starts without Boost. No real update of the game has tested this yet.
- A new `Vaalcore.app` in place of the old one does not touch a running game, since the system keeps the old file for
  it. A copy that writes into the old library file can crash the game, so the docs say to quit the game first.
- The library is only for Apple silicon. An update of the game can stop a part of Boost, and then the fix comes from the
  fork.
- The Electron app does not have Boost.
- A link in a markdown file to a file in `boost/` fails the link check. Write the path as code, or link to GitHub.

## Alternatives rejected

- **A git submodule.** A clone without `--recurse-submodules` does not build, and the source goes away with the other
  repo.
- **A download of a built library in `package.sh`.** The app would hold a program that nobody can check against its
  source.
- **A menu item that opens a separate app.** The user must still build, install and update two apps.
- **Rust code in the host for the launcher.** The C launcher is tested in the fork, and a second one would need the same
  fixes twice.

## Related

- [ADR-0002](ADR-0002-agpl-with-mit-notice.md): the licenses.
- [host/README.md](../../../host/README.md#start-the-game-with-boost): how to use it, and the risk.
- [FAQ](../../faq.md#is-kalandra-approved-by-grinding-gear-games-can-i-get-banned-for-using-it): the risk for users.
