# Architecture

Blood owns the notes, the database, the keys and everything drawn around the editor. The editor is a native `NSTextView` placed inside Blood's window, because Blood 0.0.26 doesn't connect its own multi-line editor to the keyboard.

```mermaid
flowchart LR
    Keys[Keys, menus, menu bar] --> Host[notes_host.m]
    Host -- messages --> App[app.blood]
    View[view.blood] -- messages --> App
    App --> State[(State)]
    State --> View
    App -- text, focus, calendar --> Host
    App --> Model[model.blood] --> Store[store.blood] --> DB[(ichor.db)]
```

Every action is a message. `handle` in `app.blood` reads the editor's text, `update` changes the state, and `view.blood` draws the state. Calls that change the native side are collected during the update and run after it.

## Files

| File | Contents |
|---|---|
| `src/app.blood` | Messages, updates and startup |
| `src/model.blood` | Notes, dates, saving and loading |
| `src/store.blood`, `native/sqlite_shim.c` | The database: tables, upgrades, import, history and export |
| `src/view.blood` | Header, footer, note browser, search, goals and settings |
| `src/search.blood` | Fuzzy search and tags |
| `src/tags.blood` | Which tags to suggest |
| `src/goals.blood` | Goals: reading, counting and logging them |
| `src/keys.blood` | Commands, their keys and `settings.json` |
| `src/host.blood`, `native/notes_host.m` | The native editor, Markdown styling, calendar, menus, focus mode and global keys |
| `native/secrets.h` | Finds keys, passwords and recovery codes in pasted text |
| `src/live.blood`, `native/live_loader.c`, `scripts/dev.py` | Live reload |
| `resources/`, `scripts/icon.py` | What goes in the app bundle, and the icon |
| `demo/` | Records the README's images |

## Data

A note's Markdown is the original. The `tasks` table is rebuilt from it on every save, and tags are read from the text when needed. Goals and their logs are the only things not written in a note. A pasted picture is a file in `images`, named after a hash of its contents, and the note refers to it as `![](images/….png)`. The [guide](guide.md#where-notes-are-stored) lists the tables.

`PRAGMA user_version` holds the schema version. Ichor upgrades older databases when it opens them, and refuses newer ones so they aren't damaged.

## Things that must match

- `default_bindings` in `keys.blood` and `kActions` in `notes_host.m` list the same commands in the same order.
- `kSecret` in `secrets.h` and `without_secrets` in `model.blood` read the same `||hidden||` text.
- The `CMD_` ids in `host.blood` match the enum in `notes_host.m`.
- The colors at the top of `view.blood` match `kLook` in `notes_host.m`.
- The menu bar drop is `drop_icon` in `notes_host.m`. The app icon's pixels are in `scripts/icon.py`.

## Add a command

1. Add a message in `app.blood` and handle it in `update`.
2. Add its key at the same position in `default_bindings` and `kActions`. It then appears in settings.
3. Add it to the menu in `notes_host.m` if it belongs there.
4. Test it in `tests/app_tests.blood`, and add it to the [guide](guide.md#keys).

## Speed

Measured with release builds on an Apple Silicon Mac in December 2026:

| | |
|---|---|
| A key press in a 200-line note | 0.3 ms |
| A key press in a 4,000-line note | 2.1 ms |
| Searching 40,000 lines | 4 to 41 ms, depending on the words |
| Launch | About 0.2 s |
| Memory with 1,000 notes | About 28 MB |
