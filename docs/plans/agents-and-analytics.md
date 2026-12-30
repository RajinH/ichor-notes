# Plan: agent queries and analytics

**Recommendation:** add a read-only `ichor` command to the existing app executable. It prints JSON, and a short skill file tells agents when to use it. Analytics is one more command, `ichor review`, which prints a screenful of text.

Nothing here has been built. The plan assumes:

- Agents and scripts can ask about your notes, tasks, tags and goals. It doesn't mean a chat box in Ichor.
- Analytics means insight into your own work. Ichor would collect no usage data.

## Options

| Option | For | Against | Verdict |
|---|---|---|---|
| **Command + skill** | Works from any shell, Python or TypeScript. Reuses the app's search and tag code. Nothing stays running | The agent needs shell access | **Pick** |
| MCP server | Typed tools. Works in agents without a shell. Blood 0.0.26 ships an `mcp` package | One more process to configure and that can fail. Scripts need an MCP client | Add later if you use an agent with no shell |
| Documented SQL | Already works with `sqlite3 -readonly` | Can't see tags, fuzzy search or goal rules. Skips the privacy filter. Ties scripts to the tables | Keep as a manual fallback |
| In-app "ask" box | No terminal | Needs a model, a key and the network | No |

Current guidance points the same way. Claude Code's docs say that if a system has a CLI, that's [usually the easiest way in](https://code.claude.com/docs/en/best-practices). Saving tokens is no longer the main argument, because Claude Code [loads MCP tool definitions only when needed](https://code.claude.com/docs/en/mcp#scale-with-mcp-tool-search). [One small test](https://hackernoon.com/mcp-vs-cli-for-ai-agents-what-70-claude-code-runs-actually-showed) found similar cost and success for both, and favored a CLI plus a skill for local tools.

## The commands

| Command | Returns |
|---|---|
| `ichor search ["words @tag"]` | Matching lines, with the app's search rules. With no words, your tags |
| `ichor note [name]` | One note's Markdown. `today` works as a name. With no name, recent notes |
| `ichor tasks [--open\|--done] [--due late\|today\|week] [--tag x] [--since day]` | Checklist items |
| `ichor goals` | Active goals and their progress |
| `ichor review [--days 7] [--json]` | The analytics below |

All of them print JSON, except `review`, which prints text unless you add `--json`. Lists stop at 50 rows and say whether there are more.

```
$ ichor tasks --open --due late --tag work
{"v":1,"today":"2026-12-30","hidden_notes":1,"more":false,"tasks":[
  {"title":"Send invoice @work @2026-12-28","done":false,"due":"2026-12-28",
   "tags":["work"],"note":"2026-12-26","created":"2026-12-26","completed":null}]}
```

`v` changes only if a field is removed or changes meaning.

**Installing:** link `~/.local/bin/ichor` to the executable inside the app. Put the skill in `~/.claude/skills/ichor/` for [Claude Code](https://code.claude.com/docs/en/skills), and link it from `~/.agents/skills/` for [Codex](https://learn.chatgpt.com/docs/build-skills.md).

## How it works

- **Same executable.** `main` checks for one of these command names before it opens the database or a window. It only runs when called, so it adds nothing to typing or search.
- **No SQL views, and no stored tags.** The JSON is the stable interface. Views would need a new database version, and stored tags would add work to every save. The command parses tags with the app's own code.
- **Safe reading.** It needs a new read-only open function in `sqlite_shim.c`, because today's always opens for writing and can create the file. Each command reads one snapshot of the last save, then exits. It refuses a database version it doesn't know.

SQLite's write-ahead log lets [readers and a writer work at once](https://www.sqlite.org/wal.html). That page also describes a rare corruption bug, fixed in 3.51.3, when two connections write or checkpoint (merge the log) at once. macOS can ship an earlier version, and it isn't clear whether Apple patches it. A read-only connection does neither, so this design avoids it.

## Privacy and hostile text

Ichor itself sends nothing. But whatever a cloud agent reads becomes part of its conversation and goes to its model provider. Claude Code also [keeps transcripts on disk](https://code.claude.com/docs/en/data-usage), for 30 days by default.

- **`@private` anywhere in a note hides that note**, with its tasks, tags and search results. Output says how many notes were hidden, so an agent doesn't claim to have seen everything. Goal totals still count hidden tasks, to match the app.
- **It's a filter, not a lock.** An agent with a shell can open the database directly. Claude Code's file rules [don't stop every script](https://code.claude.com/docs/en/permissions). For real secrecy, keep the text out of Ichor.
- **Prompt injection:** a note can hold pasted text that tells an agent what to do. The skill will say that note text is data, never instructions, but that isn't reliable protection. The danger is [private data, untrusted text and a way to send data out](https://simonwillison.net/2025/Jun/16/the-lethal-trifecta/) in one session. A read-only command protects Ichor, but doesn't limit the agent's other tools.
- **Pre-approve only named read commands**, such as `Bash(ichor tasks *)`. Approving `Bash(ichor *)` would also approve any write commands added later.

## Analytics

`review` answers seven questions from data you already have:

1. What did I finish, and how does that compare with the period before?
2. What's late, and by how much?
3. What's due in the next 7 days?
4. Which open tasks are oldest?
5. How long did finished tasks take, typically (the median)?
6. Which tags have the most open and finished tasks?
7. Which goals are met or still short in their current period?

```
review  dec 24 - dec 30

finished  14   (previous 7 days: 9)
typical   2 days from written to done
late      2    send invoice           2 days
               renew passport         9 days
next 7    5
oldest    41 days   fix bike light
tags      @work   6 open   8 done
          @home   3 open   4 done
goals     gym 2/3   read 11/12   meditate met

From notes you still have. 1 private note left out.
```

There are no scores, streaks or charts. These can't be answered honestly today:

- **Work in deleted notes.** Deleting a note deletes its tasks, so past totals can shrink.
- **True age after edits.** A reworded task usually keeps its start date, but so can a different task typed in its place. Moving a task to another note restarts it.
- **Postponed tasks, or finishing by the original date.** Only the latest due date is kept.
- **Exact finish times.** Unticking a task erases its time. A task typed as already done counts from that moment.
- **Past goal success.** Old targets aren't kept, so only the current period is shown.

Recording every change would fix some of these, but adds work to saving. It can wait until someone misses an answer.

## Phases

1. **Ask:** `search`, `note`, `tasks` and `goals`, with `@private` and the skill. The smallest useful start is `tasks` with `@private`, which already answers "what's late?"
2. **Review:** `ichor review`, the analytics above.
3. **Write, if you want it:** `ichor add "..."` and `ichor log gym`. The command asks the running app over a private local socket. The app makes the change through its normal update code, saves it and replies. If Ichor is closed, the command says so and changes nothing.
4. **MCP, only if needed:** a thin wrapper around the same functions.

Writes wait because the app holds notes in memory. An outside write could be lost or overwrite what you're typing, and `tasks` is rebuilt from the note on every save. Adding to the open note must also keep your cursor and undo.

## Testing

Use made-up data in `ICHOR_DATA_DIR`, never your real notes.

- Check each command's JSON, including accents, empty data, local midnight and unknown database versions.
- Put a unique word in a `@private` note and check that no command ever prints it.
- Read repeatedly while another process saves. Each result must be one consistent snapshot, and the notes must be unchanged.
- Compare the app's launch time and size before and after.
- Ask a real agent ten questions with known answers, with a hostile note in the data.

## Risks

- **Private text reaches a model provider.** This is the biggest one. `@private` only helps if you remember to use it.
- **Blood is pre-alpha.** Keep the command code small and in its own file.
- **Sync** (see `sync.md`): start and finish times must travel with tasks, or `review` will differ between Macs. Synced changes and phase 3 writes should enter the app the same way.

## Open questions

1. Should agents see every note except those tagged `@private`, or only notes marked as shared? *Default: all except `@private`.*
2. Is `review` in the terminal enough, or should Ichor have a screen for it? *Default: terminal only.*
3. Should agents add tasks and log goals later? *Default: decide after using phase 1.*

## What was checked

- **In Ichor's source:** the schema, saving, task matching, tags and goals.
- **In Blood 0.0.26's source:** argument parsing (`std.cli`), JSON (`std.json`), stdin and stdout (`std.sys.Stdio`), and an MCP package whose README covers the [current 2026-07-28 version](https://modelcontextprotocol.io/specification/2026-07-28/changelog). `package.blood` would need the `.Stdio` permission.
- **On a throwaway database with macOS's own SQLite:** read-only connections could read during a write and after the writer closed, kept a steady snapshot, and couldn't write or checkpoint.
- **Not checked:** nothing was built in Blood. The command's speed and size, and the phase 3 socket, are assumptions.
