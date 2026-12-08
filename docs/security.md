# Security and privacy in Omega Journal

This page explains, in plain terms, how Omega Journal protects what you write, what it does
not protect, and what it sends over the network. It describes the app as built from this
repository. Each statement points to the code it is based on, so you can check it yourself.

To report a security problem, see [SECURITY.md](../SECURITY.md). Please report it privately,
not in a public issue.

## In short

- **Your journal stays on your Mac.** There is no account, no server, no sync, no analytics, no
  advertising and no third-party code. The app is built only from Apple frameworks.
- **The words you write are encrypted on disk:** entry text, earlier versions of entries,
  attachments and automatic backups.
- **Some things are not encrypted.** Titles, tags, moods, dates and check-ins are stored as
  plain data so the app can search and sort them quickly. Anyone who can read your Mac's files
  can read them.
- **Hidden entries and App Lock hide content behind Touch ID or your Mac password.** They do
  not add a second layer of encryption.
- **Help with writing runs on your Mac.** Suggestions, Ask your journal and voice transcription
  use Apple's on-device models. Your text and audio are not sent to a server for these.

## What is encrypted

Omega Journal uses AES-256-GCM from Apple's CryptoKit. The app does not include any encryption
code of its own.

| What | How it's stored |
|---|---|
| Entry text | Encrypted. Each entry is sealed on its own. |
| Earlier versions of an entry | Encrypted |
| Attachments (photos, voice memos, files) | Encrypted. Each file is sealed on its own. |
| Automatic and manual backups | Encrypted as a whole file |
| Passphrase exports (`.ojenc`) | Encrypted with a key made from your passphrase (PBKDF2-HMAC-SHA256, 250,000 rounds), not with the Keychain key, so they open on another Mac |

