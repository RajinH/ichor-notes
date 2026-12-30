# Plan: sync

> **Status: parked, December 2026.** The goal is to sync a Mac and an iPhone, which needs a separate iPhone app. Nothing here has been built.
>
> - The plan below assumes two Macs. The merge rules, database changes and failure cases still apply to an iPhone. The phases and the choice of iCloud Drive need another look.
> - Blood builds only libraries for iOS, so an iPhone app would be native (Swift, for example) around the shared merge code.
> - Signing with a free Apple account expires after 7 days, so regular use on a phone means the $99/year membership. With that paid for, compare CloudKit with iCloud Drive again.
> - A cheap first step is an iPhone app that only shows notes and ticks tasks.
> - Prices and Apple's rules were checked on 30 December 2026.

**Recommendation:** sync through a folder that is already synced, starting with iCloud Drive. The database stays local. Each Mac writes small files that only it may change, reads the other Macs' files, and merges them into its own database. This needs no server, account, fee or new library.

## Options

Checked 30 December 2026.

| Option | Cost | Fit |
|---|---|---|
| **Files in a synced folder** | iCloud has [5 GB free](https://support.apple.com/en-us/108047); [Dropbox Basic](https://help.dropbox.com/account/computer-limit) allows three devices; [Syncthing](https://github.com/syncthing/syncthing) is free | **Chosen.** Works offline. We write the merge, and the provider decides how fast files arrive |
| CloudKit | [$99/year](https://developer.apple.com/support/enrollment/) | Runner-up. [Apple's table](https://developer.apple.com/help/account/reference/supported-capabilities-macos/) lists it for paid membership only. We would still write the merge |
| Automerge or Yjs (yrs) | Free, MIT | Active, with C interfaces ([Automerge](https://github.com/automerge/automerge/tree/main/rust/automerge-c), [yffi](https://crates.io/crates/yffi)). Better merging within a line, but adds a Rust library and still needs a way to move data |
| cr-sqlite | Free, MIT | [Last release was January 2024](https://github.com/vlcn-io/cr-sqlite/releases). Merges whole columns, so one version of a note would win |
| Turso | [Free plan, 3 GB of sync a month](https://turso.tech/pricing.md) | [The last push wins](https://docs.turso.tech/sync/conflict-resolution.md), which can lose text. Adds a hosted service that [Supabase is acquiring](https://supabase.com/blog/supabase-is-acquiring-turso) |
| Own server | Hosting and upkeep | Best for a web version. Too much for syncing two Macs |
| Git | Free | Merges lines, but needs a remote and credentials, and leaves conflict markers in notes |

Syncing the live database file is unsafe: [copying it mid-write, or without its `-wal` file, can corrupt it](https://www.sqlite.org/howtocorrupt.html).

## Merge rules

**Notes** are matched by name, so both Macs' `2026-12-30` is one note. Each version records how many edits it includes from each Mac. That shows whether one version already contains the other, without trusting clocks.

- If one version contains the other, the newer one replaces it.
- If both changed, compare each with their last shared version, line by line.
- A change made on one side is kept. Matching changes appear once.
- If both changed the same line, keep both lines, in a fixed order so every Mac gets the same result.
- If one side edited a line and the other removed it, keep the edit.
- Inside code blocks, keep both whole blocks instead of mixing lines.
- The replaced local text always goes into `revisions` first.

**Example:** both Macs are offline and create today's note.

| MacBook | iMac | Result on both |
|---|---|---|
| `- [ ] Book dentist`<br>`- [x] Pay rent` | `- [ ] Pay rent`<br>`- [ ] Call Sam` | `- [ ] Book dentist`<br>`- [x] Pay rent`<br>`- [ ] Call Sam` |

They go offline again. The MacBook ticks "Book dentist", and the iMac changes it to "Book dentist Tuesday". The result is `- [x] Book dentist Tuesday`. If both had reworded it, both lines would stay.

**Checklists:** the tick and the words merge separately. With no shared version, ticked wins. `tasks` is rebuilt from the merged note. Files also carry completion times, because `@tag` goals use them.

**Deletes:** a delete is a small "deleted" record with no text. A missing file never means deleted. If the other Mac edited the note without seeing the delete, the note comes back. Otherwise it goes to that Mac's Trash too.

**Goals** are matched by name. For a goal's target, period, date and archived state, the latest change wins, ordered by a counter rather than the clock.

**Goal logs:** each Mac publishes only what it added or took back, and the total is the sum. One log on each Mac gives 2. Totals never show below 0. Counts from before sync use the larger of the two Macs' numbers, so a copied database isn't counted twice.

**Not synced:** keys, zoom, window position, the sync folder's location, `revisions` and exports.

## Database changes

Add one schema version (4 today; use the next free number):

| Table | Holds |
|---|---|
| `sync_meta` | This Mac's random ID, edit counter and folder |
| `sync_versions` | Note versions for comparison, and deletes. Thinned to one a day after 30 days and dropped after a year, always keeping the latest |
| `sync_dirty` | Names changed since the last sync |
| `sync_counts` | Goal counts per goal, day and Mac |

- Save a `VACUUM INTO` copy before migrating. Older builds refuse the new schema.
- Upgrades run one step per version, so this adds a step for version 3.
- Turning sync on marks everything as changed and adds database triggers that fill `sync_dirty`. While sync is off, saving is unchanged.
- Add part of the Mac's ID to new `note-…` names, so notes created in the same second stay separate.
- Deleting a note also removes its text from `sync_versions`.

## The sync loop

1. **Record.** After 5 quiet seconds, or when the window hides, Blood saves a numbered version of each changed note.
2. **Send.** An Objective-C background queue writes one file per note into this Mac's own subfolder, using a temporary file and a rename.
3. **Receive.** The queue looks for changed files when the folder changes, on show and on wake. It checks each file's checksum and passes the contents to Blood.
4. **Apply.** Blood saves the editor's text, then merges a few notes at a time, each in one transaction.

Typing never waits for the folder. Reads must stay off the main thread because [an iCloud file may need downloading first](https://developer.apple.com/documentation/technotes/tn3150-getting-ready-for-data-less-files). The background queue never touches SQLite, so it can't block a save. Launch opens the local database as now, and sync starts after the window appears.

The open note changes only after a pause in typing. This needs a new editor call that replaces just the changed lines, because `set_text` moves the caret and clears undo.

## Security

- iCloud Drive is encrypted, but Apple holds the keys unless [Advanced Data Protection](https://support.apple.com/en-us/102651) is on. Dropbox can also read these files. Syncthing sends them directly between your devices.
- Start without separate encryption. If you want it, use Apple's CommonCrypto with a key kept in Keychain. Blood's own cryptography is [unaudited](https://github.com/anomalyco/blood/blob/v0.0.26/README.md).
- Treat incoming files as untrusted: limit their size, and never use a name inside one as a path.

## When things go wrong

| Case | Result |
|---|---|
| Offline for weeks | Each file holds the latest state, so there is no backlog to replay. If the shared version is over a year old, both texts are kept |
| Wrong clock | Merging is unaffected. Displayed times and list order may be wrong |
| Interrupted sync | Partial files fail the checksum and are retried. Repeating a step is harmless |
| Different app versions | A newer file format is left alone, and the app asks you to update. Local notes still work |
| Restored or copied database | If the hardware or edit counter doesn't match, the Mac takes a new ID. Newer synced notes return after a restore |
| Folder missing or access denied | Local saving continues, and the footer says so |

## What you see

Settings gets one row: `sync  off`, or `sync  iCloud Drive/Ichor  2m ago`. Return picks the folder or syncs now. The footer stays quiet unless something needs you: `! sync: can't open folder`, `! sync: update ichor`. After a true merge it briefly shows `merged with iMac`.

## Testing

- Merge tests in Blood for every rule, plus random edits on three simulated devices in any order. All must end the same, with no added line lost.
- Two test copies using separate `ICHOR_DATA_DIR` folders and one shared folder, with files delayed, cut short, duplicated and out of order.
- Upgrades from schema versions 1, 2 and 3, using made-up data.
- Save and launch times with sync off, on, and with a stalled folder. Phase 1 ships only if there is no noticeable difference.
- Two real Macs before real notes are used.

## Phases

1. **Notes between two Macs.** First, a throwaway test of iCloud access and delivery. Then notes, checklists, deletes, merging and the settings row. An open note updates when you leave it or hide the window. *You get the same notes on both Macs.*
2. **Live updates.** The open note updates in place, keeping the caret and undo. *You can leave Ichor open on both.*
3. **Goals.** Goals and logs sync. *Counts add up across Macs.*
4. **Only if wanted:** encryption or an iPhone app.

## Risks

- **Merge bugs could lose text.** This is the biggest risk. `revisions`, the copy made before migrating and the random tests limit it.
- **iCloud permission may be asked again after each rebuild**, because an ad-hoc signature [gives macOS no stable identity](https://developer.apple.com/forums/thread/795739). A free Apple Development certificate may fix this.
- **iCloud chooses when to deliver files**, so sync won't be instant.
- **Blood is pre-alpha.** The file format is plain JSON, so another app could read it.

## Verified and assumed

**Verified:** the linked prices, licences, releases and Apple's CloudKit rule, plus how the current code saves, migrates and loads notes.

**Assumed, to test in phase 1:** iCloud permission resets on rebuild (known only from a forum answer); an ad-hoc signed app can use an iCloud Drive folder you pick; folder changes are noticed reliably; the app opens on the second Mac, which needs Apple Silicon and macOS 15.

## Open questions

1. **Which devices?** The plan covers a second Mac. Blood [builds only libraries for iOS](https://github.com/anomalyco/blood/blob/v0.0.26/docs/targets.md), so an iPhone needs a new native app around the shared merge code. It could use the same files, but free signing [expires after 7 days](https://developer.apple.com/support/compare-memberships/). With the paid membership, reconsider CloudKit. A web version needs a server.
2. **Which folder service comes first?** *Default: iCloud Drive.*
3. **Is the provider's encryption enough?** *Default: yes, with Advanced Data Protection on.*
4. **Should a delete on one Mac also delete on the other?** *Default: yes, with a copy in each Mac's Trash.*
