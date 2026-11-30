---
title: Omega Journal Privacy Policy
url: https://unknownprojects.net/omega-journal/privacy
effective: "[set on publish]"
source: docs/site/privacy.md in github.com/Eplisium/omega-journal
---

<!--
Ready to publish at https://unknownprojects.net/omega-journal/privacy. It covers both the
Mac App Store version and the direct download (DMG / Homebrew). Before publishing:
  1. Set the effective date (above and in the first paragraph).
  2. Confirm the contact address (marked TO CONFIRM).
  3. If the update check (direct download only) hasn't shipped yet, remove its row and its
     paragraph. The same goes for the Diagnostics paragraph.
Keep it in step with docs/security.md and the app. Any change to what the app sends gets a
new effective date here first.
-->

# Omega Journal Privacy Policy

*Effective date: **[set on publish]***

Omega Journal is a journal app for the Mac, made by Zach Gladfelter (Unknown Projects). It was
built so that your writing stays yours. **We don't collect any of your data.** There are no
accounts, no analytics, no advertising and no tracking, and the app never sends your writing to
us or to anyone else.

This policy covers the Mac App Store version and the version downloaded from GitHub or
installed with Homebrew. Where they differ, it says so.

## What the app stores, and where

Everything you create stays **on your Mac**:

- your entries, titles, tags, moods, notebooks, templates, goals, check-ins and settings;
- attachments you add (photos, files, voice memos);
- automatic backups of your journal.

**Encryption.** Entry text, earlier versions of entries, attachments and backups are encrypted
on your Mac with AES-256-GCM (Apple CryptoKit). The key stays in your Mac's Keychain and never
leaves this Mac.

**What isn't encrypted.** To keep search and the sidebar fast, titles, tags, moods, dates, word
counts and check-ins are stored without encryption in the journal file. Anyone who can open
your Mac user account and its files could read them. A strong account password and FileVault
protect them.

## What we collect

Nothing. Omega Journal:

- has no user accounts or sign-in;
- has no analytics, advertising, tracking or third-party code;
- never sends your entries, attachments or check-ins anywhere;
- doesn't share data with anyone, because we never receive any.

If you have chosen to share analytics with Apple in macOS settings, Apple may share crash
reports with developers without identifying you, under Apple's own privacy policy.

## When the app uses the network

Omega Journal works fully offline. These features contact a service, and none of them sends
your writing:

| Feature | When | What is sent | To |
|---|---|---|---|
| **Add a place to an entry** | Only if you turn on Add context's Place source and then add context | Your current location, to find the name of the place | Apple, through Apple Maps |
| **Map of your entries** | When you open the Map | Requests for map images of the area you're looking at | Apple, through Apple Maps |
| **Update check** (download version only) | Off unless you turn it on, then at most once a day, or when you choose Check for Updates… | A request for the latest version number. No identifiers, only the app's version number. | GitHub |

These are the only network uses: Apple's MapKit (map images and place-name lookups) and, in
the download version only, the optional update check. The Mac App Store version can make
outgoing connections only so MapKit works; it has no networking code of its own.

Apple Maps requests are handled by macOS under
[Apple's privacy policy](https://www.apple.com/legal/privacy/). GitHub requests are covered by
[GitHub's privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).
GitHub can see your IP address, as any website can. We don't receive or keep any of this.

The App Store version doesn't include the update check. The App Store handles its updates.

## Help with writing stays on your Mac

On Macs with Apple Intelligence (macOS 26 or later), you can turn on writing suggestions, Go
deeper questions and Ask your journal. They run on Apple's on-device model, and your text isn't
sent to a server. Voice memo transcription uses on-device speech recognition, so your audio
isn't sent either. None of this is ever used on entries you have hidden.

## Permissions the app may ask for

The app asks only when you use the feature that needs it. You can change your answer any time
in **System Settings → Privacy & Security**.

- **Microphone:** to record a voice memo for an entry. Recordings are encrypted and stored with
  that entry.
- **Speech recognition:** to transcribe a voice memo on your Mac.
- **Location:** to add your current place to an entry with Add context.
- **Calendars:** to add today's events to an entry with Add context. Events are read on your
  Mac.
- **Photos:** to add photos from that day to an entry. Photos are read on your Mac, and only
  the ones you add are copied, encrypted, into the journal.
- **Touch ID or your Mac password:** to unlock hidden entries and App Lock. macOS performs the
  check itself. The app only learns whether it succeeded and never sees your fingerprint or
  password.
- **Files you choose:** for imports, exports, attachments and backup folders, the app can open
  only the files and folders you pick.
- **Notifications** (optional): writing reminders scheduled on your Mac.

## Things that leave the app because you asked

Some actions put readable copies of your writing outside the app's encrypted storage, because
that's what they're for:

- **Exports** (Markdown, JSON, HTML, PDF, EPUB book, print) are ordinary readable files saved
  where you choose. A passphrase-protected export is available.
- **Opening an attachment** in another app creates a temporary decrypted copy. It is removed
  when Omega Journal next launches or quits.
- **An extra backup folder** you choose may be synced by another service, such as iCloud Drive
  or Dropbox, under that service's terms. The backups in it are still encrypted.
- **Spotlight** (off by default): if you turn it on, the titles of entries that aren't hidden
  are added to your Mac's own Spotlight index. Entry text is never added.
- **Widgets and Shortcuts** show counts, your streak and the day's prompt, never your entries.
  Shortcuts you build can read or add to entries only when you run them.
- **Diagnostics:** macOS may give the app performance and crash reports (for example hangs and
  memory use). Omega Journal keeps the newest 30 as files on your Mac, which contain no journal
  content, and never sends them. If you want to, you can attach them to an email to us
  (Help › Reveal Diagnostics shows them).

## Children

Omega Journal doesn't collect personal information from anyone, including children.

## Deleting your data

Your journal is deleted only when you delete it.

- **App Store version:** quit and delete the app. Then in Finder, choose Go › Go to Folder…, enter
  `~/Library/Containers/`, and move the `com.eplisium.omega-journal` folder (shown as "Omega
  Journal") to the Trash.
- **Download version:** quit and delete the app, then move
  `~/Library/Application Support/OmegaJournal` to the Trash. With Homebrew,
  `brew uninstall --zap --cask omega-journal` does this for you.

Backups and exports you saved elsewhere stay where you put them. To remove the encryption key,
open Keychain Access and delete the item named `com.omegajournal.encryption`. Only do this if
you no longer need any of your encrypted backups, because they can't be opened without it.

## Changes

If this policy changes, the new version will be posted on this page with a new effective date.
The app will never start collecting data without saying so clearly, in the app and on this
page, first.

## Contact

Privacy questions: **support@unknownprojects.net** *(TO CONFIRM before publishing)*

Developer: Zach Gladfelter (Unknown Projects)

How the app protects your journal, in more detail:
[Security and privacy in Omega Journal](https://github.com/Eplisium/omega-journal/blob/main/docs/security.md).
