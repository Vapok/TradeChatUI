# Changelog

All notable changes to TradeChatUI are listed here. This file follows the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format, and version numbers follow [Semantic Versioning](https://semver.org/).

## [0.1.0] - 2026-12-19

First release.

### Added

- **Personal Relevance Feed.** Trade lines that match what you can make or need show up in two tabs: **I Can Help** (requests you can fill) and **I Might Buy** (sale listings that match what you want). General chatter is left out.
- **Profession and service matching.** Requests are checked against the recipes you know, your class services, items in your bags, and your Watchlist, so the lines that fit you rise to the top.
- **Lockbox and junkbox skill filtering.** Lockboxes and junkboxes above your current Lockpicking skill are left out of I Can Help. The skill you need is shown on the boxes you can open. This works for plain-text Trade messages and for linked items.
- Listings stay in the feed for a set time after their last post. The default is 5 minutes, and you can change it from 1 to 15 minutes in Options.
- Repeat posts from the same sender update one row instead of stacking up in the list.
- A search box filters the feed by item, sender, or reason.
- **Browse Trade Chat jump.** When the feed is empty or has nothing to show yet, a **Browse Trade Chat** button takes you straight to the Trade Chat tab.
- **Snoozed senders** list. Snooze a sender to hide their posts for a while, and use **Unsnooze** to bring them back early.
- Row buttons: **Whisper** opens a whisper with your prefilled message (nothing is sent until you press Enter), **Snooze** hides the sender, and **Dismiss** removes that one listing.
- **Trade Chat tab.** A quiet, messenger-style scrollback of Trade messages with:
  - A **Trade Only** / **All** switch.
  - A **Jump to latest** button when you have scrolled up.
  - An optional unread dot on the tab (off by default).
  - Shift-click to link items and spells into your message.
  - A character counter that shows how much of the 255-character limit you have used.
  - Up and Down arrows to recall messages you have sent.
- **Trade hidden from default chat windows by default.** Trade lines stay out of your regular chat tabs until you untick **Hide Trade lines in default chat windows** in Options.
- **Outbound Advertiser.** Build an ad from items in your bags, recipes you know, your class services, or saved templates. Set a repeat timer. The first post is ready as soon as you press Start, and later posts wait for the timer. Built-in anti-spam guardrails limit how often ads can go out.
- **Skill-level tokens for ads.** `%sl%` and `%skill_level%` are replaced with your live skill in the profession named in the ad when you post. `%lockpicking%` works the same way for lockpicking ads. Ads are never posted with a stale number.
- The **Post Ad** button pulses when an ad is ready. You can also bind a key to Post Ad. The game requires a real click or key press for every post, so the addon never posts on its own.
- Beveled tabs, checkmarks, and custom icons throughout the window, plus a clearer **CAPTURED (ALL)** / **YOUR MATCHES** footer so you can tell at a glance what the feed has caught.
- **City launcher.** A button attached to your chat window that appears automatically in major cities. It shows a count of unseen matches and glows gold when an ad is ready. A one-time tip explains it on your first city visit. The `/tcui` command works anywhere.
- **Options and Watchlist.** A TradeChatUI page in the game's Settings menu. Each character has its own Watchlist: Shift-click an item to add it, and rename entries inline.
- **Change Log window.** A standalone window, opened from the scroll icon in the TradeChatUI header. It shows the current version and opens once automatically after each update. Pressing Escape closes it first, and a second press closes the main window.
- **Reset to Defaults** in Options. It returns account-wide settings to their starting values and shows the one-time tips again. Your per-character Watchlist and ad templates are kept.
- Slash commands: `/tcui`, `/tcui options`, `/tcui ad`, `/tcui watch`, and `/tcui help`.
- Profession tip: open each profession window once so TradeChatUI can learn your recipes.
