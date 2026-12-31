# Changelog

Each release's section here becomes its notes on GitHub.

## 0.5.0

- API keys, passwords and recovery codes are hidden when you paste them, as in `sk******3f9`. Click one to show it. It hides again when you move away
- ⇧⌘H hides any text, or stops hiding it
- Copying hidden text gives the real value, and asks clipboard histories not to keep it

## 0.4.0

- Paste pictures into notes with ⌘V: screenshots, pictures from the web, and picture files copied in Finder
- Drag a picture's right edge to resize it
- Hebrew, Arabic and other right-to-left text: each line starts on the side its first letter calls for, with its checkbox, bullet, quote bar and pictures on that side too
- The header shows the date beside the time when there's room
- Spell check, autocorrect, automatic capitals and text replacements are off

## 0.3.0

- Ichor always reopens the note you had open last, including after a restart or on a new day
- The header has no `today` button. ⌘T still opens today's note

## 0.2.0

- ⌥↑ and ⌥↓ move a list item, and everything indented under it, up or down
- Settings shows the version

## 0.1.0

The first public release.

- A floating notes window with a terminal look, opened from any app with ⌃⌥N
- Markdown styled as you type, with checklists, quotes, links and code blocks
- Due dates (`@fri`) and tags (`@mara`), with suggestions as you type
- Fuzzy search across every line, and a priority view of what's due
- Goals and habits, such as `gym 3/week` or `launch by mar 15`
- Focus mode, zoom, and keys you can change
- Notes, history and goals in a local SQLite database, with Markdown export
