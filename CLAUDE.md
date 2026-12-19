# TradeChatUI (`TradeChatUI`)

Addon-specific domain rules and architecture invariants for **TradeChatUI**, targeting **World of Warcraft: Forever (`1.60.1`, Interface `16001`, `AllowLoadGameType: standard, camelot`)**.

## Identity
- **Ticket Prefix**: `TCUI` (branches: `feat/tcui-XXX-<slug>` or `fix/tcui-XXX-<slug>`)
- **GitHub Repo**: `Vapok/TradeChatUI`
- **In-Game Self-Test**: `/tcui test`

## Conventions
- Never pollute `_G`; use the addon namespace table (`local addonName, core = ...`).
- Account for WoW Forever `"First Last"` character names and Midnight `12.1.5` UI engine APIs.
