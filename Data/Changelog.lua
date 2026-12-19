-- Data/Changelog.lua: in-game Change Log content. Single source of truth; doc-editor edits this every release.
-- Pure data, no WoW calls. entries[1] is the NEWEST and its version MUST equal the .toc "## Version".
-- kind is one of New | Changed | Fixed | Removed. Player language, no ticket IDs, ASCII plus only "—" and "·".
local addonName, ns = ...

ns.ChangelogData = {
  caption = "Maintained by Vapok",
  entries = {
    { version = "0.1.0", notes = {
      { kind = "New", text = "Your Trade feed: Trade lines sorted into Selling, Buying and Services tabs, with an All / Relevant filter that keeps just the posts that matter to you (requests you can fill, offers you may want)." },
      { kind = "New", text = "Profession and service matching: requests are checked against your known recipes, class services, bag items and Watchlist, so the lines that fit you float to the top." },
      { kind = "New", text = "Lockbox and junkbox filtering: boxes above your Lockpicking skill are left out of Relevant, and the skill needed is shown on the boxes you can open. Works with plain text and linked items." },
      { kind = "New", text = "Trade Chat tab: a calm, live view of the Trade channel with a Trade Only / All switch, a compose bar, and a Jump to latest button when you scroll up." },
      { kind = "New", text = "Trade is hidden from your default chat windows by default. Untick Hide Trade lines in default chat windows in Options to bring it back." },
      { kind = "New", text = "Advertise tab: build Trade ads from bag items, known recipes, class services and saved templates, then post them with one click on a repeat timer." },
      { kind = "New", text = "Skill level tokens: %sl%, %skill_level% and %lockpicking% in an ad are swapped for your live skill in that profession when you post, so a rank-up needs no edit." },
      { kind = "New", text = "The Post Ad button pulses when an ad is ready. Every post needs a real click or key press, so the addon never posts on its own." },
      { kind = "New", text = "City launcher: a TradeChatUI button next to your chat window appears in major cities, with a count of new matches and a one-time tip on your first visit." },
      { kind = "New", text = "Options and Watchlist: a TradeChatUI page in the Settings menu. Your Watchlist is saved per character, and you can rename entries right in the list." },
      { kind = "New", text = "Change Log window: the scroll icon in the window header opens this log any time. It also opens once after each update." },
    } },
  },
}
