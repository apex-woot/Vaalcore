---
title: Widgets
---

The overlay is the window Kalandra shows over Path of Exile 2. A widget is one panel in the overlay, such as a
stopwatch or a list of stash searches. This page explains how to open the overlay, what the main button bar does,
and how to move, edit, hide and delete widgets. The last section lists the page of each widget.

## Open and close the overlay

Press the overlay hotkey while the game window is active. It is `Shift + Space` by default, and you can change it
in Settings, `Hotkeys`, `Overlay`. While the overlay is open, it gets your mouse clicks and key presses. By default,
a light grey tint then covers the screen.

To return to the game, do one of these:

- Press the overlay hotkey again.
- Press `Escape` or `Ctrl + W`.
- Click the empty area of the overlay. This works while `Clicking on the background focuses the game` is checked in
  Settings, `General`, which is the default.

If you go to another program without closing the overlay, it opens again as you left it when you come back to the game.

## The main button bar

The main button bar is the widget in the top left corner of the overlay.

![The main button bar with the cog, magnifier, XP, Map rolling, Dump sorting and Cheat sheets buttons](/reference-images/mainWidget.png)

- **A button for each hidden widget.** Click it to show that widget. The button shows the widget title or an icon:
  the cog opens the [Settings window](/settings), the magnifier shows Item search, `XP` shows the
  [XP tracker](/xp-tracker) while `Allow reading of Client.txt file` is checked in Settings, the scroll shows the
  [Build guide](#build-guide), the book shows the
  Library widget while the experimental Item Data Collection feature is on, and the tags icon shows
  [Stash prices](/stash-prices) while it and `Enable price overlay` are checked. A widget with no title
  shows `#` and a number.
- **The three dots.** Hover over them to show the `add widget…` menu, then click a name to add a new widget of that
  type: `Stopwatch`, `Stash search`, `Image strip` or `Notepad`. You can add any number of each. The other widgets
  exist once and cannot be added.
- **`Price check (Ctrl + V)`.** Paste item text into this box to price check it, for example text that you copied
  from the game earlier and saved.

A shown widget has no button in the bar, so to close it, use its `hide` button. To change this, turn on
`Keep active widget buttons visible` in Settings, `General`. The bar then also has buttons for the shown
widgets. The button of a shown widget has a lighter border, and clicking it hides the widget.

## Widget buttons

Hover over a widget to show its buttons. Not every widget has all three:

| Widget | Buttons |
| --- | --- |
| Stash search, Image strip, Notepad | `hide`, `edit`, `delete` |
| Stopwatch | `edit`, `delete` |
| XP tracker, Library, Stash prices, Item info, Map check | `hide`, `edit` |
| Item search, Build guide | `hide` |
| Main button bar, Price check, Settings window | none |

### Move

Drag a widget by its title bar to move it. It stays whole on the screen. The main button bar, the
[Settings window](/settings) and the [price check](/price-check#title-bar) window move the same way. Item info and Map check have no title bar,
since they open beside the item.

The XP tracker and the stopwatch can stay on screen over the game, and their title bar shows only while the overlay is open.

Kalandra stores the position of a widget and of the bar as a share of the game window's width and height, so a widget keeps its place when the
window size changes.

### Edit

Click `edit` to change a widget. Image strip and Notepad change in place: they show their
fields in the widget, and you click `edit` again to finish. The other widgets open the Settings window, and a change
applies when you click `Save`.

![A widget with its buttons, with the mouse over edit](/reference-images/WidgetEdit.png)

### Hide

Click `hide` to hide the widget. To show it again, click its button in the main button bar.

![A stash search widget with the mouse over hide](/reference-images/HideWidget.png)

![The main button bar with the Map rolling button circled](/reference-images/hiddenWidget.png)

### Delete

Press and hold `delete` for one second. The button fills with red while you hold it, and releasing it earlier
cancels the delete. Deleting removes the widget with its settings and hotkeys, and it cannot be undone. A preset
widget, such as `Map rolling`, does not come back after you delete it.

![A stopwatch with the mouse over delete](/reference-images/StopwatchDelete.png)

## Which widgets stay on screen

Most widgets close with the overlay and come back when you open it again. These do not:

- The XP tracker stays on screen over the game while it is shown.
- A stopwatch stays on screen while it runs, or while it holds a paused time of one second or more.
- The Library widget stays on screen while a session runs.

Price check, Item info, Map check and [Ask AI](#ask-ai) open and close with their own hotkeys.

## Hotkeys

Stash searches, stopwatches and [Chat commands](/chat-commands) have hotkeys.
[Settings](/settings#hotkeys) lists the rules that every hotkey follows, such as the keys that Kalandra does not
register because it presses them itself to copy items and to type into the game.

## Build guide

The Build guide shows a build from a guide site over the game: its gear, its gems and its passive tree. It reads the
`.build` file of the game's own Build Planner.

1. Download the build file of the guide. On Mobalytics, it is the `Download Build File` button in
   `Build Planner Export`. Maxroll and poe.ninja have these files too.
2. Open the overlay and click the scroll in the main button bar.
3. Click `Open build file` and choose the file.

`Level` hides everything that the guide has for another level. It follows your level ups while
`Allow reading of Client.txt file` is checked in Settings. A unique is orange, and a click on it checks its price.
Point at a passive on the tree to read what it does. For a guide with
passives for each weapon set, buttons above the tree choose the set. A guide for an older version of the game can have passives that no
longer exist, and the widget then says how many it left out.

## Ask AI

Only Vaalcore has this chat. Point at any item and press `Ctrl + Alt + Y` to ask an AI what to do with it, how to
craft it or what it is worth. On a Mac, hold `Ctrl + Alt` and click with the middle mouse button. The [price check](/price-check#ask-ai) opens the same chat with its listings.

You need your own Claude or ChatGPT account, and its program on your computer:

- **Claude.** Install [Claude Code](https://claude.com/claude-code), run `claude` in a terminal and sign in.
- **ChatGPT.** Install the [Codex CLI](https://github.com/openai/codex), run `codex` in a terminal and sign in.
  Vaalcore always asks the model `gpt-6.1-terra`, so your account needs access to it.

Vaalcore starts that program for each question. The account that the program is signed in to pays for it: a question
counts toward the limits of a plan, and costs money with an API account. Vaalcore does not see your login. The
program sends your question, the item text and the prices to Anthropic (Claude) or OpenAI (ChatGPT). It can search
the web, but it cannot read your files or run commands.

An answer can take up to a minute, and Vaalcore stops waiting after two. Only one question runs at a time, so a new
one stops the one before it. It also stops when you close the window or click into the game: open the same item again
and click `Try again`. You can ask more about the same item. The chat is gone when you ask about another item, click
the eraser or quit the app. An AI can be wrong, so check a price before you sell something expensive.

The hotkey is not set when you already used its default for something else. Change it in Settings, **Hotkeys**,
and the AI in Settings, **Ask AI** or in the chat.

## Widget pages

- [Price check](/price-check), [Item info](/item-info) and [Map check](/map-check) open when you press their
  hotkeys over an item.
- [Stash search](/stash-search) types saved searches into the stash search box.
- [Stash prices](/stash-prices) prices the items in a public stash tab of yours.
- [XP tracker](/xp-tracker) shows your experience multiplier while you level.
- [Extra widgets](/extra-widgets) covers the image strip, stopwatch, notepad and item search.
- [Item data](/item-data) covers the Library widget of the experimental Item Data Collection feature.
