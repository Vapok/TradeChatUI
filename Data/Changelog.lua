-- Data/Changelog.lua: in-game Change Log content. Single source of truth; updated at every release.
-- Pure data, no WoW calls. entries[1] is the NEWEST and its version MUST equal the .toc "## Version".
-- kind is one of New | Changed | Fixed | Removed. Player language, no ticket IDs.
-- Non-ASCII characters are written as decimal byte escapes: em dash = \226\128\148, middle dot = \194\183.
local addonName, ns = ...

ns.ChangelogData = {
  caption = "Maintained by Vapok",
  entries = {
    { version = "1.1.0", notes = {
      { kind = "New", text = "Advertise tab shows how your ad will be listed as you type." },
      { kind = "New", text = "A quick tip with WTS, WTB, LF and LFW chips when no tag is set." },
      { kind = "New", text = "Source Browser inserts into an empty ad box add an LFW or WTS tag." },
      { kind = "Changed", text = "WTS, WTB, LF and LFW now count anywhere in a message." },
      { kind = "Changed", text = "LF with an item link lists as Buying; LF for a profession lists as Services." },
      { kind = "Changed", text = "LFW always lists as Services, even when no profession is named." },
    } },
    { version = "1.0.0", notes = {
      { kind = "New", text = "Selling, Buying and Services tabs sort live Trade posts for you." },
      { kind = "New", text = "All or Relevant on each tab; gold rows fit your character." },
      { kind = "New", text = "Trade Chat tab: a quiet, live view of Trade with its own compose bar." },
      { kind = "New", text = "Advertise tab: saved templates, a recipe browser and skill level tokens." },
      { kind = "New", text = "Ads repeat on a timer, and every post still needs your own click." },
      { kind = "New", text = "Lockboxes above your Lockpicking skill are left out of Relevant." },
      { kind = "New", text = "A city launcher on your chat window counts new Relevant matches." },
      { kind = "New", text = "Whispers tab: one thread per player, cleared a while after you leave a city." },
    } },
  },
}
