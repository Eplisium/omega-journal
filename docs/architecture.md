# Architecture

This is a short map of how Omega Journal fits together. It's for contributors who need to
find the right file and keep the privacy rules intact. `AGENTS.md` has the build commands.
The code comments are the source of truth for details.

## Targets

`Package.swift` builds one SwiftPM package. It targets macOS 14+, uses the Swift 6 language
mode with full data-race checking, and has no third-party dependencies.

| Target | Kind | What lives there |
|---|---|---|
| `OmegaJournalCore` | library | Pure logic with no UI and no database: Markdown, search operators, streaks and stats, import parsers, export formats, smart folders, layout policies, `PassphraseVault`. Nonisolated. Most unit tests cover this target. |
| `OmegaJournalShared` | library | Code the app and the widget both use: `WidgetSnapshot` (the only data the widget ever sees), App Group plumbing and `omegajournal://` deep links. Foundation only. |
| `OmegaJournalWidgetUI` | library | Widget SwiftUI views. They live outside the extension so tests can render them. |
| `OmegaJournal` | executable | The app: SwiftUI views, view models, SQLite data layer, encryption, services and App Intents. Main-actor isolated by default. |
| `OmegaJournalWidgets` | executable | The WidgetKit extension. It uses extension-safe API only, with entry point `NSExtensionMain`. The packaging scripts wrap it in `Contents/PlugIns/OmegaJournalWidgets.appex`. |
| `OmegaJournalTests` | tests | Swift Testing suites for the app: database, view models, hosted views, packaging files. Main-actor isolated by default. |
| `OmegaJournalCoreTests` | tests | Pure suites for `OmegaJournalCore`. No app module and no main-actor default, so they run off the main actor. |

There is no Xcode project. `build_app.sh` (direct/dev), `scripts/make_release.sh`
(notarized DMG) and `scripts/make_mas.sh` (App Store `.pkg`) assemble and sign the bundle.
They share their logic in `scripts/lib/oj-packaging.sh`. Info.plist keys, entitlements and the
privacy manifest are templates in `packaging/`.

## App layout (`Sources/OmegaJournal`)

- `App/`: `OmegaJournalApp` (the main window, Settings, the Quick Capture menu bar extra and
  the app delegate), `LaunchGateView`, `ContentView` (the split shell), `EntryWindow`
  (one-entry windows), `SidebarItem` (the destination table), `WindowRegistry`,
  `WindowRequests`, `AppComposition` and onboarding.
- `Data/`: the `DatabaseManager` facade with its extensions (entries, tags, search,
  attachments, backups, migrations), `DatabaseConnection` and the repositories behind it,
  `JournalCrypto` (`Encryption.swift`), import/export, revisions, and the App Store key and
  journal-folder migration (`JournalKeyStore`, `DatabaseManager+LegacyJournalImport`).
- `ViewModels/`: `JournalViewModel`, an `@Observable` split across `+Mutations`,
  `+Search`, `+Stats`, `+Autosave`, `+Editor`, `+Destinations` and other extensions;
  `EditorSession`, `SaveQueue`, `LazyState`, plus smaller view models for tags, revisions,
  smart folders and writing.
- `Views/`: Ask, Browse, Calendar, Editor, Insights, Map, Reading, Settings, Today and shared
  `Components`.
- `Theme/`: `ThemeManager`, `OmegaTheme` tokens and the Liquid Glass policy (`GlassStyle.swift`).
- `Services/`: hidden-entry lock (`BiometricAuth`), App Lock, notifications, Spotlight,
  global hotkey, on-device AI (`SmartAssist`), writing goals and audio, the direct-channel
  update check (`UpdateChecker`) and local diagnostics (`MetricDiagnostics`,
  `OJSignpost`).
- `Intents/`: App Intents (Siri and Shortcuts), the command inbox and the widget snapshot
  publisher.

## Data flow

```
View ── reads ──▶ JournalViewModel (@Observable, main actor) ── calls ──▶ DatabaseManager
  ▲                     │  in-memory entries, filters, derived stats          │ SQLite (WAL), main actor
  └──── observes ───────┘                                                    ▼
                                         journal.sqlite3 + attachments/ + backups/
                                         (Application Support/OmegaJournal, or the
                                          sandbox container in the App Store build)
```

- **One connection.** The SQLite handle lives on the main actor. Heavy work such as
  importing, exporting, indexing and AI reads its inputs on the main actor, then runs
  off-main.
- **Autosave.** The editor writes into a pending snapshot that the view model flushes on a
  debounce. It also flushes before anything that could lose the edit: switching or closing
  an entry, trashing, reloading, quitting, or switching notebooks. A failed save stays
  visible as an unsaved state and never drops text.
