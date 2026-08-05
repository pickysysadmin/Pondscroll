This is the artcile reading view of Reeder Classic (Pane 4 as described in `01-startingPlace.md`). Unless I mention Pondscroll, assume I am refering to Reeder Classics pane layout.

Starting from the top, it has the following UI elements:

- X which takes you back to the previous view (Pane 2-3)
- Three dots in the top right bring up the look and feel customization dialog `01_ReederClassic_Pane2-3_SettingsView.png`
- Date/time of the article being published (Tuesday, August...)
- Article heading (China is Tesla's...)
- Article author (Jonathan ...)
- Article source (Ars Technica)
- Article content
- The bottom of the screen has a bar full of buttons that do the following, starting from the left:
  - Dot - Mark as read/unread
  - Star - Star article
  - Horizontal lines - Use Mercury Parser to try and get full article text from source if not a full-text rss feed
  - BR - Bionic Reading font toggle
  - Down arrow - Next article
  - Square with up arrow - Standard Apple Action popup that allows sending article link via text, e-mail airdrop, etc.

This is what I envision Pane 3 being in Pondscroll with a few tweaks:

- Get rid of the star icon
- Horizontal lines should pop-up a menu and let the user choose which service they want to try pulling the full text of the article with if not a full-text rss feed as outlined in `01-startingPlace.md`. If only one service is configured no menu pop-up is needed, just use the only configured service.
  - FiveFilters Full Text
  - Mercury Parser
  - Readaiblity-js
- Get rid of the Bionic Reading toggle, we aren't going to support it