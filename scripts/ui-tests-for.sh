#!/bin/zsh
#
# Which UI tests cover the files named on stdin, for `scripts/run-tests.sh changed`.
# Prints one `Class` or `Class/test` a line, in the form `ONLY` takes, and nothing if no
# screen is involved. docs/notes/06-tests-before-a-commit.md says why.
#
#   git diff --name-only | scripts/ui-tests-for.sh
#
# The first pattern that matches a file decides, so put exceptions first. A new
# file under Features/, App/ or Design/ that has no line of its own gets the basic
# set, so forgetting to add one here tests too little of it but never nothing.
#
set -u
cd "$(dirname "$0")/.."

# Launch, open Settings, move through the panes and back, and keep a read row in place.
BASIC=(
  LaunchTests
  NavigationTests/testNavigatesAllThreePanesAndBack
  NavigationTests/testStickyReadKeepsTheOpenedRowUntilAnotherIsOpened
)
# Light and dark, the reader's page included.
THEMES=(
  LayoutTests/testThemeSwitchesBetweenLightAndDark
  LayoutTests/testReaderDrawsTheArticleInBothThemes
  LayoutTests/testThemeSurvivesRelaunch
)
# The largest text size, where layouts break.
LARGEST_TEXT=(
  LayoutTests/testBarsSurviveTheLargestTextSize
  LayoutTests/testSummarySheetIsUsableAtTheLargestTextSize
)
ABOUT=(
  LayoutTests/testVersionIsVisibleInSettingsAndNotInTheSidebar
  LayoutTests/testAboutOffersContactDetailsAndTheLicence
)
METER=(
  NavigationTests/testReadingProgressMeterDoesNotDisplaceTheReadersBar
  NavigationTests/testProgressMeterFollowsItsPlacementSetting
)