- **One model per window.** Each journal window (and each one-entry window) owns its own
  `JournalViewModel`. All of them share the one `DatabaseManager`; a change in one window
  reloads the others (`JournalViewModel+Peers`).
- **Derived surfaces read from the view model, never straight from the database.** These
  are Today, Insights, Calendar, the widget snapshot, Spotlight and App Intents. They all
  apply the same hidden-entry masking.
- **The widget** sees only `WidgetSnapshot`. It holds counts, a streak, dates and the day's
  prompt, and never titles, bodies, tags, moods or anything from a hidden entry. The app
  writes the snapshot into the App Group container, and the sandboxed extension only reads it.

## Data layer

`DatabaseManager` is a facade. Its method signatures are the API the rest of the app uses,
and views never see anything below it.

- `DatabaseConnection` owns the SQLite handle and everything tied to its lifetime: the
  prepared-statement cache (`withCachedStatement`), the re-entrant transaction stack
  (`beginTransaction`/`endTransaction`, rollback if any statement inside failed), failure
  reporting with fixed wording (`DataFailure`) and read tracking (`readFailureCount`,
  `trackingReads`). It closes only through `closeConnection()`, which finalizes cached
  statements first.
- Repositories are small structs over that connection (`ConnectionBacked`):
  `EntryRepository`, `TagRepository`, `SearchIndex`, `RevisionRepository`,
  `CheckinRepository`, `TemplateRepository`, `SettingsStore` and `BackupService`. Two
  repositories used inside one transaction share it, so a failure in one rolls back both.
- Entry fetch/save/hard delete (tied to the decrypted-body cache), restore, migrations,
  attachments and notebooks still live on the facade itself.
- Entry columns come from one table (`EntryColumn`); every settings key is listed in
  `SettingKey.registry` with a `portable` flag (only portable keys are exported); backup
  kinds are `BackupKind`; importers build `PendingImport`s and run `ImportPipeline`.

## View model and editor

`JournalViewModel` holds the window's library state (`entries`, `archivedEntries`,
`trashedEntries`, `hiddenEntries`, tags, notebooks) and groups the rest into small
`@Observable` objects. Their members forward under the old names (`vm.searchText`,
`vm.toast`, `vm.editingEntryId`, …), so views read the same properties as before but only
redraw for the group they use:

| Group | Holds |
|---|---|
| `WindowUIState` (`vm.windowUI`) | selection, toast, command palette, bulk selection |
| `SearchSession` (`vm.searchSession`) | search text, results, recent searches |
| `ReflectionScope` (`vm.reflectionScope`) | Insights period and visibility, reflective caches |
| `EditorSession` (`vm.editor`) | the open entry, new-draft markers, Zen, editor mode, save indicator |
| `SaveQueue` (`vm.saveQueue`) | the pending autosave snapshot and debounce, failed snapshots, the single write path |
| `WindowRequests` (`vm.windowRequests`) | one-shot requests for this window's views (see below) |

- Every path that closes the editor goes through `editor.close(_:)` with a reason; it
  leaves Zen and settles the save indicator. `stopEditing()` flushes the pending save first.
  Background entries (Quick Capture) use `createEntry(opensEditor: false)`.
- The editor's text lives in `EditorTextModel`. Its `text` is not observed, so a keystroke
  does not re-render `EditorView`; the counts, preview and autosave hook are small child
  views. Programmatic edits go through `model.replace(_:)` so they stay undoable.

## Windows, commands and destinations

- **Composition.** `JournalViewModel.forApp()` (`App/AppComposition.swift`) is the one place
  that hands a window's model the shared database, hidden-entry session (`vm.auth`), goals
  (`vm.goals`) and Spotlight indexer. Views and services read them from the model. Tests build
  models with private instances instead.
- **Registry.** Every window registers with `WindowRegistry`, the app's one definition of
  "the window in front". Quit asks every window (`flushAll`, `quitDecision`), database errors
  go to the front window (`installErrorRouter` is the only writer of `db.onError`), app-wide
  commands, Quick Capture and Siri go to `commandTarget`, Settings edits `frontJournal`, and
  `lockHiddenEntriesEverywhere()` is the single hidden-lock path.
- **Requests.** Menu commands, the palette and quick actions send a `WindowRequest` to one
  window's `vm.windowRequests`; its views react with `.onChange(of: vm.windowRequests.latest)`
  and `take` it once. NotificationCenter is used only at system boundaries (listed at the top
  of `App/WindowRequests.swift`).
