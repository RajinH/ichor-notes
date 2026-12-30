# Working on Ichor

A macOS notes app in Blood 0.0.26 with an Objective-C editor. Read [docs/architecture.md](docs/architecture.md) before changing how the parts talk to each other.

- Before you finish, run everything in the "Check your change" section of [CONTRIBUTING.md](CONTRIBUTING.md).
- Never open, copy or test with the notes in `~/Library/Application Support/Ichor`. Set `ICHOR_DATA_DIR` to a folder in `build/`.
- Use made-up names and notes in tests, docs and images.
- Typing must stay instant. Don't add work per key press that grows with the number of notes.
- Changing the tables means raising `SCHEMA_VERSION` in `src/store.blood` and upgrading every earlier version, with a test.
- `docs/plans/` holds ideas that haven't been built. Don't describe them as features.
- Blood is new and changes quickly. Check its [0.0.26 docs](https://github.com/anomalyco/blood/tree/v0.0.26/docs) rather than guessing at syntax.
