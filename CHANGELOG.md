# Changelog

## 0.5.0 - 2026-12-22

### Added

- `operator.mjs create --relay-url <url>` also returns `connectCommand`, a
  complete PowerShell command with the single-use code inside. The user pastes
  it and types nothing else.
- The client accepts `-JoinCode`. If the code is rejected, it asks for a new
  one. The desktop shortcut never contains a code.

### Upgrade

Update the Gateway plugin before you send these commands. They download the
client from the Gateway, and older versions do not know `-JoinCode`.

## 0.4.0 - 2026-12-22

### Added

- `operator.mjs create --simple-code` creates a nine-digit code that is easy to
  dictate. It expires after 10 minutes. All numeric codes share a limit of 20
  wrong entries in 10 minutes, then the Gateway answers 429. Long codes are not
  affected.
- `-CreateShortcut` puts a **Temporary Support** link on the desktop. The user
  opens it after a restart and enters a new code. It holds no code or token and
  never starts by itself.
- Client prompts in English, German and Russian, chosen by the Windows display
  language or `-Language`. `JA` and `ДА` approve a command like `YES` when that
  language is shown. Windows Update consent prompts stay in English.
- Three tries to enter the code before the client stops.
- One locally approved Windows Update per session, with verification after
  restarts and optional non-forced restarts (#6).

### Changed

- Bounded, approval-gated sessions retry an unconfirmed command result (#6).
- The client no longer warns about an unconfirmed closure when the Gateway has
  already ended the session.

### Upgrade

Update the Gateway plugin before you create shortcuts. A shortcut downloads the
client from the Gateway, and older versions do not know the new options.
