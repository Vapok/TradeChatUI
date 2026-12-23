# TradeChatUI

TradeChatUI gives you a calmer way to keep up with Trade chat. It sorts the posts into tabs, highlights the ones that fit your character, gives you a quiet place to read and reply to Trade, and helps you post your own ads without digging through bags and recipe lists.

## Installation

1. Download the latest release.
2. Extract the `TradeChatUI` folder into your game's add-on folder:
   `World of Warcraft/_forever_/Interface/AddOns/TradeChatUI`
3. Start the game (or type `/reload` if you are already in it). Make sure TradeChatUI is enabled in the add-ons list on the character select screen.

## Tabs

The window has six tabs along the bottom: **Selling**, **Buying**, **Services**, **Trade Chat**, **Whispers**, and **Advertise**. Each tab shows a rounded crimson count badge so you can see what is waiting. The window uses the game's own frames, buttons, and scrollbars.

### Selling, Buying, and Services

These three tabs sort Trade posts for you:

- **Selling** shows WTS posts for goods from all of Trade.
- **Buying** shows WTB posts, and LF posts that link an item, for goods from all of Trade.
- **Services** shows crafting and class services, both offers (WTS or LFW) and requests (LF or WTB).

[![Selling tab with WTS posts sorted for your character](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/selling-tab.png)](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/selling-tab.png)

[![Buying tab with WTB posts from Trade](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/buying-tab.png)](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/buying-tab.png)

[![Services tab with crafting and class services](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/services-tab.png)](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/services-tab.png)

Each tab has an **All / Relevant** toggle. **All** is the default. It shows every live listing in the category, and the ones that fit your character are highlighted in gold with a tag that explains why, such as **Watchlist**, **Your Profession**, **Known Recipe**, or **Class Service**. **Relevant** hides everything else, so you only see the listings that fit you. Each tab remembers its own choice.

Your character is matched against:

- The recipes and enchants you know
- Your class services
- Items in your bags
- Profession requests for the professions you have
- Your Watchlist

Listings disappear a few minutes after the last time they were posted. The default is 5 minutes, and you can change it in Options. If someone posts the same thing over and over, you see one row instead of a pile of duplicates.

Use the search box at the top of a tab to filter by item, sender, or reason. Each row has three buttons:

- **Whisper** opens that player's thread in the Whispers tab with the message you already wrote ready to send. Nothing is sent until you press Enter.
- **Snooze** hides posts from that sender for a while. Use **Snoozed senders** at the top to see who is snoozed and unsnooze anyone early.
- **Dismiss** removes that one listing.

### Lockboxes and junkboxes

Lockboxes and junkboxes get special handling. If a request is for a box above your current Lockpicking skill, it is left out of Relevant. Boxes you can open show the skill they need. This works for plain-text messages and for linked items.

### Trade Chat

The Trade Chat tab is a quiet place to read Trade and type your own messages.

- Switch between **Trade Only** (no chatter) and **All**.
- If you scroll up, **Jump to latest** brings you back to the newest messages.
- Shift-click an item or spell to link it into your message.
- The counter under the box shows how many characters you have used. Trade messages are limited to 255 characters.
- Press the Up and Down arrows to recall messages you sent earlier.
- You can turn on an unread dot on the tab in Options. It is off by default.

[![Trade Chat tab with its compose bar](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/trade-chat-tab.png)](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/trade-chat-tab.png)

### Whispers

The Whispers tab keeps your private conversations in one place. Each player gets one thread, so a back-and-forth with someone stays together. Whispers are captured everywhere, not only in cities.

- Click **Whisper** on a Feed row, or click a player's name in Trade Chat, to open their thread inside TradeChatUI.
- Type your reply in the box and press Enter to send it.
- Threads are kept in memory only and are not saved between sessions.
- In a city, threads stay open. Outside a city, each thread closes after it has been quiet for a set time. The timer runs for each thread on its own, so a conversation you are still having stays open while you travel between cities. You choose the time in the **Whispers** section of Options, anywhere from 5 to 120 minutes. The default is 15 minutes.
- Your normal chat windows still show every whisper.

[![Whispers tab with one thread per player](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/whispers-tab.png)](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/whispers-tab.png)

### Trade in your regular chat windows

