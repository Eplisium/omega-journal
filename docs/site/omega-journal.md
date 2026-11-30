---
title: Omega Journal — a private journal for your Mac
url: https://unknownprojects.net/omega-journal
description: A calm, private, native Mac journal. Your writing is encrypted on your Mac, with no account, no cloud and no tracking.
source: docs/site/omega-journal.md in github.com/Eplisium/omega-journal
---

<!--
Ready to publish at https://unknownprojects.net/omega-journal. The website repo is separate.
Copy this page there, and copy docs/site/privacy.md to /omega-journal/privacy.
Before publishing:
  - Replace APP_STORE_URL once the App Store listing is live, or remove that button.
  - Images: docs/screenshots/{today,editor,reading,calendar,insights}.png (made-up demo
    journal) and docs/icon.png. New screenshots of the 1.3 Today, Map and Ask panels are
    planned.
  - Lines marked "(1.3)" describe the next release. Keep them only once 1.3 is out
    (see CHANGELOG.md).
-->

# Omega Journal

**A calm, private journal for your Mac.**

Write every day, look back on what mattered, and know that your words stay on your computer.
No account, no cloud, no tracking.

[Download for Mac](https://github.com/Eplisium/omega-journal/releases/latest) ·
[Mac App Store](APP_STORE_URL) ·
`brew install --cask eplisium/tap/omega-journal`

Open source. Free to download from GitHub or Homebrew; $2.99 on the Mac App Store. For macOS 14
Sonoma or later, on Apple silicon and Intel.

![Today in Omega Journal: a quiet place to start writing, with today's prompt](today.png)

## Private by design

- **Your journal stays on your Mac.** There's no account to make and no server holding your
  writing. Omega Journal works fully offline.
- **Encrypted on disk.** Entry text, attachments and backups are encrypted with Apple's
  CryptoKit, using a key kept in your Mac's Keychain.
- **Hidden entries.** Hide anything sensitive. It stays masked everywhere (lists, search,
  Insights, widgets) until you unlock it with Touch ID or your Mac password.
- **App Lock.** Optionally require Touch ID or your password when the app opens.
- **No tracking, ever.** No analytics, no ads and no third-party code.

We're also clear about the limits: titles, tags and moods are stored unencrypted so search stays
fast. [Read how Omega Journal protects your journal.](https://github.com/Eplisium/omega-journal/blob/main/docs/security.md)

## A writing space that gets out of the way

- A fast, native Markdown editor with live preview, split view, and focus, typewriter and Zen
  modes.
- Templates and a gentle prompt for each day.
- Photos, files and voice memos inside your entries, with on-device transcription.
- Text size and themes to suit your eyes: Paper, Sepia, Midnight, High Contrast and more.

![Writing in Markdown with a live preview beside it](editor.png)

## Find your way back

- Notebooks, nested tags, moods, favorites and smart folders.
- Search with `"exact phrases"`, `-exclusions` and filters like `tag:`, `mood:` and `before:`.
- Link entries with `[[double brackets]]` and follow backlinks.
- A calendar, On This Day, and a map of the places you wrote about.
- ⌘K jumps anywhere.

![Browsing a month in the calendar](calendar.png)

## Notice patterns, without pressure

- A quiet daily check-in for sleep, energy, stress and your own habits.
- Insights into your moods and writing rhythm, worked out on your Mac. There's no streak
  guilt.
- Weekly and monthly reviews and a year in review.

![Insights on writing days, words and mood](insights.png)

## Help that stays on your Mac

On Macs with Apple Intelligence, you can turn on suggested titles and tags, *Go deeper*
follow-up questions, and **Ask your journal**, which answers questions from your own entries and
links the entries it used. All of it runs on Apple's on-device model, so your writing isn't sent
to a server. It's never used on hidden entries.

## Around your Mac

- Desktop widgets show today's words, your streak and a prompt, never your entries.
- Shortcuts and Siri can create entries, add to today, log a mood, and find and open entries.
- Quick Capture lives in the menu bar.
- Optional Spotlight search covers titles only.

## Your data stays yours

- Automatic encrypted backups, plus an extra backup folder if you want one.
- Export at any time to Markdown, JSON, HTML, PDF, an EPUB book or a password-protected archive.
- Import from Markdown and text files, Day One JSON and Apple Journal exports.
- Open source under the MIT License, so anyone can check how it works.

## Questions

**Does it sync to my iPhone?** Not yet. Your journal lives on one Mac. Use a password-protected
export to move it to another Mac.

**What if I lose my Mac?** Your Mac's backups (for example Time Machine) and a
password-protected export are your copies. We can't recover a journal, because we never have
it.

**What does the app send over the internet?** None of your writing. Apple Maps is contacted only
when you add a place to an entry or open the Map. The download version can check GitHub for
updates once a day if you turn that on (1.3). See the [privacy policy](/omega-journal/privacy).

**How much does it cost?** The download from GitHub or Homebrew is free. The Mac App Store
version costs $2.99, with no subscription and no in-app purchases, and it supports development.
Both versions have the same features, except that the App Store handles its own updates.

---

Made by Zach Gladfelter at Unknown Projects ·
[Privacy](/omega-journal/privacy) · [Support](/omega-journal/support) ·
[Source code](https://github.com/Eplisium/omega-journal) ·
[Release notes](https://github.com/Eplisium/omega-journal/blob/main/CHANGELOG.md)
