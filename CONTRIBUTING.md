# Contributing

Bug reports, ideas and pull requests are welcome. For anything large, open an issue first so we can agree on the shape.

## Set up

You need a Mac with Apple Silicon, macOS 15 or later, and Xcode Command Line Tools 16.3 or later (`xcode-select --install`). The full Xcode isn't needed.

```sh
curl -fsSL https://blood-lang.org/install.sh | sh -s -- --version 0.0.26
export PATH="$HOME/.blood/bin:$PATH"
blood pkg fetch
```

`package.blood` pins the compiler version. If the compiler is somewhere else, set `BLOOD=/path/to/blood` for the scripts.

## Check your change

CI runs the same commands:

```sh
blood check
blood lint
blood test
scripts/test-editor.sh
scripts/build-app.sh
```

`blood test` covers notes, search, storage and goals. `scripts/test-editor.sh` covers the native editor. Add a test beside the ones for the part you changed.

## Run it

Use a separate notes folder while you work, so a bug can't touch your real notes:

```sh
ICHOR_DATA_DIR="$PWD/build/dev-data" build/Ichor.app/Contents/MacOS/Ichor
```

Quit your everyday copy of Ichor first, or both will answer the same shortcuts.

## Live reload

```sh
scripts/dev.py
```

This opens **Ichor Live**, which reloads `src/view.blood` each time you save it and keeps the open note and search as they were. It uses ⌃⌥⇧N and its own notes in `build/live-data`, so it can run beside the regular app. Changes to other files need a fresh session. Build errors appear in the terminal, and the last working view stays up.

## Debug

```sh
scripts/build-app.sh --debug
ICHOR_DATA_DIR="$PWD/build/debug-data" xcrun lldb \
  -o 'target symbols add build/debug/Ichor.dSYM' \
  build/debug/Ichor.app/Contents/MacOS/Ichor
```

At the `(lldb)` prompt:

```text
breakpoint set --name ichor.save_current
run
```

Type in the note, and the app pauses in `model.blood` a moment later. `bt` shows the call stack, `next` steps, `frame variable` shows locals, and `continue` resumes. Blood strings may appear as `{}`.

## Images

The README's screenshots and GIFs are recorded from the real app with made-up notes:

```sh
python3 -m pip install Pillow
demo/make.py            # all of them
demo/make.py search     # one scene
```

The notes are in `demo/seed.py`, and the scenes in `demo/scenes`. The window comes to the front, so leave the keyboard alone until it's done. If you change the look of the app, please include fresh images.

`scripts/icon.py` draws the app icon from its pixel art.

## Release

1. Set `CFBundleShortVersionString` in `resources/Info.plist`, and raise `CFBundleVersion` by one.
2. Add a section for the version to `CHANGELOG.md`.
3. Commit to `main`, then tag it: `git tag v0.2.0 && git push origin main v0.2.0`.

The release workflow tests and builds the app, publishes it on GitHub, and updates the Homebrew cask on `main`.
