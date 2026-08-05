# Pondscroll

Vibe coded RSS Reader App for iOS/MacOS/iPadOS inspired by Reeder Classic

## Why

I've used Reeder (now Reeder Classic) for over a decaded based on my App Store Purchase history. This App is clean, minimalistic and just worked. Since iOS 26 there has been a bug where switching out/in of the App while having an article open on iPad resulted in the content being squished over to the left size as if we were on an iPhone screen now. I've reached out to the Dev multiple times with no response. They have moved on to Reeder 2 which requires a monthly subscription and added a ton of new features I have no interest in.

This App is my attempt to keep the simplicity of Reeder Classic and reduce the feature set even further to just my specific needs/use.

I will likely never publish the App and only use it myself but I could change my mind later.

## Principals

- Design should be simple and minimalist
  - I do not need fancy animations/transitions that slow down navigation
- This App should be performant and snappy
- We should follow Apples best practices for Liquid Glass and modern App development
  - I am running the latest stable iOS/MacOS (26) on all my devices and this is primarily for me so we should develop for the latest stable.
  - If older versions end up supported, great but we should not implement things to shoehorn or keep support for older versions.a
- The FreshRSS instance is the source of truth if sync conflicts arise
- Create an App I can use on iOS, iPadOS and MacOS but only have to maintain a single codebase

## Look and Feel

### Current App I use

- I currently use Reeder Classic (Reeder from now on) as my daily RSS reading App on iOS so I am going to base a lot of my desires for my App on Reeder
  - Reeder uses a sliding pane type system where pulling in from the left to the right. It has 4 main panes:
  - Left (Pane 1) - Accounts (you can add multiple) and the settings button which brings up a menu overlay/window on top of the app
    - Middle (Pane 2) - Lists your feeds
    - Right (Pane 3) - Lists articles based on selected feed
    - Right right (Pane 4) - Article content
  - Pane 1 is only visible if you swipe there
  - Pane 2 / 3 are the default view when loading the App and while using it
  - Pane 4 is a full screen view of the article content when you select an article from the list in Pane 3
- I have some sample screenshots in `screenshots\`

## My App

- I think we can do away with Pane 1 from Reeder in our App and reduce to a 3 Pane system (panes 2 -> 4 from how I described Reeder)
- The settings window should be displayed by tapping an icon located in the top left of the App on our Pane 1
- Pane 1 should group feeds by their categories as configured in FreshRSS
  - The groupings should be collapsible and show the entire categories unread count
  - Each feed should also display it's unread count
  - The feeds icon (if available) should be on the left side of the feeds name
- Pane 2 should list the articles in the selected feed or all feeds under the selected category in Pane 1
- Pane 2 should have date based breaks between the articles to group them "Today", "Yesterday" and then "`Day`, `Month` `Day` `Year`" (Monday, July 13, 2026) going back in time just to create a visual break in what would be a wall of articles, the date should be small text
- Pane 1 and 2 will display in a split view where you see Pane 1 on the left, Pane 2 on the right. Probably something like 30% Pane 1 and 70% Pane 2
  - This only applies to iPadOS and MacOS I think
  - On iOS (iPhone) there won't be a split due to a lack of space. Each pane will be full screen.
- Pane 3 should display the article content when an article is selected from Pane 2
- Pane 3 should be full screen and you can get back to the split Pane 1/2 view by swiping from the left
- Pane 2-3 should have two views: Unread (only shows unread items) and All (shows all items cached on device)

# Features

- (Automatic/Static) Light and dark mode support
- Only need to support adding a single FreshRSS account to the App
  - Should be able to add the FreshRSS instance via http:// (with a warning) and https:// (default)
- App should fully support the FreshRSS API
  - FreshRSS supports Fever (deprecated) and Google Reader Compatible API. We should only use the [Google Reader API](https://freshrss.github.io/FreshRSS/en/developers/06_GoogleReader_API.html)
  - [FreshRSS implementation of the Google Reader API](https://github.com/FreshRSS/FreshRSS/blob/edge/p/api/greader.php)
- Swiping down from Pane 1 or 2 should refresh/sync current state from FreshRSS
- When pulling content from FreshRSS everything should be downloaded/cached to the device so articles can be read offline
  - When articles are marked as read they should be hidden from Unread view
  - Read (hidden) articles should remain cached on device for a configurable time range between 0 and 30 days (default to 30 days)
- User configurable options to add supplemental services 
  - Self-hosted mercury parser via http:// (with a warning) and https:// (default)
    - API documentation here https://github.com/thoraxe/mercury-parser
  - Self-hosted readability-js endpoint via http:// (with a warning) and https:// (default)
    - API documentation here https://github.com/mozilla/readability
  - Self-hosted FiveFilters # Full-Text RSS endpoint via http:// (with a warning) and https:// (default)
    - API documentation here https://rss-ft.fizi.ca/ on the `Request and Response` tab
  - Adding any of these services would add a button to Pane 3 where you view the article content. In case the RSS feed isn't a full-text RSS feed the user can press the button for any configured service and attempted to pull the full content using them
  - If any of these can be built-in to the App itself eliminating the need to self-host and configure endpoints, lets do that
- Apple Intelligence Summary feature
  - On Pane 3, when viewing an articles content, there should be a button to use AI, if installed, to summarize the content of Pane 3
  - Make the system prompt used for the summary user configurable in the App with a default configuration
    - There should be a button to reset the prompt to defaults in case a user edits and completely screws it up
    - The goal here is to allow users to customize the summary experience. Some people might like bulleted lists, some people might want to flag specific things to be brought to their attention, etc.
  - No need to build in the ability to configure a 3rd party API for services like Claude, OpenAI, etc. This should be a on-device, privacy focused feature
- App configuration should sync via iCloud so you only ever need to setup your first device and then additional devices inherit that configuration if iCloud syncing is enabled
- Pane 3 should have a few customizations for the text
  - Font size
  - Font
    - Whatever comes with iOS/MacOS/iPadOS
  - Reset to defaults