- **Destinations.** `SidebarItem` (`App/SidebarItem.swift`) has one `descriptor` row per
  destination: title, icon, storage key, workspace, sidebar section, palette and menu entry,
  empty-state text and bulk actions. The sidebar, palette, View menu, list empty states and
  state restoration all read that row. The model-dependent parts (which entries a list shows)
  live in `JournalViewModel+Destinations.swift`.

## Encryption model

All cryptography is Apple's: CryptoKit `AES.GCM` and CommonCrypto `PBKDF2`. No crypto code
is bundled or custom-written. The purpose is to protect the user's own data on their own
Mac, which is also why the export-compliance answer is "exempt" (see
[app-store/SUBMISSION.md](app-store/SUBMISSION.md#export-compliance)).

**Key.** There is one random 256-bit key, stored in the Keychain as a generic password. It
is written to disk only in Keychain storage. The App Store build reads the data-protection
keychain group first and falls back to the legacy login keychain item that direct builds
use. `JournalKeyResolver` handles the lookup. The app never mints a key while any open
database holds encrypted data, because that would make the data unreadable.

| Data | At rest |
|---|---|
| Entry bodies (`entries.body`) | **Encrypted**, AES-GCM per row |
| Revision bodies (`entry_revisions.body_enc`) | **Encrypted** |
| Attachment files (images, voice memos, files) | **Encrypted**, AES-GCM per file. Opening one in another app writes a short-lived decrypted copy into a private (0700) temp folder, and crash leftovers are swept. |
| Automatic backups | **Encrypted** whole-file |
| `.ojenc` exports | **Encrypted** with a passphrase key (PBKDF2-HMAC-SHA256 to AES-GCM). This key is independent of the Keychain key, so the archive opens on any Mac. |
| Titles, tags, moods, dates, flags (pinned, favorite, hidden, archived, trashed), notebook names | **Plaintext** metadata in SQLite |
| Full-text index (`entries_fts`) | Titles and tags only (plaintext). Bodies are never indexed. Migrations purge postings that older builds left, and FTS5 secure-delete is on where SQLite supports it. |
| Check-ins, metrics, habits, templates, settings | **Plaintext** |
| Plain exports (Markdown, JSON, HTML, PDF) | Plaintext. The user chooses the destination. |

Body search decrypts in memory. Titles, tags and other metadata are readable by anything
that can read the database file, and the UI copy says so: "Entry bodies are encrypted".
Encrypting metadata would mean a schema change plus an in-memory index, and it is not done
today.

**Hidden entries** use a visibility lock, not a second key. `BiometricAuth` (Touch ID or
the account password through `LAContext`) unlocks them per session. While locked, every
surface masks them: lists, search, Today, Insights, goals, Spotlight, widgets, Siri, AI and
export previews. **App Lock** is a separate gate over the whole window.

## Launch gate

`LaunchGateView` is the first thing the window shows. Building `ContentView` opens the
database and decrypts entries, which needs the Keychain key. When macOS asks the user to
allow that access, the read blocks. The gate therefore:

1. draws a window right away and never touches the database itself;
2. fetches the **existing** key on a background thread, in load-only mode, so it never mints one;
3. only then builds `ContentView` (wrapped in the App Lock gate) and the data layer.

The launch gate must never open the database or mint a key. An unwritable journal opens
read-only with an explanation.

## On-device AI and privacy

- `SmartAssist` uses Apple's on-device Foundation Models only. It is off by default
  (opt-in in Settings), refuses hidden and empty entries, and hides itself when the model
  isn't available. Insights "Themes & tone" uses Apple's NaturalLanguage framework on the Mac.
- Spotlight indexing is opt-in and indexes non-hidden titles only. It never indexes bodies
  or tags.
- The only networking code the app owns is the update check: direct channel only, off by
  default, one ephemeral HTTPS GET to the GitHub Releases API at most daily, state in
  UserDefaults. The pure parts (semver, JSON, trusted hosts, schedule) are in
  `OmegaJournalCore/UpdatePolicy.swift` and tested without a network. MapKit (the Map
  and Add context's place lookup) talks to Apple. No journal content leaves the Mac unless
  the user exports, shares or prints. `packaging/PrivacyInfo.xcprivacy` declares no
  tracking and no collected data.
- MetricKit payloads are stored locally (newest 30, `0700`/`0600`), never sent.
  [security.md](security.md) is the user-facing version of this section.

## Testing

`swift test` runs both test targets. `OmegaJournalCoreTests` covers the pure logic.
`OmegaJournalTests` drives `JournalViewModel`, `DatabaseManager` and hosted views against
temporary databases and never touches the real journal or the real Keychain.

- **Test mode.** Inside a test runner, `TestRunnerIsolation.ensure()` runs before the
  journal location or the key is resolved. It points `OMEGA_JOURNAL_TEST_DATABASE_PATH` and
  `OMEGA_JOURNAL_TEST_ATTACHMENTS_PATH` at one folder per run
  (`<tmp>/oj-tests-shared-<uid>-<checkout hash>/run-<pid>`, `TestSharedEnvironment.root`),
  and `JournalCrypto` uses an ephemeral in-memory key. Folders of finished runs are removed
  at the next start. Suites need no setup for this.
- **Private journals.** A test that asserts on counts, empty lists or settings uses
  `TestJournal` / `withTestJournal` (`Tests/OmegaJournalTests/Support/`), a journal of its
  own under the run folder that is deleted afterwards. `TestSQL.run` hand-builds or corrupts
  fixtures, `FailingWriter` injects save failures, `TestHost` hosts and settles views.
- **Waiting.** `TestWait.until { … }` polls (10 ms) instead of sleeping past the 700 ms
  autosave debounce; `TestWait.pendingAutosave(vm)` + `settled(_:)` waits for the queued
  save itself; `TestSleepGate` stands in for code that sleeps. `TestClock.awayFromMidnight()`
  keeps wall-clock tests off a day boundary.
- **Migrations.** `Fixtures/migrations/schema-vNN.sql` (V9–V14, made-up content) are
  journals as each schema left them; `MigrationFixtureTests` seals the bodies with the
  test key, opens each with `DatabaseManager` and checks every row survives.
  `scripts/make_migration_fixtures.py --check` keeps them in step with the generator.
- **Process-wide state.** `.serialized` only orders tests inside one suite.
  `BiometricAuth.shared` (the hidden-entry lock) is global, so tests that flip it or
  assert on masking through a view model carry `.lockState`. That trait gives them one
  process-wide mutex, while everything else still runs in parallel.
- **Determinism.** Date logic takes explicit calendars and time zones. Layout tests don't
  depend on this Mac's fonts or scroller style. Code that needs macOS 26 frameworks is
  tested through a seam. The 10,000-entry scale suite (`JournalScaleTests`) runs only with
  `OJ_SCALE_TESTS=1`.

Locally, `swift test` runs in parallel. That is the default and it is how the suite is
kept honest. CI still runs `swift test --no-parallel`: parallel runs are proven on a
developer Mac but not yet on the smaller CI runners, and new suites must be checked for
`.lockState` first. Drop the flag once parallel CI has run green for a while.

CI (`.github/workflows/ci.yml`) runs on `macos-26` with a pinned Xcode. Every action is
pinned to a commit SHA (tag in a comment). Jobs:

- **Build and test.** Builds with the warnings gate (`scripts/check_warnings.sh`, baseline
  in `scripts/warnings-baseline.txt`), then runs the tests and the scale suite. `.build` is
  cached per toolchain, and `scripts/restore_mtimes.py` makes the cache usable after checkout.
- **Package.** Builds `build_app.sh` and `make_mas.sh --dev` ad-hoc signed, with no
  secrets, and checks both bundles with `scripts/verify_bundle.sh`. That script also runs
  locally on any built app.
- **SwiftLint.** `.swiftlint.yml` enables correctness rules plus repo guards (custom
  rules). `--strict`, no baseline: any finding fails. The custom rules replace tests that
  used to grep source files: no fixed `Task.sleep(nanoseconds:)` in tests, no
  `FileManager.default.temporaryDirectory` for app data, `VACUUM INTO` only in
  `DatabaseSnapshot`, no view-builder chart symbols, no quote-doubled SQL, no all-caps label
  literals, no `.foregroundColor(` modifier, and theme radii and colours instead of literals
  in views.
- **Script checks.** ShellCheck on every script (release pipeline included), action SHA
  pins, Python syntax, migration fixtures vs. generator, and
  `scripts/check_deployment_target.sh`.
- **Test on macOS 15** (oldest hosted macOS, Xcode 26.3 / Swift 6.2) and **Thread
  Sanitizer** (`swift test --sanitize=thread`). Both are required and cache `.build` under
  their own keys. Tooling suites (`.tags(.tooling)`) skip themselves under TSan.

**macOS 14.** The deployment target is macOS 14, but GitHub no longer hosts macOS 14
runners and Xcode 26 (Swift 6.2, the manifest's tools version) needs macOS 15.6 or later, so
no CI job runs on 14. The compiler enforces API availability against the 14.0 target, and
`check_deployment_target.sh` fails if `Package.swift`, either Info.plist template,
`verify_bundle.sh`, the cask or the README disagree, or if a built bundle's
`LC_BUILD_VERSION` minos isn't 14.0. Test on a real macOS 14 machine before a release.
