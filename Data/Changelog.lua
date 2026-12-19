-- Data/Changelog.lua: in-game Change Log content (TCUI-009). Single source of truth; doc-editor edits this every release.
-- Pure data, no WoW calls. entries[1] is the NEWEST and its version MUST equal the .toc "## Version".
-- kind is one of New | Changed | Fixed | Removed. Player language, no ticket IDs, ASCII plus only "—" and "·".
local addonName, ns = ...

ns.ChangelogData = {
  caption = "Maintained by Vapok",
  entries = {
    { version = "0.1.0", notes = {
      { kind = "New", text = "Your Trade feed: Trade chat sorted into I Can Help and I Might Buy, matched to your professions, class services, bag items and watchlist." },
      { kind = "New", text = "Trade Chat tab: a calm, live view of the Trade channel with a compose bar, so you can read and post without the spam in your regular chat windows." },
      { kind = "New", text = "Advertise tab: build your Trade ads from bag items, recipes, services and saved templates, then send them with one click." },
      { kind = "New", text = "A TradeChatUI button next to your chat window, shown in cities, opens and hides the window." },
      { kind = "New", text = "Hide Trade in chat windows is on by default, so Trade stays out of your regular chat tabs. Untick it at the bottom of the window to bring it back." },
      { kind = "New", text = "This Change Log. Click the scroll icon in the window header any time to read it again." },
    } },
  },
}
