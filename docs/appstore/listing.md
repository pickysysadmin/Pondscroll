# App Store listing — Pondscroll 1.0

Copy for App Store Connect, field by field. Character limits are Apple's, and
every field below is inside its limit. Screenshots are in `screenshots/`, made by
`scripts/store-screenshots.sh`.

Fixed fields already decided elsewhere (see `docs/notes/progress.md`, "Release
identity and metadata"): category **News**, seller **Eric Schewe**, support URL
`https://pondscroll.pickysysadmin.ca/support/`,
privacy URL `https://pondscroll.pickysysadmin.ca/privacy/`.

---

## Name (30)

```none
Pondscroll
```

## Subtitle (30)

```none
A minimal FreshRSS reader
```

## Promotional text (170)

```none
A simple, fast RSS reader for your own FreshRSS server. Three panes, no clutter, full text on device, and article summaries that run on your device by default.
```

## Keywords (100 bytes, comma-separated, no spaces)

```none
rss,feeds,greader,self-hosted,homelab,atom,full text,articles,blogs,offline,aggregator,summary
```

94 bytes. Apple already indexes the name, subtitle and category, so "reader",
"minimal", "FreshRSS" and "news" are left out. "rss" stays because Apple doesn't
split it out of "FreshRSS". No competitor app names or other
companies' trademarks (guideline 2.3.7), which is why "google reader" is gone;
"greader" is the name of the sync API FreshRSS speaks.

## Description (4000)

```none
Pondscroll is a minimal RSS reader for people who run their own FreshRSS server. It syncs with your account and gets out of the way, so what's left is your feeds and the articles in them.

YOUR FEEDS, YOUR SERVER
Sign in to FreshRSS with your API password and Pondscroll mirrors your folders, feeds and unread counts. Read and unread state syncs both ways, so you can pick up where you left off on any device or on the web. Feeds and folders with nothing unread step aside until there's something new.

THREE PANES, NOTHING EXTRA
Folders and feeds on the left, articles grouped by day in the middle, the article on the right. On iPhone it's one tap at a time. On iPad and Mac all three sit side by side, and the sidebar tucks away when you start reading.

A READER THAT GETS OUT OF THE WAY
• Full text on device: when a feed only sends a summary, Pondscroll fetches the whole article and cleans it up with Mozilla's Readability, running locally
• Optional self-hosted full text services, if you already run one
• Reading time, word count and a progress bar that shows how far through you are
• Choose the font and text size for the list and the reader separately
• Light, dark or follow the system, and a choice of app icons

SUMMARIES ON YOUR DEVICE
On devices with Apple Intelligence, Pondscroll can summarize an article in a few lines, and you can change the instructions it follows. Summaries run on your device using Apple's on-device model, and no article text is sent anywhere. For very long articles you can choose to turn on Apple's Private Cloud Compute, which is off unless you do.

QUICK TO TRIAGE
• Swipe an article to mark it read or unread, or mark a whole folder read at once
• Search the articles you have, filtering as you type
• Pull to refresh, and anything you changed is sent before you leave the app
• Share an article, copy its title or open the original page

PRIVATE BY DESIGN
No accounts with us, no analytics, no ads, no tracking. Pondscroll talks to your FreshRSS server and to the sites your articles come from, and that's it unless you turn on something more. Turn on iCloud and your account and settings follow you to your other devices through your own iCloud.

WHAT YOU NEED
A FreshRSS server reachable over HTTPS, with API access turned on and an API password set in your FreshRSS profile. Pondscroll does not host feeds, and it doesn't work with other RSS services.

Pondscroll is free. If you enjoy it, you can leave an optional tip in Settings. Tips unlock nothing.

AI DISCLOSURE
Pondscroll's code was written with Claude Code, an AI coding tool. The app was designed, reviewed and tested by its developer on a real iPhone, iPad and Mac.
```

## Screenshots

Upload in file-name order. All are real app screens, taken against the review
account by `scripts/store-screenshots.sh`. The iPhone set is 6.9" (1320×2868), the
iPad set is 13" landscape (2752×2064), and the Mac set is 2880×1800. App Store
Connect scales the iPhone and iPad sets down for smaller devices, so no other
sizes are needed.

| iPhone | iPad | Mac |
| --- | --- | --- |
| `01-feeds` — folders, feeds and unread counts | `01-feeds-and-articles` — sidebar beside the list | `01-feeds-and-articles` |
| `02-articles` — a folder's articles grouped by day | | |
| `03-reader` — a NASA Image of the Day post | `03-reader` | `03-reader` |
| `04-typography` — the text size and font popover | `04-typography` | `04-typography` |
| `05-settings` | `05-settings` | `05-settings` |
| `06-reader-dark` — another NASA post, App Theme set to Dark | `06-reader-dark` | |

The Mac shots are the app's window on a plain background, in whatever appearance
the Mac is in when the run happens. The ones committed are dark.

The iPhone and iPad `06-reader-dark` shots set App Theme to Dark in the app; the
Mac has none of its own because its whole set is dark already. Each reader shot
waits until the article and its photo are drawn: on a busy simulator the reader
can stay blank for several seconds after it opens, which is most likely what #99
was.

The feeds are chosen so the screenshots don't show anyone else's copyrighted
writing or photos: NASA (public domain), Wikipedia and Wikimedia Commons
(CC BY-SA), WebKit, Swift.org, FreshRSS releases and Eric's own blog. Favicons
still show logos, which is normal for a feed reader's screenshots.

## What's New

Not shown for a 1.0. For 1.0.1 on, write it here first.

---

## App Review information

**Sign-in required:** yes.

| Field | Value |
|---|---|
| User name | `appleReviewer` |
| Password | `PONDSCROLL_TEST_PASSWORD` in `.env.local` (never committed) |

**Notes** (paste as-is, filling in nothing):

```none
Pondscroll is a client for FreshRSS, a self-hosted RSS server. It has no service of its own, so a FreshRSS account is needed to use it. We have set one up for review with a set of sample feeds.

When the app opens it asks for an account. Enter:
  Server address: rss.pickysysadmin.ca
  Username: appleReviewer
  API password: the password in the Password field above

Then tap Sign In. The feeds and articles download in a few seconds.

Things to try:
- Tap a folder or feed, then an article, to read it.
- The text size button at the top of the reader changes the font and size.
- The document button in the reader's bottom bar fetches the full article text on device.
- On a device with Apple Intelligence turned on, the Apple Intelligence button in the bottom bar summarizes the article on device. On other devices that button is not shown.
- Settings > Summaries > Summarize With can use Apple's Private Cloud Compute instead. It is off by default, and the setting says what is sent.
- Swipe right on an article in the list to mark it read or unread.
- The gear in the sidebar opens Settings.

In-app purchases: Settings > Support Pondscroll offers optional consumable tips. They unlock nothing, and every feature works without them.

iCloud: optional, off by default. Settings > iCloud shares the account and settings with the user's other devices.
```

Before each submission, run `scripts/store-screenshots.sh reset`. Opening an article
marks it read on the server, and Pane 1 hides anything with nothing unread, so a
reviewer arriving after a screenshot run (or a previous review) would otherwise find
an empty sidebar.

## App Privacy ("nutrition label")

**Data Not Collected.** The app sends nothing to Eric or any third party: the only
network traffic is to the user's own FreshRSS server, the article sites, and Apple
(iCloud, StoreKit, and Private Cloud Compute if the user turns it on). Apple's definition of "collect" is transmitting data off device
in a way the developer or a partner can access, and none of that does. `docs/notes/10-private-cloud-compute.md` has the
reasoning for Private Cloud Compute.

## Age rating

Answer **None** to every content question. An RSS reader shows arbitrary web content,
but it is the user's own subscriptions, not content the app supplies. The
"Unrestricted Web Access" question is the exception to think about: Pondscroll shows
article pages and opens links but has no address bar, so **No** is the defensible
answer. If App Review disagrees, the rating goes to 17+ and nothing else changes.
