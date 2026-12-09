# Changelog

All notable changes to Omega Journal are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). Release downloads and checksums are on
[GitHub Releases](https://github.com/Eplisium/omega-journal/releases).

Everything under **Unreleased** is on `main` for the next release.

## [Unreleased]

### Fixed

- **Insights no longer quits when you switch the period.** In the packaged app, changing between
  7 days, 30 days, 3 months, Year and All time could close the app while the mood chart redrew.
- **Insights opens and switches periods without a stall.** Themes & tone used to be worked out on
  the main thread on every period change, which froze the window for longer the more you had
  written. It now runs in the background, in one pass, and a period you already looked at shows
  its themes at once.

### Changed

- **Tests can no longer open your real journal.** A test run that had not chosen its own test
  journal used the one in Application Support, and one such run left an empty copy of every
  entry behind. Test processes are now always sent to a throwaway journal.

## [1.3.0] - 2026-12-01

### Added

- **Ask your journal (⌥⌘A).** Ask a question and get an answer drawn from your entries, with
  links to the entries it used. It runs on Apple's on-device model (macOS 26 and Apple
  Intelligence).
- **Writing help on your Mac.** Suggest a title and tags, and *Go deeper* follow-up questions.
  Both are opt-in and on-device, and never offered on hidden entries.
- **Voice memo transcripts** made on-device, which you can insert into the entry.
- **Map** of the entries that have a place, with clustered pins that open the entry.
- **Add context** (off by default): add your current place, today's calendar events or photos
  from that day to an entry.
- **Book (EPUB) export** for a selection, a notebook, a year or the whole journal.
- **Apple Journal import** from its export folder or zip, with a preview first.
- **More Shortcuts:** append to today, log a mood, and find and open entries. Entries, notebooks
  and tags can be used in Shortcuts.
- **Text size** in Settings scales the whole app.
- **Update check for the direct download:** optional and off by default. Once a day it
  asks GitHub whether a newer version is out and shows the release notes with a Download button.
  Help › Check for Updates… runs it on demand. The App Store version doesn't include it.
- **Local diagnostics:** macOS performance and crash reports (MetricKit) are kept as
  files on your Mac, the newest 30, for you to attach to a bug report. Help › Reveal Diagnostics
  shows the folder. Nothing is sent anywhere.
- **Portable, passphrase-protected backups** (Settings › Data & Backups) that include
  attachments and can be restored on this or another Mac.
- **Complete archive export** with check-ins, habits, notebooks, templates and settings, not
  only entries.
- **Backups while the app is running**, keeping 7 daily, 4 weekly and 12 monthly copies.
- **Undo (⌘Z)** in the Edit menu for trash, archive, hide, pin, favorite and mood, including bulk
  edits. A toast's Undo button does the same, and never undoes twice.
- **Reading preferences:** one font family and line width (narrow, medium, wide) shared by the
  reader and the editor, so switching between them doesn't move the text.
- **App Lock after idle time** (1, 5, 15 or 60 minutes). App Lock also locks when the Mac locks
  its screen, sleeps or starts the screensaver.
