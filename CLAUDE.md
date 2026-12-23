# TradeChatUI (`TradeChatUI`)

Addon-specific domain rules and architecture invariants for **TradeChatUI**, targeting **World of Warcraft: Forever (`1.60.1`, Interface `16001`, `AllowLoadGameType: standard, camelot`)**.

## Identity
- **Ticket Prefix**: `TCUI` (branches: `feat/tcui-XXX-<slug>` or `fix/tcui-XXX-<slug>`)
- **GitHub Repo**: `Vapok/TradeChatUI`
- **In-Game Self-Test**: `/tcui test`

## Conventions
- Never pollute `_G`; use the addon namespace table (`local addonName, core = ...`).
- Account for WoW Forever `"First Last"` character names and Midnight `12.1.5` UI engine APIs.

## Release Version Sites (doc-editor, every release)
- `TradeChatUI.toc` `## Version`
- **`Data/Changelog.lua`**: prepend a new `entries[1]` (`version` = the `.toc` version; `notes` = `{ kind = "New|Changed|Fixed|Removed", text = ... }`, player language, no ticket IDs, ASCII plus only `—` / `·`). The in-game Change Log window shows `entries[1]` and auto-opens once per new version (account-wide `lastSeenChangelogVersion`). The headless test fails release QA if `entries[1].version` differs from the `.toc`.
- `CHANGELOG.md`, `README.md`, CurseForge description.
- **Approved exception (`v1.0.1`)**: `1.0.1` ships with the `1.0.0` notes. `Data/Changelog.lua` `entries[1]` and `CHANGELOG.md` stay at `1.0.0` for that release (Vapok's approval). Only this exact `.toc` / notes pair is allowed (`SelfTest.ChangelogVersionOK`).

## Named Frames (Esc ordering, AD-02 §7.5)
- Only two named global frames are allowed, because `UISpecialFrames` needs a name: `TradeChatUIMainFrame` and `TradeChatUIChangelogFrame`. Everything else stays unnamed.
- While the Change Log is shown, `TradeChatUIMainFrame` is temporarily removed from `UISpecialFrames`, so the first Esc closes the Change Log only and the second closes the main window.
