-- Data/Changelog.lua: in-game Change Log content. Single source of truth; updated at every release.
-- Pure data, no WoW calls. entries[1] is the NEWEST and its version MUST equal the .toc "## Version".
-- kind is one of New | Changed | Fixed | Removed. Player language, no ticket IDs.
-- Non-ASCII characters are written as decimal byte escapes: em dash = \226\128\148, middle dot = \194\183.
local addonName, ns = ...

ns.ChangelogData = {
  caption = "Maintained by Vapok",
  entries = {
    { version = "0.1.0", notes = {
      { kind = "New", text = "Five tabs along the bottom of the window: Selling, Buying, Services, Trade Chat and Advertise. Each tab has a rounded crimson count badge so you can see what is waiting." },
      { kind = "New", text = "All and Relevant toggle on Selling, Buying and Services. All is the default, and each tab remembers its own choice." },
      { kind = "New", text = "All shows every live listing in the category. Listings that fit your character are highlighted in gold and tagged with the reason, such as Watchlist, Your Profession, Known Recipe or Class Service." },
      { kind = "New", text = "Relevant shows only the listings that fit your character: recipes you know, class services, items in your bags, profession requests and your Watchlist." },
      { kind = "New", text = "Lockbox and junkbox skill filtering: boxes above your Lockpicking skill are left out of Relevant, and boxes you can open show the skill they need. Works with plain text and linked items." },
      { kind = "New", text = "Trade Chat tab: a quiet, live view of Trade with a Trade Only / All switch, a compose bar, Shift-click links, a 255-character limit, and Up and Down arrows to recall what you sent." },
      { kind = "New", text = "Trade is hidden from your default chat windows out of the box. Turn it on or off from the footer, or with Hide Trade lines in default chat windows in Options." },
      { kind = "New", text = "City launcher: a TradeChatUI button on your chat window appears in major cities. Its badge counts only Relevant matches you have not seen yet, and a one-time tip explains it on your first visit." },
      { kind = "New", text = "Advertise tab with a Saved Templates bar at the top. Pick a profession chip to see its recipes, with a live recipe count for each crafting profession, plus Class Services and Bag Items. Each chip has its real profession or bag icon and a rounded crimson count badge." },
      { kind = "New", text = "Recipe list with a search box and a difficulty dot on each recipe: orange, yellow, green or grey. Open a profession window once so TradeChatUI can scan your recipes." },
      { kind = "New", text = "Skill level tokens: %sl%, %skill_level% and %lockpicking% are replaced with your live skill when you post. A live preview shows the result as you type." },
      { kind = "New", text = "Repeat timer and a single status line. The READY \226\128\148 Click to Post button pulses when an ad is ready. Every post needs a real click, so nothing is sent automatically." },
      { kind = "New", text = "Footer bar along the bottom shows your counts, and it tightens up in narrow windows. On the Advertise tab, your campaign status appears once, right beside the Start campaign and Stop campaign buttons." },
      { kind = "New", text = "Change Log window: the scroll icon in the header opens this log any time, and it opens once after each update. Escape closes it first." },
      { kind = "New", text = "Options page in the game's Settings menu, and a per-character Watchlist you can rename right in the list. Reset to Defaults restores account-wide settings and keeps your Watchlist and ad templates." },
      { kind = "New", text = "Native Warcraft look: window frames, panels, buttons, insets and scrollbars follow the game's own interface style, with gold-trimmed crimson buttons and a clearer layout on the feed, Trade Chat and Advertise pages." },
    } },
  },
}