- **Open in New Window** (File menu, ⌥⌘O, the row's context menu, or ⌥-double-click) shows one
  entry in a window of its own, behind the same App Lock.
- **A few tips** for the command palette, hidden entries and Ask your journal, each shown once
  and easy to turn off.

### Changed

- Today is one calm writing area with today's prompt, your goals inside it, and quieter Recent
  and On This Day rows.
- Settings is a native Settings window with a pane toolbar.
- Insights has four clear tiles with units, correlations in plain language and labelled chart
  axes.
- The command palette uses one ranking for commands and entries and highlights matches.
- Entry rows use short relative dates and spelled-out word counts. One mood-face table is used
  everywhere (Bad is 🙁).
- The reader shows backlinks only when something links to the entry.
- Faster typing: about a third less CPU in a short entry and about half in a very long one
  (62,000 characters), and less work each time a save happens.
- The editor's toolbar is a single row when the window is wide enough: Done, mood, formatting,
  Tags (a button that opens the tag editor), mode and tools. Narrower windows keep two rows.
- Settings: the reading font and line width rows come first and apply to reading and writing;
  goal fields share one width; Add context and Updates rows use the same switches as the rest.
- The App Store build may make outgoing connections (`network.client`) so Apple's MapKit can load
  the Map and look up place names. The app has no networking code of its own there.
- A single click in the list opens an entry immediately, and row thumbnails are decoded off the
  main thread.
- Keyboard shortcuts no longer clash with standard macOS ones: Edit Entry is ⌘↩ (was ⌘E), Zen
  Mode ⇧⌘↩ (was ⌃⌘F), Pin ⌃⌘P (was ⇧⌘P), Favorite ⌃⌘L (was ⇧⌘S), Duplicate ⌘D (was ⌃⌘D) and Ask
  your journal ⌥⌘A (was ⇧⌘A).
- With two windows open, menu commands act on the front window only, and menu titles follow it
  (Pin / Unpin, Favorite / Unfavorite).
- Quick Capture stays in the menu bar after the last window closes; the app keeps running while
  the menu bar item is shown.
- Calendar, Insights, the Map empty state and the sidebar are more consistent with standard Mac
  controls, and the Paper theme has better contrast.
- Insights' four tiles always fill their row: four across, or two by two in a narrow window.

### Fixed

- A failed read never makes the journal look empty.
- Place coordinates are kept when the editor saves.
- Voice memos stay in the private temporary folder, and App Lock clears them away.
- Suggested titles use sentence case.
- Cancelling a transcription stops it and removes its temporary audio.
- Done on a new entry that has only added context no longer keeps an empty entry.
- Backups are built in memory and encrypted before they are written, so no unencrypted copy of the
  database lands in the backups folder.
- Exports say so when an entry or attachment couldn't be read, instead of reporting success.
- Restoring after a failed close no longer deletes the live journal's write-ahead log.
- Recent searches are stored encrypted.
- Toasts are announced to VoiceOver, and the remaining unlabelled buttons have labels.
- `omegajournal:` links without `//` (such as `omegajournal:on-this-day`) open the right view on
  macOS 15.
- When a pin, favorite, mood, archive, hide, trash, restore or delete can't be written, the entry
  stays as it was and the app says so, instead of showing a change that didn't happen. Actions on
  a selection apply to every entry or to none.
- A new entry, a reader edit or a Shortcut that couldn't be saved is kept and retried, and the
  Shortcut no longer reports success. An entry with unsaved changes can't be permanently deleted
  until it has been saved.
- Spotlight titles (if you turned them on): hiding or trashing an entry removes its title straight
  away. A removal that fails is retried, also after a relaunch and after you turn the option off.
- The clean-up that scrubs old unencrypted text from the database file after an upgrade is
  finished on a later launch if it was interrupted.

### Performance

- Decrypted bodies are cached and decrypted in parallel batches; saves and single-entry reads
  reuse prepared statements.
- Search runs off the main thread with prepared, indexed matching.
- After trash, restore, archive, hide, bulk and tag edits, only the changed rows are reloaded.
- The link graph layout is faster and stops animating once it settles.
- Faster launch: less work before the window appears, and SQLite tuning.
- The decrypted-body cache has a memory limit.

### Security

- A new [security and privacy write-up](docs/security.md) covers what is encrypted, what isn't,
  and what the app sends over the network.

### Development

- Releases check their preconditions before building: a clean tree, on `main` and equal to
  `origin/main`, a new tag, a matching `VERSION`, and green CI for the commit. They also archive
  debug symbols (`dist/*.dSYM.zip`) and write the Homebrew cask update
  (`scripts/make_cask_bump.sh`).
- CI pins every action to a commit SHA, runs ShellCheck on every script, fails SwiftLint on new
  findings (older ones are in a baseline), and adds Thread Sanitizer and macOS 15 (Swift 6.2) jobs,
  both required. It also checks that every declaration of the macOS 14 deployment
  target agrees.
- Migration tests start from journals at schema V9 through V14. The test helpers poll instead
  of using fixed sleeps, and stop leaving a temporary folder behind on each run.
- Tracked editor and agent state files were removed. Bundle copyright now says MIT License.

## [1.2.0] - 2026-11-11

### Added

- **Daily check-in on Today:** one quiet line under your writing for sleep, energy, stress, your
  own metrics and habits. Insights uses them to look for patterns.
- **Sharper search:** `"exact phrases"`, `-word` and `-"a phrase"`, the same in the list, Archive,
  Hidden, Trash, the command palette and smart folders.
- **Widgets:** today's words, your streak and a prompt. Widgets never show your entries.
- **Shortcuts and Siri:** new entry, quick capture, Today and your progress.
- **Liquid Glass** on macOS 26 and later.
- **Homebrew:** `brew install --cask eplisium/tap/omega-journal`.
- A new icon.

### Fixed

- Clicking a review reminder opens the review, even when the click launches the app.
- You can restore a version that differs only by its title.
- The reader follows Settings › Reading › Maximum width.
- Clicking a parent tag shows its nested tags. Renaming a tag ignores case.
- "Save this search" saves the whole filter as a smart folder.
- Today rolls over at midnight. Writing goals no longer count locked hidden entries or entries
  dated in the future.
- Streaks, Insights, the heatmap and imports handle daylight-saving changes.
- Empty Trash deletes only the Trash it showed you. Clearing an entry moves it to Trash with Undo.
- Leftover plain-text search data from old versions is removed from the database file.
- Markdown with Windows line endings, Format menu commands, attachment copies and export file
  names.
- VoiceOver names the entry text, the check-in fields and the On This Day cards.

### Changed

- Moved to Swift 6 and Observation, so screens redraw only what changed.

## [1.1.0] - 2026-10-28

### Fixed

- **Safer saving:** a failed save stays visible, keeps your text, says why, and retries. Quitting
  with unsaved changes warns you. Edits made just before switching, creating or trashing an
  entry are no longer dropped. A journal file that can't be written opens read-only and says so.
- **Privacy:** App Lock is enforced. Locked hidden entries no longer leak into Today, filters, the
  tag list, word counts, reading time or the command palette.
- **Import, export and backups:** imports can't write outside the attachments folder. Full exports
  include every notebook. Markdown-folder exports keep attachment links, and re-importing one no
  longer duplicates entries. Restoring a backup reloads notebooks, smart folders and templates.
  Old snapshots are pruned by their real timestamp.
- **Writing:** voice memos are kept when they hit the 10-minute limit or the popover closes, and
  the DMG has the microphone entitlement. Zen mode keeps entries separate and resumes at your
  caret. Fixes for wiki-link completion, "Link it" suggestions, Windows line endings and
  highlighting speed in long code blocks.
- **Browsing:** the sidebar keeps its width and scroll position. Future-dated entries show in
  Calendar but don't count toward This Week, This Month or streaks. Insights stats match the
  selected period. Better VoiceOver labels for rows, filter chips and the command palette.

### Changed

- Settings are grouped into clear sections and show which journal file the window uses.
- Universal build (Apple silicon and Intel), signed and notarized.

## [1.0.2] - 2026-10-10

### Changed

- Signed with a Developer ID and notarized by Apple, so there's no *Open Anyway* step. No app
  changes.

## [1.0.1] - 2026-10-10

### Security

- *Export Entry…* (⌃⌘E) asks for Touch ID or your password before exporting a locked hidden
  entry. Before this, it could export one without asking.

### Fixed

- List previews show plain text instead of raw Markdown.
- The Reflective scope card only appears when you have hidden entries.

## [1.0.0] - 2026-10-10

First release.

### Added

- A native Markdown editor with Write, Split and Preview modes, templates, daily prompts, and
  focus and typewriter modes.
- Local SQLite storage. Entry text, attachments and automatic backups are encrypted with a key
  kept in your Keychain. No account, no cloud, no tracking.
- Tags, notebooks, smart folders, full-text search with operators, `[[linked entries]]`, a
  calendar and On This Day.
- Mood check-ins, writing rhythm and insights.

[Unreleased]: https://github.com/Eplisium/omega-journal/compare/v1.3.0...HEAD
[1.3.0]: https://github.com/Eplisium/omega-journal/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/Eplisium/omega-journal/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/Eplisium/omega-journal/compare/v1.0.2...v1.1.0
[1.0.2]: https://github.com/Eplisium/omega-journal/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/Eplisium/omega-journal/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/Eplisium/omega-journal/releases/tag/v1.0.0
