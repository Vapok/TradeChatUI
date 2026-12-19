# TradeChatUI

TradeChatUI gives you a calmer way to keep up with Trade chat. It pulls out the lines that matter to you, gives you a quiet place to read and reply to Trade, and helps you post your own ads without digging through bags and recipe lists.

## Installation

1. Download the latest release.
2. Extract the `TradeChatUI` folder into your game's add-on folder:
   `World of Warcraft/_forever_/Interface/AddOns/TradeChatUI`
3. Start the game (or type `/reload` if you are already in it). Make sure TradeChatUI is enabled in the add-ons list on the character select screen.

## Features

### I Can Help and I Might Buy

The feed watches Trade and shows you two kinds of lines:

- **I Can Help** lists people asking for something you can make, have in your bags, or can provide with your class services.
- **I Might Buy** lists sale posts that match what you need, including items on your Watchlist.

Lines are matched against the recipes you know, your class services, what is in your bags, and your Watchlist. The ones that fit you stay at the top.

Lockboxes and junkboxes get special handling. If a request is for a box above your current Lockpicking skill, it is left out of I Can Help. Boxes you can open show the skill they need. This works for plain-text messages and for linked items.

Listings disappear a few minutes after the last time they were posted. The default is 5 minutes, and you can change it in Options. If someone posts the same thing over and over, you see one row instead of a pile of duplicates.

Each row has three buttons:

- **Whisper** opens a whisper with a message you already wrote. Nothing is sent until you press Enter.
- **Snooze** hides posts from that sender for a while. Use the **Snoozed senders** button at the top to see who is snoozed and to unsnooze anyone early.
- **Dismiss** removes that one listing.

Use the search box at the top to filter the feed by item, sender, or reason. If the feed has nothing to show yet, the **Browse Trade Chat** button takes you to the Trade Chat tab.

### Trade Chat tab

The Trade Chat tab is a quiet place to read Trade and type your own messages.

- Switch between **Trade Only** (no chatter) and **All**.
- If you scroll up, **Jump to latest** brings you back to the newest messages.
- Shift-click an item or spell to link it into your message.
- The counter under the box shows how many characters you have used. Trade messages are limited to 255 characters.
- Press the Up and Down arrows to recall messages you sent earlier.
- You can turn on an unread dot on the tab in Options. The unread dot is off by default.

### Hiding Trade from your chat windows

Trade is hidden from your default chat windows by default, so it stays out of your regular chat tabs. To see Trade in those windows again, open Options and untick **Hide Trade lines in default chat windows**.

### Advertiser

The Advertise tab helps you post ads for your items and services.

1. Pick what you want to advertise. Items can come from your bags, recipes you know, your class services, or a saved template.
2. Set how often the ad should repeat. The first post is ready as soon as you press Start.
3. Press **Post Ad** each time you want to post. The game needs a real click or key press for every post, so the addon does not post for you on a timer.

The Post Ad button pulses when an ad is ready to go. Built-in guardrails limit how often ads can go out, so the addon will tell you when it needs to wait.

### Skill level in your ads

If you advertise a profession service, you can have the ad show your current skill automatically. Type any of these into your ad text:

- `%sl%` or `%skill_level%` is replaced with your live skill in the profession named in the ad, such as `Lockpicking (%sl%)`.
- `%lockpicking%` works the same way for lockpicking ads.

The number is read at the moment you post, so when you rank up you do not need to edit the ad. If TradeChatUI does not know your skill yet, the token is left out of the message and you see a warning.

**Tip for professions:** open each profession window once so TradeChatUI can learn your recipes. After that, recipes you know show up in the Advertiser and in the feed.

### City launcher

When you are in a major city, a TradeChatUI button appears on your chat window. Click it to open or close the feed, the Trade Chat tab, and the Advertiser. The button shows a count of new matches and glows when an ad is ready. The first time you visit a city, a short tip explains the button. The button only shows in cities, but `/tcui` and your keybind work anywhere.

### Options and Watchlist

Open the settings from the gear icon in the TradeChatUI window, or from `/tcui options`. TradeChatUI also has a page in the game's Settings menu.

Your **Watchlist** is saved per character. Add an item by Shift-clicking it into the Watchlist box, or with `/tcui watch <item or link>`. You can rename an entry right in the list.

### Change Log

The Change Log lists what changed in each version. Click the scroll icon in the TradeChatUI window header to open it at any time. It also opens once by itself after each update, and the version number is shown at the top. Press Escape to close it, and press Escape again to close the main window.

## Commands

| Command | What it does |
| --- | --- |
| `/tcui` | Open or close the TradeChatUI window. |
| `/tcui options` | Open the TradeChatUI settings. |
| `/tcui ad` | Open the Advertise tab. |
| `/tcui watch <item or link>` | Add an item to your Watchlist. |
| `/tcui help` | List the commands in the game. |

## Key Bindings

Set these in the game's Key Bindings menu under the **TRADECHATUI** section:

- **Toggle TradeChatUI** opens or closes the window from anywhere.
- **Post Ad** posts your ready ad, the same as clicking the button.

## Resetting settings

The **Reset to Defaults** button in Options puts every account-wide setting back to its starting value. It also shows the one-time tips again, including the city launcher tip. It does not clear per-character data such as your Watchlist or your saved ad templates.

## Release history

See [CHANGELOG.md](CHANGELOG.md) for what changed in each version.