Trade is hidden from your default chat windows out of the box, so it stays out of your regular chat tabs. To see Trade there again, untick **Hide Trade lines in default chat windows** in Options, or change it from the footer.

## Advertise

The Advertise tab helps you post your own ads for items and services.

1. **Saved Templates** sits across the top. Pick a saved template, or choose **New from current text...** from the menu to save the ad you are writing.
2. Pick a source below the templates. Each crafting profession has its own chip with its game icon and a live recipe count, and **Class Services** and **Bag Items** have chips too. Search the list, then click a recipe (or its Add button) to put it in your ad text.
3. Each recipe shows a difficulty dot: orange, yellow, green, or grey. The dot reflects your last scan of that profession.
4. Set how often the ad should repeat. The first post is ready as soon as you press Start.
5. When the ad is ready, the **READY — Click to Post** button pulses. Click it to post. The game needs a real click or key press for every post, so the addon never sends an ad by itself.

Built-in guardrails limit how often ads can go out, so the addon will tell you when it needs to wait.

[![Advertise tab with saved templates and recipe list](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/advertise-tab.png)](https://raw.githubusercontent.com/Vapok/TradeChatUI/main/Media/advertise-tab.png)

### Tags and quick fixes

Other TradeChatUI users sort your ad by a tag in the message: **WTS**, **WTB**, **LF**, or **LFW**. A tag works anywhere in the message as long as it is a whole word, so `Copper Chain Belt WTS` sorts the same as `WTS Copper Chain Belt`.

As you type, the Advertise tab shows a small pill with the tag it sees:

- **WTS** or **WTB** for goods.
- **LF** with an item link is a Buying request. **LF** for a profession or class service is a Services request.
- **LFW** is always a Services post.

If your ad has no tag, a short amber tip appears with four chips: **+ WTS**, **+ WTB**, **+ LFW**, and **+ LF**. Click a chip to put its tag at the start of your ad. If the ad already starts with a tag, the chip swaps it out instead of adding a second one. If the new tag would push the ad past 255 characters, the chip does nothing and shows **No room left** for a moment. The tip never stops you from posting.

When the ad box is empty, adding a recipe, a class service, or a profession from the source list starts the ad with `LFW `. Adding a bag item starts it with `WTS `. If the box already has text, the item goes in at your cursor and no tag is added.

### Skill level in your ads

If you advertise a profession service, you can have the ad show your current skill automatically. Type any of these into your ad text:

- `%sl%` or `%skill_level%` is replaced with your live skill in the profession named in the ad, such as `Lockpicking (%sl%)`.
- `%lockpicking%` works the same way for lockpicking ads.

The preview under the ad shows the number as it will appear. The number is read at the moment you post, so when you rank up you do not need to edit the ad. If TradeChatUI does not know your skill yet, the token is left out of the message and you see a warning.

**Tip for professions:** open each profession window once so TradeChatUI can learn your recipes. After that, those recipes show up in the Advertise tab and in the feed.

## City launcher

When you are in a major city, a TradeChatUI button appears on your chat window. Click it to open or close TradeChatUI. The button shows a count of new matches you have not seen yet, and it glows gold when an ad is ready. The first time you visit a city, a short tip explains the button.

The button also appears outside a city when a whisper arrives while TradeChatUI is closed. It has a pulsing pink dot. Click it to open TradeChatUI straight on the Whispers tab. Once the unread whispers are read, or once you close the window outside a city, the dot goes away and the button hides again.

`/tcui` and your keybind work anywhere.

## Footer

A bar along the bottom of the window shows your counts. The footer tightens up when the window is narrow. It also has the **Hide Trade in chat windows** checkbox.

On the Advertise tab, your campaign status appears once, right beside the **Start campaign** and **Stop campaign** buttons.

## Options and Watchlist

Open the settings from the gear icon in the TradeChatUI window, from `/tcui options`, or from the TradeChatUI page in the game's Settings menu.

Your **Watchlist** is saved per character. Add an item by Shift-clicking it into the Watchlist box, or with `/tcui watch <item or link>`. You can rename an entry right in the list.

## Change Log

The Change Log lists what changed in each version. Click the scroll icon in the TradeChatUI window header to open it at any time. It also opens by itself once after each update. Press Escape to close it, and press Escape again to close the main window.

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
