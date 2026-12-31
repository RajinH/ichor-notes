# Guide

Everything Ichor does, and where it keeps your notes.

## Keys

| Shortcut | What it does |
|---|---|
| ⌃⌥N | Show or hide the window |
| ⌃⌥F | Turn focus mode on or off |
| ⌘T | Open today's note |
| ⌘N | New note |
| ⌘P | Browse and search notes |
| ⇧⌘F | Search every line of every note |
| ⇧⌘D | Priority view: everything that's due, soonest first |
| ⇧⌘G | Goals and habits |
| ⌘F | Find in the open note |
| ⌘[, ⌘] | Older note, newer note |
| ⌘, | Settings |
| ⌘↩ | Mark the item done or not done |
| ⌥↑, ⌥↓ | Move the item, and what's indented under it, up or down |
| ⌘L | Turn the line into a checklist item, or back |
| ⌘D, or type `@` | Add or change a due date |
| ⌘K | Add a link, or edit the one at the caret |
| ⌘O | Open the link at the caret, or the first one on the line. On a tag, search for it |
| ⌘1, ⌘2, ⌘3 | Make the line a heading, or plain again |
| ⌘4, or type `> ` | Make the line a quote, or plain again |
| ⌘B, ⌘I | Bold, italic |
| ⇧⌘H | Hide the selected text or the word at the caret, or stop hiding it |
| ⌘+, ⌘−, ⌘0 | Zoom in, zoom out, back to 100% |
| Esc | Leave focus mode, or hide the window |
| ⌘W | Hide the window |

You can change any of these except Esc and ⌘W in **settings**. Press ⌘, and pick a command with the arrow keys, or type to search. Press Return, then the new keys. ⌘⌫ puts the standard keys back. The version is at the bottom of the screen. The first two work in every app and the rest work in Ichor.

## Writing

Ichor opens the note you had open last. It leaves your words as you type them, with no spell check, autocorrect, automatic capitals or text replacements. ⌘T opens a page for today, named after the date.

Type `[] ` to start a checklist or `- ` for bullets. Return continues a list, and Return on an empty item ends it. Tab indents. ⌥↑ and ⌥↓ move an item past the one above or below, along with everything indented under it. An indented item at the end of its group goes to the next parent, and numbered lists stay in order. Select several items to move them together. `# Heading`, `**bold**`, `*italic*`, `` `code` `` and links are styled as you type. Words in "double quotes" turn italic and amber. Headings come in three sizes, and their `#` marks show only while the caret is on that line. A line that starts with `> ` is quieter, with a bar beside it, which suits a subtitle under a heading. Return continues it, and Return on an empty line ends it. In the browser, use the arrow keys and Return to open a note, and ⌘⌫ to move one to the Trash.

## Due dates

Type `@` and a calendar opens. Type a day, such as `fri`, `tomorrow`, `+3`, `2w`, `jan 5` or `15`, or move with the arrow keys. Shift with ← or → changes the month. Return or Tab picks the day, and so does Space after a typed day. Esc closes the calendar and keeps what you typed. The date is saved in the note as `@2027-01-05`. Overdue dates are red, and the browser shows each note's next one that isn't done.

## Code blocks

