# Security policy

Omega Journal stores private writing, so we take reports seriously.

## Reporting a vulnerability

Please **do not open a public issue** for anything that could expose journal
content, encryption keys, or hidden entries.

Instead, use GitHub's private
[**Report a vulnerability**](https://github.com/Eplisium/omega-journal/security/advisories/new)
form. Include the macOS version, the app version or commit, and steps to
reproduce. You'll get an acknowledgement within a few days.

## Scope

In scope: entry/attachment encryption, Keychain key handling, hidden-entry
locking, backups and restore, import/export, and anything that leaks content
to disk, logs, or Spotlight unexpectedly.

Also in scope: the update check (direct download only), which must never send
anything but its one request, and the local diagnostics folder, which must
never hold journal content.

[docs/security.md](docs/security.md) describes what is encrypted, what isn't,
and everything the app sends over the network. Known boundaries listed there
(for example, titles, tags and moods are stored as plain metadata) are not
vulnerabilities, but reports that improve on them are welcome as normal issues
or PRs.

## Supported versions

Fixes land on `main` and ship in the next release. Only the latest release
(see [Releases](https://github.com/Eplisium/omega-journal/releases) and
[CHANGELOG.md](CHANGELOG.md)) gets security fixes. Release downloads are
signed with a Developer ID and notarized by Apple; each DMG has a `.sha256`
checksum next to it.