**The key.** There is one random 256-bit key. It lives in your login Keychain under the name
`com.omegajournal.encryption`, and it is available only on this Mac
(`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). The App Store version keeps it in its own
data-protection Keychain group. On first launch macOS asks whether Omega Journal may use the
key. Choose **Always Allow**.

**The app won't silently replace a lost key.** If the key is missing while encrypted entries
exist, the app stops and explains the problem. It does not create a new key, because a new key
would leave the old entries unreadable.

Code: [`Encryption.swift`](../Sources/OmegaJournal/Data/Encryption.swift),
[`PassphraseVault.swift`](../Sources/OmegaJournalCore/PassphraseVault.swift).

## What is not encrypted

So that searching, sorting and Insights stay fast, these are stored as plain data in the
journal database (`~/Library/Application Support/OmegaJournal/omega_journal.sqlite3`, or inside
the app's container for the App Store version):

- entry titles, tags, moods, dates and word counts;
- whether an entry is pinned, a favorite, hidden, archived or in the Trash;
- notebook names, smart folders and templates;
- daily check-ins, metrics and habits;
- settings.

The search index holds titles and tags only. Entry text is never written to it. When you
search inside entries, the app decrypts them in memory.

**What this means:** someone who can read the files in your Mac account, or who has a copy of
the database file, can see your titles, tags and moods, but not what you wrote. Choose titles
with that in mind, and use FileVault, a strong account password and screen lock to protect the
whole Mac.

## Hidden entries and App Lock

- **Hidden entries** are masked everywhere until you unlock them with Touch ID or your Mac
  password: in lists, search, Today, Insights, goals, Spotlight, widgets, Shortcuts, the writing
  helpers and export previews. **⌘L** locks them again, and by default they lock when you switch
  to another app. They use the same encryption as every other entry, so hiding an entry stops
  people looking over your shoulder. It doesn't add encryption.
- **App Lock** (off by default) covers the whole window when the app opens and after it has been
  in the background for a while. The content behind it is hidden from VoiceOver as well.
- Exporting a hidden entry asks you to unlock first. If you cancel, a full export leaves hidden
  entries out and tells you it did.

Code: [`BiometricAuth.swift`](../Sources/OmegaJournal/Services/BiometricAuth.swift).

## Help with writing stays on your Mac

- **Writing suggestions, Go deeper and Ask your journal** use Apple's on-device Foundation
  Models (macOS 26 with Apple Intelligence). They are off until you turn them on, and they are
  never offered on hidden entries.
- **Voice memo transcription** uses Apple's speech recognizer with on-device recognition
  required, so the audio isn't sent anywhere.
- **Themes and tone** in Insights use Apple's NaturalLanguage framework on your Mac.

## What the app sends over the network

The App Store version has no networking code of its own. Its one network entitlement,
`network.client` (outgoing connections only), is there because Apple's MapKit needs it in the
sandbox to load the Map's tiles and to look up place names; there is no update check in that
build. The direct
download (DMG or Homebrew) isn't sandboxed, so this list covers everything either version
contacts. Nothing below includes your entries.

| Feature | When | What is sent | To |
|---|---|---|---|
| **Add context → Place** | Only when you turn on the Place source and add context to an entry | Your current location, to look up the place name | Apple, through MapKit |
| **Map** | When you open the Map | Requests for the map images of the area on screen | Apple, through MapKit |
| **Update check** (direct download only) | Off by default. When turned on, at most once a day, or when you choose Help › Check for Updates… | One HTTPS request for the latest release, with no cookies and no identifiers except the app's version in the User-Agent | GitHub (`api.github.com`) |

The place name and coordinates are saved inside the encrypted entry. Calendar events and
photos are read on your Mac and are never uploaded.

Code: [`ContextService.swift`](../Sources/OmegaJournal/Services/ContextService.swift),
[`W2EngUpdateChecker.swift`](../Sources/OmegaJournal/Services/W2EngUpdateChecker.swift).

## Files that leave the journal

- **Exports** in Markdown, JSON, HTML, PDF and EPUB are readable files. They are not encrypted.
  Use a passphrase export (`.ojenc`) when you need an encrypted copy.
- **Opening an attachment in another app** writes a temporary decrypted copy into a private
  folder that only your account can read. The app removes it when it launches or quits. The
  other app may make its own copies.
- **An extra backup folder** that you choose may be synced by iCloud Drive, Dropbox or another
  service. The backups in it are still encrypted.
- **Spotlight** (off by default) adds the titles of entries that aren't hidden to your Mac's own
  Spotlight index. It never adds entry text or tags.
- **Widgets** see only counts, your streak, dates and the day's prompt, never an entry.
- **Diagnostics** (when released): macOS performance and crash reports (MetricKit) are saved as
  JSON files in `Application Support/OmegaJournal/Diagnostics`, the newest 30, readable only by
  your account. They describe the app (for example hangs, crash stacks, memory and disk use) and
  contain no journal content. They are never sent anywhere. Help › Reveal Diagnostics shows
  them, so you can attach them to a bug report if you want to.
- **Logs** in Console mark anything that could be personal as private, so macOS redacts it.

## Backups and recovery

- An encrypted backup of the database is made at most once a day (also while the app keeps
  running), kept 7 daily, 4 weekly and 12 monthly. Normally the copy is built in memory and
  encrypted before it is written. If the in-memory route is unavailable, a temporary plaintext
  SQLite copy is made in a private folder and removed after use; a crash may leave it there until
  cleanup on a later launch. The backup file itself is encrypted.
- **Backups made with the Keychain key open only on this Mac with this key.** To move your
  journal to another Mac, or to keep a copy you can recover from anywhere, use a portable
  backup (`.ojbackup`) or a passphrase export (`.ojenc`). If you forget the passphrase, there is no way to recover it.
- **Database backups don't include attachment files.** A portable backup (Settings › Data &
  Backups › Create…) does, sealed with a passphrase you choose. Keep your own copy of your Mac
  too, for example with Time Machine.

## Things to know

- If you lose the Keychain key and have no passphrase export, your encrypted entries can't be
  recovered. This protects you, and it also means you need a backup plan.
- Deleting an entry overwrites it in the database (`secure_delete` is on). Older backups and
  copies made by other apps are not changed.
- Omega Journal protects your data from other people who use or get hold of your files. It
  cannot protect you from malware running as your user, or from someone who is signed in to
  your Mac while the journal is unlocked.

## Checking these claims

The project is open source under the MIT License. The tests in
[`Tests/OmegaJournalTests`](../Tests/OmegaJournalTests) check, among other things, that bodies
are stored encrypted, that hidden entries stay masked on every screen, that the widget never
receives entry text, and that the App Store version's only network entitlement is outgoing
connections for MapKit. For the
technical detail, see [docs/architecture.md](architecture.md#encryption-model).
