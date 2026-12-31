<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Ichor's icon: a golden drop in pixel art">
</p>

<h1 align="center">Ichor</h1>

<p align="center">
  Fast, keyboard-first notes for macOS, in a floating window that looks like a terminal.<br>
  Tasks, due dates, tags and habits live in the text, and everything stays on your Mac.
</p>

<p align="center">
  <a href="https://github.com/RajinH/ichor-notes/actions/workflows/ci.yml"><img src="https://github.com/RajinH/ichor-notes/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="https://github.com/RajinH/ichor-notes/releases/latest"><img src="https://img.shields.io/github/v/release/RajinH/ichor-notes?color=ffb347" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-ffb347" alt="MIT license"></a>
</p>

<p align="center">
  <img src="docs/images/today.png" width="640" alt="A daily note with a checklist, due dates, tags, a quote and links">
</p>

Press ⌃⌥N in any app and your note is there, right where you left it. Press it again and it's gone.

```sh
brew tap rajinh/ichor https://github.com/RajinH/ichor-notes
brew install --cask rajinh/ichor/ichor
```

macOS blocks the first launch, so [approve it once](#opening-it-the-first-time). You can also [download it](#install) without Homebrew.

## See it work

### Plan a release without leaving the keyboard

Markdown is styled as you type. `@fri` becomes a due date, `@mara` becomes a tag, and a pasted link is named after its ticket.

<p align="center"><img src="docs/images/capture.gif" width="640" alt="Typing a release checklist with a due date, a tag and a Linear link, then ticking an item off"></p>

### Paste screenshots into notes

⌘V puts a picture on its own line. Drag its edge to resize it. Under a task, it moves with the task.

<p align="center"><img src="docs/images/paste.gif" width="640" alt="Pasting a map under a task, resizing it, then moving another task above it"></p>

### Put things in order

⌥↑ and ⌥↓ move an item, and everything indented under it.

<p align="center"><img src="docs/images/arrange.gif" width="640" alt="Moving checklist items up and down, with their nested items"></p>

### Find a line from half-remembered words

⇧⌘F searches every line of every note. Skip letters, mix up the word order, or narrow it to a tag.

<p align="center"><img src="docs/images/search.gif" width="640" alt="Fuzzy search across notes, then opening the matching line"></p>

### Keep habits and deadlines in one list

`gym 3/week` starts over each Monday. `launch by mar 15` is done when every task tagged `@launch` is done.

<p align="center"><img src="docs/images/goals.gif" width="640" alt="Adding goals and logging progress on them"></p>

### And the rest

| Everything that's due, soonest first (⇧⌘D) | Code blocks with colored comments |
|---|---|
| <img src="docs/images/priority.png" alt="The priority view, with tasks grouped by when they're due"> | <img src="docs/images/code.png" alt="An incident note with a code block"> |

Focus mode (⌃⌥F) centers the note and darkens every display. The [guide](docs/guide.md) covers every feature.

## Install

You need a Mac with Apple Silicon and macOS 15 or later.

**Homebrew**

```sh
brew tap rajinh/ichor https://github.com/RajinH/ichor-notes
brew install --cask rajinh/ichor/ichor
```

To update later, run `brew update && brew upgrade --cask rajinh/ichor/ichor`. To remove it, run `brew uninstall --cask rajinh/ichor/ichor`. Your notes stay where they are.

**Download**

Get `Ichor-<version>-arm64.zip` from the [latest release](https://github.com/RajinH/ichor-notes/releases/latest), unzip it, and move Ichor to your Applications folder.

### Opening it the first time

Ichor isn't notarized by Apple, so macOS blocks it the first time, whichever way you installed it:

1. Open Ichor, and close the warning.
2. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway** next to Ichor.

You'll probably need to do this again after each update. If you'd rather not, [build it yourself](#build-from-source). An app built on your own Mac opens normally.

Ichor has no Dock icon. Look for the drop in the menu bar.

## Keys

| Shortcut | What it does |
|---|---|
| ⌃⌥N | Show or hide Ichor, from any app |
| ⌃⌥F | Focus mode |
| ⌘T, ⌘N | Today's note, new note |
| ⌘P | Browse notes |
| ⇧⌘F | Search every line |
| ⇧⌘D | Priority view |
| ⇧⌘G | Goals and habits |
| ⌘↩ | Tick off the item |
| ⌥↑, ⌥↓ | Move an item up or down |
| ⌘K | Add a link |
| ⌘, | Settings, where you can change the keys |

The [full list](docs/guide.md#keys) is in the guide.

## Your notes

Notes are Markdown in a SQLite database at `~/Library/Application Support/Ichor`. There's no account, no server and no tracking, and Ichor never uses the network. Pictures are kept beside it as ordinary files. **Export Notes** in the menu bar menu saves everything as Markdown files and pictures, with a copy of the database.

## Build from source

Ichor is written in [Blood](https://blood-lang.org), with a native text editor in Objective-C. You need Xcode Command Line Tools 16.3 or later (`xcode-select --install`) and the Blood compiler:

```sh
curl -fsSL https://blood-lang.org/install.sh | sh -s -- --version 0.0.26
export PATH="$HOME/.blood/bin:$PATH"

git clone https://github.com/RajinH/ichor-notes.git
cd ichor-notes
blood pkg fetch
scripts/build-app.sh
open build/Ichor.app
```

## Contribute

[CONTRIBUTING.md](CONTRIBUTING.md) covers tests, debugging and live reload, and [docs/architecture.md](docs/architecture.md) explains how the code fits together. Ideas that are planned but not built are in [docs/plans](docs/plans).

## Status

Ichor is an early release, and Blood is pre-alpha, so export your notes now and then. There's no sync, iPhone app or Intel build.

## License

[MIT](LICENSE). The app includes Blood's runtime ([MIT](resources/LICENSE-BLOOD)) and Unicode data ([license](resources/UNICODE-LICENSE.txt)).
