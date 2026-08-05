This is the main view of Reeder Classic (Pane 2 and 3 as described in `01-startingPlace.md`). Unless I mention Pondscroll, assume I am refering to Reeder Classics pane layout.

You can see on the left side (Pane 2), starting from the top, it has the following UI elements:

- < arrow which would take you to Pane 1 which would list each server you are connected to if you had multiple servers
- + for adding a new account
- The current server you are viewing `rss.fizi.ca`
- The date/time of the last sync
- The unread count of all feeds
- A heading `Feeds`
  - A category `Blogs`
    - Individual subscriptions and their unread count
  - A category `Technology`
    - Individual subscriptions and their unread count

The categories are from my FressRSS instance and how the feeds are logically organized.

This is what I envision Pane 1 being in Pondscroll with a few tweaks:

- The < can go away since this will be Pane 1 and there will be no where to go
- The + can go away since adding an accound will be done under the settings screen
- Replace the < with an icon for bringing up the settings screen

The right side (Pane 3), starting from the top, it has the following UI elements:

- Three dots in the top right bring up the look and feel customization dialog `01_ReederClassic_Pane2-3_SettingsView.png`
- Category name you are currently viewing
  - This is replaced by the feed name if you'd selected a feed instead of a category
- Unread item count
- Heading for "Todays" articles
  - Multiple unread articles
- Heading for "Yesterdays" articles
  - Multiple unread articles
- Heading for "Monday, July 13, 2026" articles
  - A single unread article
- At the bottom is a small bar with a few icons that perform actions
  - Left icon (circle/checkmark) `Mark All as Read`. Only applies to the feed/category depending on which is selected. Asks confirmation before doing.
  - Middle icon set of 3
    - Star = Show only starred articles
    - Circle = Show only unread articles only `01_ReederClassic_Pane2-3_ReadView.png`
    - Horizontal Lines = Show all articles (read, unread, starred)
    - Right icon (Magnifying glass)
      - Displays a search bar `01_ReederClassic_Pane2-3_SearchView.png`

This is what I envision Pane 2 being in Pondscroll with a few tweaks:

- Get rid of the Star icon, no concept of staring articles in this App