typeset -aU picked
while IFS= read -r file; do
  case "$file" in
    # A changed UI test runs its own class. The shared helpers get the basic set.
    PondscrollUITests/UITestSupport.swift) picked+=($BASIC) ;;
    # Only scripts/store-screenshots.sh can run it. It skips everywhere else.
    PondscrollUITests/StoreScreenshotTests.swift) ;;
    PondscrollUITests/*Tests.swift)
      # Deleted, it can't run.
      [[ -f "$file" ]] && picked+=("${file:t:r}") ;;

    # The article list
    Pondscroll/Features/Articles/(ArticleListView|ArticleListModel|ArticleGroup).swift)
      picked+=(NavigationTests AccessibilityTests LaunchTests/testArticleListShowsItsBottomBar
        LaunchTests/testSearchButtonRevealsAReachableField
        LayoutTests/testBarsSurviveTheLargestTextSize
        SettingsRoundTripTests/testArticleListFontSizeIsIndependentOfTheReader
        PerformanceTests/testScrollingTheFullListStaysResponsive
        PerformanceTests/testSwitchingScopesStaysResponsive) ;;

    # The reader
    Pondscroll/Features/Articles/(ArticleReaderView|ArticleReaderModel).swift)
      picked+=(NavigationTests LayoutTests ReadingSessionRoundTripTests ImageNoteTests
        AccessibilityTests/testReaderBarIsLabelledInBothOfItsShapes
        SettingsRoundTripTests/testReaderFontSizeChangeSurvivesRelaunchAndResets
        PerformanceTests/testOpeningAndClosingTheReaderStaysResponsive) ;;
    Pondscroll/Features/Articles/(ArticleWebView|ReaderDocument).swift)
      picked+=($METER $THEMES ImageNoteTests LayoutTests/testRotatingKeepsTheReadingPosition
        LayoutTests/testIPadKeepsItsLayoutAcrossBackgroundAndRotation
        NavigationTests/testReaderControlsStayPinnedWhileTheArticleScrolls
        SettingsRoundTripTests/testReaderFontSizeChangeSurvivesRelaunchAndResets
        PerformanceTests/testOpeningAndClosingTheReaderStaysResponsive) ;;
    Pondscroll/Features/Articles/InteractivePopGesture.swift)
      picked+=(NavigationTests/testNavigatesAllThreePanesAndBack
        NavigationTests/testReopeningTheSameRowPushesTheReaderAgain
        NavigationTests/testSwipingOutOfTheReaderBringsTheSidebarBack) ;;
    Pondscroll/Features/Articles/ArticleSummary*.swift)
      picked+=(LayoutTests/testSummarySheetIsUsableAtTheLargestTextSize
        AccessibilityTests/testReaderBarIsLabelledInBothOfItsShapes) ;;
    Pondscroll/Extraction/ImageNotes.swift) picked+=(ImageNoteTests) ;;

    # The sidebar
    Pondscroll/Features/Feeds/(FeedSidebarView|SidebarModel).swift)
      picked+=(NavigationTests SidebarSelectionTests LaunchTests/testSidebarShowsItsChrome
        AccessibilityTests/testSidebarToolbarIsLabelled
        LayoutTests/testBarsSurviveTheLargestTextSize
        PerformanceTests/testSwitchingScopesStaysResponsive) ;;

    # Settings, the account and tips
    Pondscroll/Features/Settings/SettingsView.swift)
      picked+=(LaunchTests/testSettingsButtonOpensSettings SettingsRoundTripTests TipJarTests
        $ABOUT $THEMES) ;;
    Pondscroll/Features/Settings/AppSettings.swift)
      picked+=(SettingsRoundTripTests $THEMES NavigationTests/testProgressMeterFollowsItsPlacementSetting
        ReadingSessionRoundTripTests/testTheArticleFilterSurvivesARelaunch) ;;
    Pondscroll/Features/Settings/AccountView.swift) picked+=(LaunchTests) ;;
    Pondscroll/Features/Settings/AppIconChanger.swift)
      picked+=(SettingsRoundTripTests/testAppIconChoiceSurvivesRelaunch) ;;
    Pondscroll/Features/Settings/CloudSettingsStore.swift)
      picked+=(SettingsRoundTripTests/testCloudToggleIsDisabledAndOff) ;;
    Pondscroll/Features/Settings/AcknowledgementsView.swift|Pondscroll/App/(AppVersion|AppContact).swift)
      picked+=($ABOUT) ;;
    # Parses an address. No screen of its own.
    Pondscroll/Features/Settings/ServerAddress.swift) ;;
    Pondscroll/Features/Support/*) picked+=(TipJarTests) ;;

    # The app around the screens
    Pondscroll/App/RootView.swift)
      picked+=($BASIC NavigationTests ReadingSessionRoundTripTests $THEMES
        LayoutTests/testIPadKeepsItsLayoutAcrossBackgroundAndRotation) ;;
    Pondscroll/App/AppEnvironment.swift)
      picked+=($BASIC ReadingSessionRoundTripTests SettingsRoundTripTests TipJarTests) ;;
    Pondscroll/App/ReadingSession.swift) picked+=(ReadingSessionRoundTripTests) ;;
    Pondscroll/App/UITestFixture.swift)
      picked+=($BASIC ImageNoteTests LayoutTests/testRotatingKeepsTheReadingPosition) ;;
    # Runs as the app leaves the screen, which no UI test looks at.
    Pondscroll/App/BackgroundPush.swift) ;;
    Pondscroll/Design/Palette.swift) picked+=($BASIC SidebarSelectionTests $THEMES) ;;
    Pondscroll/Design/*) picked+=($BASIC $LARGEST_TEXT SettingsRoundTripTests) ;;
    Pondscroll/Features/*|Pondscroll/App/*|Pondscroll/Persistence/Models.swift) picked+=($BASIC) ;;
    # A build setting, entitlement or resource can stop the app from launching.
    Pondscroll.xcodeproj/*|*.plist|*.entitlements|*.xctestplan|*.xcassets/*|*.xcstrings|Pondscroll/Resources/*)
      picked+=(LaunchTests) ;;
    # Sync, storage, networking, extraction and the summarizers: the unit tests cover them.
    *) ;;
  esac
done

# A whole class covers its own tests.
for name in $picked; do
  class="${name%%/*}"
  [[ "$name" == */* ]] && (( ${picked[(Ie)$class]} )) && continue
  # A name that no longer exists selects no test, and a run of no tests looks green.
  source="PondscrollUITests/$class.swift"
  if [[ ! -f "$source" ]] || { [[ "$name" == */* ]] && ! grep -q "func ${name#*/}()" "$source"; }; then
    print -u2 "scripts/ui-tests-for.sh names $name, which doesn't exist. Fix its table."
    exit 1
  fi
  print "$name"
done
exit 0
