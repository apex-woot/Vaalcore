# ![Vaal Orb](./renderer/public/icon.png) Vaalcore

[![license: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-3b82f6)](LICENSE)

A Path of Exile 2 overlay for price checking items, with widgets for maps, stash search, XP tracking and more. It is a
small native program in Rust for macOS, Windows and Linux, made for the native Mac game.

Vaalcore is a fork of [Kalandra](https://github.com/davidcristian/Kalandra) by davidcristian. It shows Kalandra's page
without Electron. Kalandra continues [Exiled Exchange 2](https://github.com/Kvan7/Exiled-Exchange-2) by Kvan7, which is
a fork of [Awakened PoE Trade](https://github.com/SnosMe/awakened-poe-trade) by SnosMe.

[host/README.md](host/README.md) tells how to build and start it, and what it does not have. For those parts, use
Kalandra itself, such as `Kalandra-Setup-0.27.3.exe` from its
[releases](https://github.com/davidcristian/Kalandra/releases).

## Highlights

### Estimated value

A price check estimates the value of any item, rares included. Vaalcore works out one price, a range and how reliable
they are from the listings the search already got, leaves out likely price fixing, and for a rare turns on the stats
that set its price, so the search finds items that sell for the same reasons as yours. It is on by default:
[how it works](https://davidcristian.github.io/Kalandra/suggested-price).

![A price check of a rare item, with the estimated value line above the listings](./docs/reference-images/SuggestedPrice.png)

### Build guide

Vaalcore shows the gear, gems and passive tree of a guide over the game. Download the guide's build file, which is the
`Download Build File` button on Mobalytics, then click the scroll in the overlay's button bar and open the file. Set
your level to see only what the guide has for it. Click a unique to check its price.
[More about it](./docs/widgets.md#build-guide).

### Craft help

Beside the price check of an item that you can craft on, `Craft help` lists the orbs that you can use next with their
prices, and the modifiers that the item can still get at its item level. [More about it](./docs/price-check.md#craft-help).

### More frames per second on a Mac

`Start Path of Exile 2 with Boost` in the menu of the icon starts the native Mac game with PoE2 Mac Boost. Boost runs its
own code inside the game, which the terms of use of the game forbid, so you can get banned for it. It is off unless you
start the game this way. [Read this first](./host/README.md#start-the-game-with-boost).

## Moving from Kalandra

Vaalcore uses the settings folder of Kalandra, so your settings are there at the first start. Do not run both at once.

## Tool showcase

| Gem                                                | Rare                                                 | Unique                                                   | Currency                                                     |
| -------------------------------------------------- | ---------------------------------------------------- | -------------------------------------------------------- | ------------------------------------------------------------ |
| ![Gem Check](./docs/reference-images/GemCheck.png) | ![Rare Check](./docs/reference-images/RareCheck.png) | ![Unique Check](./docs/reference-images/UniqueCheck.png) | ![Currency Check](./docs/reference-images/CurrencyCheck.png) |

### Development

See [DEVELOPING.md](./DEVELOPING.md) to run and build the app, and [docs/dev/](./docs/dev/index.md) for the
architecture, the decisions and the module docs. The rules every change follows are in [AGENTS.md](./AGENTS.md).

### Acknowledgments

- [PoE2 Mac Boost](https://github.com/Hoipang/poe2-mac-boost) by Hoipang, whose code is in `boost/`
- [Kalandra](https://github.com/davidcristian/Kalandra)
- [Exiled Exchange 2](https://github.com/Kvan7/Exiled-Exchange-2)
- [awakened-poe-trade](https://github.com/SnosMe/awakened-poe-trade)
- [libuiohook](https://github.com/kwhat/libuiohook)
- [poe.ninja](https://poe.ninja/)
- [RePoE for Path of Exile 2](https://github.com/repoe-fork/poe2), whose export of the game data the build guide and
  craft help use

![graph](https://i.imgur.com/MATqhv7.png)

## License

Vaalcore is licensed under the [GNU Affero General Public License v3.0](LICENSE). It contains code from Awakened
PoE Trade and Exiled Exchange 2 under the [MIT License](LICENSES/MIT.txt). The code in `boost/` is PoE2 Mac Boost under
its own MIT License, `boost/LICENSE`.
