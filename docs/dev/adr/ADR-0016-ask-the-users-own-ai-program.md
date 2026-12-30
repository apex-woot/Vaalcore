# ADR-0016: Vaalcore asks the user's own AI program about an item

**Status:** Accepted (2026-12-29)

## Context

A player wants to ask Claude or ChatGPT about the item on the screen: whether a price is right, what to do with the
item and how to craft it. Both need an account. With an API key in the app, the app would have to store a secret. Many
players already have a plan, and Claude Code and the Codex CLI can sign in with that plan.

## Decision

**1. The host starts the program that the user installed and signed in to**, `claude` or `codex`, once for each
question (`host/src/assistant.rs`). Vaalcore never reads, stores or sends a login or a key, and it does not change the
program. The question is billed to the account that the program is signed in to, which can be a plan or an API account.
Vaalcore does not check which. It removes the variables with API keys from the program's environment, so that a key
for other work does not pay in place of that account. Reason: the login stays with the program that owns it.

**2. The program can search the web, and nothing else.** It gets no shell, no file tool, no connector, no plugin and
none of the user's own instructions, and it runs in an empty folder that the host then deletes. Reason: the text of an
item and of a web page can hold instructions, and they must not reach the user's files.

**3. A question sends only what the chat needs:** the instructions with the league and today's date, the text of the
item, the prices and the listings on the screen, the crafting data of the app, and the messages of this chat. The
names of sellers and characters are not in it, since those players did not agree to it. The program sends the question
to Anthropic (Claude) or OpenAI (ChatGPT).

**4. Nothing is asked without a click or `Enter`, and nothing is kept.** The chat is only in memory. The log has the
name of the program and a short reason for a failure, never the question, the answer or the item.

**5. The feature is only in the app of `host/`.** The page shows it when `vaalcoreHost` exists. Reason: the Electron
app has no code that starts the program.

## Consequences

- Each user needs one of the two programs, installed and signed in to their own account. The chat says what is missing.
- The flags in `assistant.rs` belong to the programs, and a new version can change them. Codex stops with an error
  when it does not know a feature that a flag turns off. After an update of a program, ask it to list its tools with
  the ignored test `asks_a_real_program`.
- `assistant.rs` sets the ChatGPT model, `gpt-6.1-terra` in Fast mode, for a faster answer than from the default model
  of Codex. An account without that model gets an error. Change the name there when OpenAI retires the model.
- Codex still offers the model a tool that edits files, `apply_patch`. The read-only sandbox refuses each edit.
- One question runs at a time, and the newest one wins. The page gives each question a higher id than the last, so the
  host needs only the lowest id that may still run, and the requests can arrive in any order.
- The thread that starts a program is the only one that ends it: after 120 seconds, for a newer question, and when the
  page or the end of Vaalcore stops the question. A crash of Vaalcore leaves the program running until it has its
  answer.
- The page stops a question when the user clears the chat, closes the chat or its window, or checks another item. A
  click into the game closes the window too, since it then opens again only for a new check. The question stays in the
  chat, and a check of the same item shows it with a button to ask it again. A window that only turns invisible keeps
  its question, as while the user holds `Alt`, since it comes back by itself. A chat behind the built-in browser keeps
  it too.

## Alternatives rejected

- **An API key in the settings.** The config file would hold a secret.
- **The login of the program, read by Vaalcore.** It belongs to the program, and its use elsewhere can break the terms
  of the provider.
- **A server of the project between the app and the provider.** It would see every question, and someone would have to
  pay for it.

## Related

- [Widgets module](../modules/renderer-widgets.md): the chat widget.
- [Price check](../../price-check.md#ask-ai) and [Widgets](../../widgets.md#ask-ai): the user pages.
- [ADR-0009](ADR-0009-local-server-accepts-only-its-own-page.md): the header that a request of the page needs.