Type ```` ``` ```` on a line of its own, and the closing one is added below. Add a language, as in ```` ```js ````, to show it as a label and color its comments correctly. `text` turns coloring off. In a block, Return keeps the indent, Tab and Shift-Tab move the selected lines, and tags, dates and lists are off. The ```` ``` ```` marks show only while the caret is in the block. To leave it, press ↓ past the last line.

## Pictures

⌘V pastes a copied picture on a line of its own. It works with screenshots, pictures copied from a web page, and picture files copied in Finder. Under a list item, the picture is indented and moves with the item. Large pictures shrink to fit the window.

Drag a picture's right edge to resize it, and double-click the edge to go back to its usual size. The width is in the Markdown, as in `![|300](images/….png)`, so you can type it too.

Put the caret on a picture's line to see its Markdown. Backspace from there, or from the start of the line below, removes the picture. ⌘O opens it in its usual app.

## Right-to-left text

A line that starts with Hebrew, Arabic or another right-to-left script runs from the right, along with its checkbox, bullet, quote bar and picture. The first letter decides, so one note can mix both. Lines without letters follow the line above. Dates and code still read from left to right.

In search, the matching letters of a right-to-left line aren't picked out in color.

## Hidden text

Paste an API key, password or recovery code, and only its first 2 and last 3 characters show: `sk******3f9`. Anything under 12 characters is all stars. It's hidden in titles and search too.

- **Show it:** click it. It hides again when the caret leaves, you open another note, or the window hides.
- **Copy it without showing it:** right-click it, or select it and press ⌘C. You get the real value, marked so that clipboard histories that follow the convention skip it.
- **Hide or unhide anything:** ⇧⌘H, on the selected text or the word at the caret.

Ichor recognizes keys from common services, `NAME=value` lines whose name says it's a secret, passwords in addresses, private keys, lists of recovery codes, 12 to 24 word wallet phrases, and long random strings. It also hides anything copied from a password manager that marks its copies as private. It can still miss one, such as a password on its own copied from a web page, so check after you paste. In code blocks, only keys it's sure of are hidden.

**This hides text from people looking at your screen. It doesn't encrypt it.** In the database and in exports it's ordinary text between bars, `||like this||`, which you can also type. Keep real passwords in a password manager.

## Tags

Type `@` and a name, such as `@sam`. Click a tag to find every line that has it. Names start with a letter, and capitals don't matter. If a name looks like a day, such as `@may`, press Esc to keep it as typed.

As you type one, Ichor suggests the tags and goals you already have. After a bare `@`, the ones you use most are under the calendar, ready to click. After a letter, they're in a list with the day it could mean. Move with ↑ and ↓, and press Return or Tab to add one. Letters can be skipped, so `@chk` finds `@checkout`. A space always keeps what you typed, so new tags need nothing special. Names that start with your letters come first, and tags you use often and in recently edited notes come before the rest.

## Search

⇧⌘F looks through every line of every note, best match first. Letters can be skipped, so `chkt` finds "Checkout", and several words can be in any order. Words can also match the note's title, so `garden seeds` finds the line about seeds in the Garden note. `@sam` finds a tag, and other words narrow it down, as in `@sam payment`. Before you type, it lists your tags. Return opens the note at that line.

## Priority view

⇧⌘D lists every line with a due date that isn't done, grouped into late, today, the next 7 days and later. It's the search with the filter `@due`, so type to narrow it down, as in `@due @sam`. `@late`, `@today` and `@week` show just those, in the same order.

## Goals

⇧⌘G lists your goals and habits, soonest first. Press N and type one:

| Type | What it means |
|---|---|
| `meditate 2/day`, `gym 3/week`, `socialise 4/month`, `read 12/year` | So many times, starting over each day, week, month or year. Weeks start on Monday |
| `read 12 by jun 30` | So many times by a date |
| `launch by mar 15` | Done when every checklist item tagged `@launch` is done, in any note. With none, Space marks it done |

Space logs the picked goal and ⌫ takes one back. ← and → choose an earlier day, up to two weeks ago. The bottom of the window shows those two weeks for the picked goal: `#` is done and `+` is partly done. To change a goal, add it again with the same name. ⌘⌫ archives one, and adding it again brings its history back.

Each goal is also a tag. Write `@gym` in any note, then press Return on the goal to list the lines that mention it. Goals with a date are in the priority view too, and the bottom of a note shows how many repeating goals you've met, as in `goals 1/3`.

## Links

Copy an address and press ⌘K. With words selected, they become the link. Otherwise the link is named after the ticket (`WEB-42`, `app#45`), the page or the site. Pasting a ticket's address does the same, and so does pasting any address over selected words. The address is hidden until the caret is inside the link. There, Tab moves from the words to the address and then out.

## Focus mode

Focus mode centers the window on the display you’re working on and darkens everything else, on every display. The note opens at the size you last dragged the window to, even if it’s tiled. Press the shortcut again, press Esc or click the dark area to leave it. The window goes back to where it was, or hides if it wasn’t showing. Switching to another app also ends focus mode.

## Window

Tiling works with window managers such as Raycast. Show Ichor, then use your usual shortcut. The window still floats above other apps.

Zoom goes from 80% to 160% and is remembered. It scales the text and the controls, and the window stays the same size.

Drag the header to move the window, and its edges to resize it.

## Where notes are stored

Everything stays on your Mac, in `~/Library/Application Support/Ichor`:

- `ichor.db` is a SQLite database with your notes, tasks, goals and history. SQLite is part of macOS and runs inside Ichor, so there's no server.
- `ichor.db-wal` and `ichor.db-shm` belong to the database. Don't delete or move them on their own.
- `images` holds the pictures you've pasted. A picture that no note uses any more, nor any earlier version of one, goes to the Trash when Ichor quits.
- `settings.json` holds your keys.
- `exports` holds what you save with **Export Notes** in the menu bar menu. Each export has your notes as Markdown with their pictures, and a complete copy of the database.
- `notes` is optional. If there's no database yet, Ichor imports the Markdown files in this folder the first time it opens, and leaves them where they are.

Notes save as you type. Moving a note to the Trash puts a Markdown copy there and deletes the note and its history from the database.

To back up, use **Export Notes**, or quit Ichor and copy the whole folder. Don't keep the folder in iCloud Drive or Dropbox, because syncing can damage an open database. To restore, quit Ichor, delete the three `ichor.db` files and put the exported `ichor.db` in their place.

| Table | Contents |
|---|---|
| `notes` | Each note's Markdown, with when it was created and edited |
| `tasks` | One row for each checklist item with its due date, updated from the note on every save |
| `goals`, `goal_logs` | Your goals, and how many times each was logged on each day |
| `revisions` | Earlier versions of notes. One is kept when you edit after a 5-minute pause, and every 10 minutes while you type |

You can look inside with `sqlite3 -readonly ~/Library/Application\ Support/Ichor/ichor.db`. The note's text is the original, so changes made directly to `tasks` are overwritten.

Set `ICHOR_DATA_DIR` to use a separate folder for testing.
