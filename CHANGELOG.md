# Changelog

All notable changes to TradeChatUI are listed here. This file follows the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format, and version numbers follow [Semantic Versioning](https://semver.org/).

## [0.1.0] - 2026-12-19

First release.

### Added

- **Five tabs along the bottom:** Selling, Buying, Services, Trade Chat, and Advertise. Each tab has a rounded crimson count badge so you can see what is waiting.
- **All / Relevant toggle** on Selling, Buying, and Services. All is the default, and each tab remembers its own choice.
  - **All** shows every live listing in the category. Listings that fit your character are highlighted in gold and tagged with the reason, such as Watchlist, Your Profession, Known Recipe, or Class Service.
  - **Relevant** shows only the listings that fit your character: recipes you know, class services, items in your bags, profession requests, and your Watchlist.
- **Lockbox and junkbox skill filtering.** Boxes above your Lockpicking skill are left out of Relevant, and boxes you can open show the skill they need. This works with plain text and linked items.
- **Trade Chat tab.** A quiet, live view of Trade with a Trade Only / All switch, a compose bar, Shift-click links, a 255-character limit, and Up and Down arrows to recall what you sent.
- **Trade hidden from default chat windows.** Trade stays out of your normal chat windows out of the box. Turn it on or off from the footer, or with **Hide Trade lines in default chat windows** in Options.
- **City launcher.** A TradeChatUI button on your chat window appears in major cities. Its badge counts only Relevant matches you have not seen yet. A one-time tip explains it on your first visit.
- **Advertise tab.** A **Saved Templates** bar sits at the top. Below it, pick a profession chip to see its recipes, with a live recipe count for each crafting profession, plus Class Services and Bag Items. Each chip has its real profession or bag icon and a rounded crimson count badge.
  - Each recipe has a search box and a difficulty dot: orange, yellow, green, or grey.
  - Open a profession window once so TradeChatUI can scan your recipes.
- **Skill level tokens.** `%sl%`, `%skill_level%`, and `%lockpicking%` are replaced with your live skill when you post. A live preview shows the result as you type.
- **Repeat timer and status line.** The **READY — Click to Post** button pulses when an ad is ready. Every post needs a real click, so nothing is sent automatically.
- **Footer bar** along the bottom shows your counts, and it tightens up in narrow windows. On the Advertise tab, your campaign status appears once, right beside the **Start campaign** and **Stop campaign** buttons.
- **Change Log window.** The scroll icon in the header opens the log at any time, and it opens once after each update. Escape closes it first, and a second Escape closes the main window.
- **Options and Watchlist.** A TradeChatUI page in the game's Settings menu. Your Watchlist is saved per character, and you can rename entries right in the list.
- **Native Warcraft look.** Window frames, panels, buttons, insets, and scrollbars follow the game's own interface style, with gold-trimmed crimson buttons and a clearer layout on the feed, Trade Chat, and Advertise pages.
- **Reset to Defaults** in Options. It restores account-wide settings and shows the one-time tips again. Your Watchlist and ad templates are kept.
- Slash commands: `/tcui`, `/tcui options`, `/tcui ad`, `/tcui watch <item or link>`, and `/tcui help`.
