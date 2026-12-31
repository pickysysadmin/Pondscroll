//
//  ReaderDocument.swift
//  Pondscroll
//

import Foundation

/// The two body-type values the user controls, as one value.
///
/// Passed around together because the web view treats them as a unit: a change
/// to either one re-applies the same script.
nonisolated struct ReaderTypography: Sendable, Equatable {
    var fontSize: Double
    var family: AppFontFamily

    static let `default` = ReaderTypography(fontSize: 17, family: .system)
}

/// Builds the HTML document the reader loads, and the script that restyles it
/// in place.
///
/// Pure and `nonisolated` so the CSS can be tested without rendering anything —
/// a web view is the one part of this chunk a unit test can't assert on.
///
/// Two entry points rather than one because a typography change must **not**
/// reload the document: a reload drops the scroll position and re-requests every
/// image. The document carries the current values inline so the first paint is
/// already correct, and later changes go through `styleScript` against the same
/// CSS custom properties.
nonisolated enum ReaderDocument {

    /// The colors the CSS resolves to, mirroring `Palette` for the same roles.
    ///
    /// Duplicated as hex rather than read from `Palette` because CSS needs a
    /// literal and SwiftUI's `Color` has no cross-platform way to hand one over.
    /// If `Palette` moves, these move with it.
    struct Theme: Sendable, Equatable {
        let foreground: String
        let background: String
        let muted: String
        let accent: String
        let rule: String

        static let light = Theme(
            foreground: "#0D0D0D",
            background: "#FFFFFF",
            muted: "#737378",
            accent: "#D94026",
            rule: "#D9D9DE"
        )

        static let dark = Theme(
            foreground: "#EDEDED",
            background: "#171717",
            muted: "#949499",
            accent: "#ED5940",
            rule: "#333336"
        )

        static func of(isDark: Bool) -> Theme { isDark ? .dark : .light }
    }

    /// The article's title block.
    ///
    /// Part of the document rather than SwiftUI chrome above it, so it scrolls
    /// away with the body — it is the article's own text, the way Safari Reader
    /// and Apple News treat it, not chrome that has to be told when to hide.
    /// The bar and the toolbar stay pinned; only this moves.
    ///
    /// Every field here is **plain text**, which is what separates it from
    /// `body` and why `escaped` exists.
    struct Header: Sendable, Equatable {
        var title: String
        var dateLine: String
        var byline: String
        /// The original article. `nil` for a feed item with no link, which is
        /// drawn as bare words rather than as a link that goes nowhere.
        var url: URL?
        /// The word count and read time, drawn after `byline` on the same line.
        ///
        /// **Not part of `identity`, unlike every other field.** It changes
        /// while the article is open — when the words in a comic's images have
        /// been read (#118), or the reading speed changes — and a reload for
        /// that would re-request every image and drop the reader's place. It
        /// reaches an open document through `statsScript` instead.
        var stats: String = ""

        /// What `ArticleWebView` compares to decide whether to reload.
        ///
        /// The header is baked into the document, so a change to it can only
        /// reach the screen through a reload — except `stats`, which has a
        /// script of its own. Everything here is fixed per article except
        /// `byline`, which can resolve after the reader has already opened —
        /// the reload that follows lands before the user has scrolled anywhere.
        ///
        /// A unit separator, because it can't appear in any of the fields.
        var identity: String {
            [title, dateLine, byline, url?.absoluteString ?? ""].joined(separator: "\u{1F}")
        }
    }

    /// Wraps feed HTML in a full document. `body` is injected as-is — it is
    /// already HTML, and escaping it would render the markup as text. `header`
    /// is the opposite: plain text, escaped on the way in.
    static func html(
        header: Header,
        body: String,
        typography: ReaderTypography,
        isDark: Bool
    ) -> String {
        let theme = Theme.of(isDark: isDark)
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root {
          color-scheme: \(isDark ? "dark" : "light");
          --reader-font-size: \(size(typography.fontSize));
          --reader-font-family: \(typography.family.cssStack);
          --reader-fg: \(theme.foreground);
          --reader-bg: \(theme.background);
          --reader-muted: \(theme.muted);
          --reader-accent: \(theme.accent);
          --reader-rule: \(theme.rule);
        }
        html { -webkit-text-size-adjust: 100%; }
        /* The bottom padding is a few lines' worth, in `em` so it grows with
           the text size: the last line scrolls well up past the glass bar
           instead of stopping just over it (#88). */
        body {
          margin: 0;
          padding: 16px 16px 5em;
          background: var(--reader-bg);
          color: var(--reader-fg);
          font-family: var(--reader-font-family);
          font-size: var(--reader-font-size);
          line-height: 1.55;
          overflow-wrap: anywhere;
          -webkit-font-smoothing: antialiased;
        }
        a { color: var(--reader-accent); }
        /* The negative margin cancels `body`'s padding so the rule runs edge to
           edge, the way the `Divider` it replaced did. */
        .reader-header {
          margin: 0 -16px 1.5em;
          padding: 0 16px 1em;
          border-bottom: 1px solid var(--reader-rule);
        }
        /* Sized in `em` against `--reader-font-size`, so the title block scales
           with the reader's own text-size control. The ratios are the ones the
           native header had at default Dynamic Type: title 28/17, date 12/17,
           byline 15/17. */
        .reader-date, .reader-byline { margin: 0; color: var(--reader-muted); }
        .reader-date { font-size: 0.7em; }
        .reader-byline { font-size: 0.88em; }
        .reader-title { margin: 0.25em 0 0.35em; font-size: 1.65em; font-weight: 700; }
        /* The headline reads as text, not as a tinted link — the glyph is what
           says it can be tapped. */
        .reader-title a { color: inherit; text-decoration: none; }
        /* 0.53em *of the headline* is 0.88em of the body: the byline's size, so
           the glyph doesn't scale up to become the loudest thing in the header. */
        .reader-link { font-size: 0.53em; color: var(--reader-muted); margin-left: 0.5em; }
        /* The copy glyph beside it, at the same size and colour so the two read
           as a pair. Its own link rather than part of the headline's, so a tap
           on it copies instead of leaving. The padding is the tap target: on a
           non-replaced inline element it widens what a finger can hit without
           moving the line, and the margin puts the drawn glyph back at the
           arrow's own spacing. Qualified by `.reader-title`, or the headline
           rule's `color: inherit` outranks it and the glyph draws as loud as
           the headline. */
        .reader-title .reader-copy {
          font-size: 0.53em;
          color: var(--reader-muted);
          padding: 0.5em 0.35em;
          margin-left: 0.15em;
        }
        /* The class beats the bare `svg` rule below, which would otherwise size
           the glyph by `auto`. */
        .reader-copy svg { width: 0.95em; height: 0.95em; vertical-align: -0.05em; border-radius: 0; }
        .reader-copy .reader-copied-glyph { display: none; }
        .reader-copy.reader-copied .reader-copy-glyph { display: none; }
        .reader-copy.reader-copied .reader-copied-glyph { display: inline; color: var(--reader-accent); }
        img, video, svg { max-width: 100%; height: auto; border-radius: 4px; }
        /* Block, not the inline an `img` is by default. #72: some bodies —
           Ars Technica's as FreshRSS delivers it — arrive with the `figure`
           and `figcaption` around an in-body image stripped, leaving the
           caption as a bare text run right after the `<img>`. Inline, that
           text is laid out on the image's own line: beside it when the
           column is wider than the image, pressed against its bottom edge
           when it isn't. Block puts whatever follows on its own line, and
           the margin is the gap a caption needs from the picture it names.
           Nothing in any subscribed feed uses an image inline within a
           sentence, which is the one thing this would break. */
        img, video { display: block; margin: 0.5em 0; }
        /* No `iframe` rule, because no `iframe` reaches this document — the
           sanitizer replaces every one with the card below. What used to be
           here was a `max-height: 80vh` cap, and it was load-bearing: an
           `iframe` has no intrinsic dimensions, so a body could pick its own
           height and draw over the whole view. A card is the app's own markup
           at the app's own size, so the cap has nothing left to cap. */
        /* The stand-in the sanitizer leaves where a frame would have been.
           Scripting is off in every frame, so an embed could only ever have
           drawn the provider's own "enable JavaScript" error card — and loading
           it handed the reader's address to that provider for the privilege.
           This is what replaces it: one tap target, no third-party request
           until the reader asks for one. Styled here rather than inline on the
           element because this is where every other rule the reader draws with
           lives — `EmbedPlaceholder` writes the markup and names the classes,
           and the two meet at those names. */
        .reader-embed {
          display: flex;
          align-items: center;
          gap: 0.55em;
          margin: 1.25em 0;
          padding: 0.85em 0.95em;
          border: 1px solid var(--reader-rule);
          border-radius: 8px;
          /* The class beats the bare `a` rule above, so the card reads as a
             card rather than as a line of tinted link text. */
          color: var(--reader-fg);
          text-decoration: none;
          font-size: 0.95em;
        }
        .reader-embed-glyph { color: var(--reader-accent); }
        /* `auto` rather than a spacer: the arrow sits at the trailing edge
           however long the provider's name is. */
        .reader-embed-arrow { margin-left: auto; color: var(--reader-muted); }
        figure { margin: 1em 0; }
        figcaption { font-size: 0.85em; color: var(--reader-muted); }
        /* An image's hover text, folded under it (#119). Caption-sized and
           muted, so it reads as part of the picture rather than as body text;
           `ImageNotes` writes the markup and names the class. The summary is
           the tap target, so it gets a little height of its own. */
        .\(ImageNotes.noteClass) {
          margin: 0.25em 0 1em;
          font-size: 0.85em;
          color: var(--reader-muted);
        }
        .\(ImageNotes.noteClass) summary { cursor: pointer; padding: 0.3em 0; }
        .\(ImageNotes.noteClass) p { margin: 0.35em 0 0; font-style: italic; }
        h1, h2, h3, h4 { line-height: 1.25; }
        blockquote {
          margin: 1em 0;
          padding-left: 1em;
          border-left: 3px solid var(--reader-rule);
          color: var(--reader-muted);
        }
        code, pre { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.9em; }
        pre { overflow-x: auto; padding: 0.75em; background: var(--reader-rule); border-radius: 6px; }
        table { display: block; overflow-x: auto; border-collapse: collapse; max-width: 100%; }
        td, th { border: 1px solid var(--reader-rule); padding: 0.4em 0.6em; }
        hr { border: 0; border-top: 1px solid var(--reader-rule); }
        </style>
        </head>
        <body>
        \(headerHTML(header))
        \(body)
        </body>
        </html>
        """
    }

    // MARK: - Header

    /// The title block's markup.
    ///
    /// An `<h1>` rather than a styled paragraph: WebKit hands the DOM to
    /// VoiceOver, so a real heading carries the heading trait and earns a place
    /// in the rotor — which the SwiftUI `Text` this replaced never had.
    ///
    /// An empty date or byline is left out rather than drawn blank; plenty of
    /// feeds supply neither an author nor a usable date.
    private static func headerHTML(_ header: Header) -> String {
        // "Untitled" rather than nothing: an empty title would otherwise be a
        // tappable strip of nothing where the headline should be.
        let title = header.title.isEmpty ? "Untitled" : header.title

        var lines: [String] = []
        if !header.dateLine.isEmpty {
            lines.append("<p class=\"reader-date\">\(escaped(header.dateLine))</p>")
        }
        // No copy control for an untitled article: "Untitled" is the reader's
        // placeholder, not text anyone wants on the pasteboard.
        let copy = header.title.isEmpty ? "" : copyTitleHTML
        lines.append("<h1 class=\"reader-title\">\(headline(title, url: header.url))\(copy)</h1>")
        lines.append(bylineHTML(byline: header.byline, stats: header.stats))

        return """
        <header class="reader-header">
        \(lines.joined(separator: "\n"))
        </header>
        """
    }

    /// The byline and the stats as one line, with the parts `statsScript` fills.
    ///
    /// **Always drawn, hidden when empty**, rather than left out as the date
    /// is: the stats can arrive after the document has loaded, and the script
    /// that writes them needs somewhere to write. The separator is its own
    /// element for the same reason — it shows only when both halves have text.
    private static func bylineHTML(byline: String, stats: String) -> String {
        let hidden = byline.isEmpty && stats.isEmpty ? " hidden" : ""
        let separatorHidden = byline.isEmpty || stats.isEmpty ? " hidden" : ""
        return "<p class=\"\(bylineClass)\"\(hidden)>"
            + "<span class=\"\(authorClass)\">\(escaped(byline))</span>"
            + "<span class=\"\(statsSeparatorClass)\"\(separatorHidden)> · </span>"
            + "<span class=\"\(statsClass)\">\(escaped(stats))</span></p>"
    }

    static let bylineClass = "reader-byline"
    static let authorClass = "reader-author"
    static let statsSeparatorClass = "reader-stats-separator"
    static let statsClass = "reader-stats"

    /// Rewrites the stats on a document that is already loaded.
    ///
    /// Run alongside `styleScript`, through the same path, so it is reapplied
    /// only when the text changes. The text is passed as a JSON string, which
    /// is a valid JavaScript string literal whatever it holds.
    static func statsScript(stats: String) -> String {
        let literal = (try? JSONEncoder().encode(stats)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return """
        (function () {
          var line = document.querySelector('.reader-header .\(bylineClass)');
          if (!line) { return; }
          var author = line.querySelector('.\(authorClass)');
          var separator = line.querySelector('.\(statsSeparatorClass)');
          var stats = line.querySelector('.\(statsClass)');
          if (!author || !separator || !stats) { return; }
          var text = \(literal);
          if (stats.textContent === text) { return; }
          stats.textContent = text;
          separator.hidden = !(author.textContent && text);
          line.hidden = !(author.textContent || text);
        })();
        """
    }

    /// The headline, linked to the original article where there is one.
    ///
    /// The link is handled by `ArticleWebView`'s existing outbound rule — a tap
    /// arrives as `.linkActivated` and is opened in the user's browser rather
    /// than followed in the reader, which is what the SwiftUI `Button` did.
    ///
    /// The glyph is `aria-hidden` so VoiceOver reads the headline's words and
    /// nothing else; that it is a link is something VoiceOver already announces.
    ///
    /// A non-web link is drawn as bare words, the same as an item with no link
    /// at all. `ArticleWebView` refuses to hand anything but `http`/`https` to
    /// the system opener, so a `file://` or custom-scheme headline would
    /// otherwise be a link that silently does nothing when tapped.
    private static func headline(_ title: String, url: URL?) -> String {
        let words = escaped(title)
        guard let url, ArticleWebView.isWebURL(url) else { return words }
        let glyph = "<span class=\"reader-link\" aria-hidden=\"true\">\u{2197}</span>"
        return "<a href=\"\(escaped(url.absoluteString))\">\(words)\(glyph)</a>"
    }

    /// Where the copy glyph beside the headline points (#86).
    ///
    /// Not a real address: `ArticleWebView.policy` recognises a tap on it and
    /// answers `.copyTitle`, and the coordinator puts the title it already
    /// holds on the pasteboard. A link rather than a scripted button, because
    /// content JavaScript is off in this document — and a link is also what
    /// VoiceOver and the keyboard already know how to activate.
    ///
    /// A feed can write this URL into its own markup, and all that buys it is
    /// a link that copies the article's title — the text copied never comes
    /// from the document, so there is nothing for the feed to choose.
    static let copyTitleURL = URL(string: "pondscroll-reader:copy-title")!

    /// The class the copy link carries, and that `copiedScript` toggles.
    static let copyTitleClass = "reader-copy"

    /// The copy link. The two glyphs are drawn after SF Symbols'
    /// `doc.on.doc` and `checkmark`; the second is shown for a moment after
    /// a copy, since nothing else on screen would say it happened.
    private static let copyTitleHTML = """
        <a class="\(copyTitleClass)" href="\(copyTitleURL.absoluteString)" aria-label="Copy title">\
        <svg class="reader-copy-glyph" viewBox="0 0 16 16" aria-hidden="true" fill="none" \
        stroke="currentColor" stroke-width="1.5" stroke-linejoin="round">\
        <rect x="5.25" y="5.25" width="9" height="9.5" rx="1.75"/>\
        <path d="M10.75 5.25V3a1.75 1.75 0 0 0-1.75-1.75H3A1.75 1.75 0 0 0 1.25 3v6.5A1.75 1.75 0 0 0 3 11.25h2.25"/>\
        </svg>\
        <svg class="reader-copied-glyph" viewBox="0 0 16 16" aria-hidden="true" fill="none" \
        stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">\
        <path d="M2.5 8.5l3.5 3.5 7.5-8"/>\
        </svg></a>
        """

    /// How long the checkmark stands in for the copy glyph, in milliseconds.
    static let copiedFeedbackDuration = 1500

    /// Swaps the copy glyph for a checkmark, then back. Run by the coordinator
    /// through `evaluateJavaScript`, which content JavaScript being off does
    /// not affect.
    static let copiedScript = """
    (function () {
      var link = document.querySelector('.reader-header .\(copyTitleClass)');
      if (!link) { return; }
      link.classList.add('reader-copied');
      clearTimeout(link.__pondscrollCopied);
      link.__pondscrollCopied = setTimeout(function () {
        link.classList.remove('reader-copied');
      }, \(copiedFeedbackDuration));
    })();
    """

    /// Makes plain text safe to interpolate into the document.
    ///
    /// **`body` must never go through this and `Header` must always go through
    /// it.** A feed controls both, and an unescaped title carrying `<` or `&`
    /// either breaks the document or injects markup into it.
    ///
    /// `&` is replaced first, or it would go on to mangle the entities the
    /// other four replacements introduce.
    private static func escaped(_ text: String) -> String {
        var escaped = text.replacingOccurrences(of: "&", with: "&amp;")
        escaped = escaped.replacingOccurrences(of: "<", with: "&lt;")
        escaped = escaped.replacingOccurrences(of: ">", with: "&gt;")
        escaped = escaped.replacingOccurrences(of: "\"", with: "&quot;")
        return escaped.replacingOccurrences(of: "'", with: "&#39;")
    }

    /// Restyles an already-loaded document. Every property here is also written
    /// inline by `html`, so the two can never drift apart in what they set.
    static func styleScript(typography: ReaderTypography, isDark: Bool) -> String {
        let theme = Theme.of(isDark: isDark)
        let properties: [(String, String)] = [
            ("--reader-font-size", size(typography.fontSize)),
            ("--reader-font-family", typography.family.cssStack),
            ("--reader-fg", theme.foreground),
            ("--reader-bg", theme.background),
            ("--reader-muted", theme.muted),
            ("--reader-accent", theme.accent),
            ("--reader-rule", theme.rule)
        ]
        return properties
            .map { "document.documentElement.style.setProperty('\($0.0)', '\($0.1)');" }
            .joined(separator: "\n")
    }

    /// Whole points, so the CSS never carries a float's trailing noise.
    private static func size(_ points: Double) -> String {
        // network-rule: the reader's text size, which `AppSettings.clamp` bounded.
        "\(Int(points.rounded()))px"
    }

    // MARK: - Reading progress

    /// The `WKScriptMessageHandler` name the progress script posts to.
    ///
    /// **Read by both sides from here.** If the name in the script and the name
    /// the web view registers ever drift apart, `messageHandlers.<name>` is
    /// `undefined`, the JavaScript throws into a console nobody is watching, and
    /// Swift sees silence — a meter that never moves and no error anywhere.
    /// Interpolating one constant removes the failure mode rather than testing
    /// for it.
    static let progressHandler = "readerProgress"

    /// Reports how far through the document the reader has scrolled, as a
    /// fraction, whenever that changes.
    ///
    /// Injected as a `WKUserScript` rather than written into `html`: a user
    /// script re-runs on every navigation, so the full-text toggle's reload
    /// picks it up without the document having to carry it.
    ///
    /// **`-1` means there is nothing to scroll**, which `ArticleReaderModel`
    /// maps to "draw no meter". It can't be `0` or `1`; both of those are
    /// positions a reader can genuinely be at.
    ///
    /// Three details are load-bearing:
    ///
    /// - **`requestAnimationFrame` throttling.** A bare `scroll` listener posts
    ///   once per event, and every one of those crosses into Swift and touches
    ///   an `@Observable` a view is reading. One per frame is the ceiling.
    /// - **`ResizeObserver`, not just `scroll`.** `scrollHeight` moves after the
    ///   document is parsed — images finish loading, and a font-size change
    ///   reflows the whole article without producing a single scroll event.
    ///   Without it the fraction goes stale exactly when it's being looked at.
    /// - **The clamp.** Rubber-banding puts `scrollY` below zero and past the
    ///   span at either end, and both clamp into 0…1. An overshoot at the top
    ///   is the reader at the top. It must never read as `-1`: that hides the
    ///   meter, and a meter that flickered off with every pull at the top fed
    ///   the resize loop described on `TopProgressMeter` (#115).
    ///
    /// It also **holds the reader's place across a change of width** (#104), a
    /// rotation on iOS or a window resize on the Mac. WebKit's own handling
    /// of that is not good enough to rely on: on an iPhone the turn to
    /// landscape landed at the bottom of the article, and on a Pro Max
    /// simulator it lost a seventh of the article. So the script keeps
    /// its own anchor: the element at the top of the viewport, and how far
    /// down that element the top line falls. It is re-measured on every tick
    /// while the width is unchanged. When the width moves, the document is
    /// scrolled so that the same point is back at the top.
    ///
    /// - **An element, not the fraction.** Text and images reflow by different
    ///   amounts. An image capped by `max-width` grows taller in a wider
    ///   column while a paragraph gets shorter, so the same fraction lands
    ///   somewhere else in an article with pictures. The fraction is only the
    ///   fallback for when no element is under the probe.
    /// - **Captured only at the width it was measured at.** By the time a tick
    ///   sees the new width, WebKit may already have scrolled, so a capture
    ///   then would record the wrong place.
    /// - **The width is `documentElement.clientWidth`, not `innerWidth`.** On
    ///   an iPhone simulator the turn reflows the document to an in-between
    ///   width (221 or 278 points) a frame before `innerWidth` changes, and
    ///   WebKit scrolls as it does. Keyed on `innerWidth`, that frame looked
    ///   like an ordinary scroll at the old width, so it was captured as the
    ///   place and the turn restored to it: half a paragraph back, the same
    ///   spot every time (#112). `innerWidth` can also report the in-between
    ///   width after the layout has reached the new one. `clientWidth` is the
    ///   width the text actually wraps to, so it moves in the same frame.
    /// - **The top of the viewport, not the middle.** The top is where the
    ///   reader is reading, and it is the same distance from the edge in
    ///   either orientation. A landscape iPhone is about half as tall as a
    ///   portrait one, so holding the middle line put the reader a fifth of
    ///   the article further on in the simulator. The top isn't under a bar:
    ///   only the bottom edge runs under the glass (#84).
    /// - **Held for `placeHoldWindow`, not applied once.** A rotation animates,
    ///   and WebKit may move the offset after the first frame of it. A gesture
    ///   ends the hold early, the same way it ends a restore.
    /// - **Put back with an absolute scroll, not a relative one.** During a
    ///   rotation a scroll shows up in the next frame's measurements a frame
    ///   late. A `scrollBy(delta)` was then added again before the last one
    ///   had landed, and the offset cycled around the target every six frames
    ///   for the whole hold: on a device the article flickered between two
    ///   places, then stopped a paragraph off when the hold ended (#112).
    ///   Scrolling to a position computed from layout alone gives the same
    ///   answer however many frames late the last scroll is.
    static let progressScript = """
    (function () {
      var pending = false;
      var target = null;
      var timer = null;
      var place = null;
      var holding = false;
      var holdTimer = null;

      // The width the text is laid out at, which a rotation changes a frame
      // before the window reports it (#112).
      function layoutWidth() {
        return document.documentElement.clientWidth;
      }
      function scrollSpan() {
        return document.documentElement.scrollHeight - window.innerHeight;
      }
      function report() {
        pending = false;
        if (target !== null) { return; }
        var span = scrollSpan();
        var value = span > 0 ? Math.max(0, Math.min(1, window.scrollY / span)) : -1;
        window.webkit.messageHandlers.\(progressHandler).postMessage(value);
      }
      function tick() {
        if (target !== null) { restore(); } else { keepPlace(); }
        report();
      }
      function anchorAt(y) {
        var node = document.elementFromPoint(layoutWidth() / 2, y);
        while (node && node !== document.body && node !== document.documentElement &&
               getComputedStyle(node).display.indexOf('inline') === 0) {
          node = node.parentElement;
        }
        if (!node || node === document.body || node === document.documentElement) { return null; }
        var box = node.getBoundingClientRect();
        if (!(box.height > 0)) { return null; }
        return { node: node, y: y, ratio: (y - box.top) / box.height };
      }
      function capture() {
        var span = scrollSpan();
        var anchor = null;
        if (window.scrollY > 0) {
          // Stepping down past a gap between paragraphs, which hits `body`.
          var lines = [8, 20, 32, 56, 80, 128];
          for (var i = 0; i < lines.length && anchor === null; i++) {
            anchor = anchorAt(lines[i]);
          }
        }
        place = {
          width: layoutWidth(),
          anchor: anchor,
          fraction: span > 0 ? Math.max(0, window.scrollY) / span : 0
        };
      }
      // Where the node starts in the document, from layout alone. Not
      // `getBoundingClientRect().top + scrollY`: both of those move with
      // the scroll, and mid-rotation they lag it by a frame (#112).
      function documentTop(node) {
        var top = 0;
        for (var n = node; n; n = n.offsetParent) { top += n.offsetTop; }
        return top;
      }
      function realign() {
        var anchor = place.anchor;
        if (anchor && anchor.node.isConnected) {
          var height = anchor.node.getBoundingClientRect().height;
          var y = documentTop(anchor.node) + anchor.ratio * height - anchor.y;
          if (Math.abs(window.scrollY - y) >= 1) { window.scrollTo(0, y); }
          return;
        }
        var span = scrollSpan();
        window.scrollTo(0, span > 0 ? place.fraction * span : 0);
      }
      function hold() {
        holding = true;
        clearTimeout(holdTimer);
        holdTimer = setTimeout(function () { holding = false; schedule(); }, \(Int(placeHoldWindow * 1000)));
      }
      function keepPlace() {
        var width = layoutWidth();
        if (place !== null && (holding || width !== place.width)) {
          if (width !== place.width) {
            place.width = width;
            hold();
          }
          realign();
          return;
        }
        capture();
      }
      function schedule() {
        if (pending) { return; }
        pending = true;
        requestAnimationFrame(tick);
      }
      function restore() {
        var span = scrollSpan();
        if (span <= 0) { return; }
        window.scrollTo(0, target * span);
      }
      function finish() {
        if (target === null) { return; }
        target = null;
        clearTimeout(timer);
        schedule();
      }
      function release() {
        finish();
        if (!holding) { return; }
        holding = false;
        clearTimeout(holdTimer);
      }

      window.\(restoreFunction) = function (fraction) {
        if (!(fraction > 0)) { return; }
        target = Math.min(1, fraction);
        timer = setTimeout(finish, \(Int(restoreWindow * 1000)));
        restore();
      };

      window.addEventListener('scroll', schedule, { passive: true });
      window.addEventListener('resize', schedule);
      new ResizeObserver(schedule).observe(document.body);
      // A gesture ends the restore, and a place being held across a resize,
      // even if the window hasn't elapsed. Reading where the fraction landed
      // and correcting it by hand is exactly the case where a scroll the app
      // performs afterwards is worst.
      ['wheel', 'touchstart', 'pointerdown', 'keydown'].forEach(function (name) {
        window.addEventListener(name, release, { passive: true, capture: true });
      });
      report();
    })();
    """

    /// The function the restore script exposes on `window`, called by
    /// `ArticleWebView` once the document has finished loading.
    ///
    /// Named from here for the same reason `progressHandler` is: a name that
    /// drifts between the two sides is `undefined` at the call site and silence
    /// in Swift.
    static let restoreFunction = "__pondscrollRestore"

    /// How long the restore keeps re-applying its target, in seconds.
    ///
    /// It has to be a window rather than a single scroll, because
    /// `scrollHeight` is still growing when the document finishes loading —
    /// images arrive afterwards, and a fraction of a short document scrolls
    /// nowhere near where the same fraction of the finished one is. Re-applying
    /// on every `ResizeObserver` tick is what tracks that.
    ///
    /// It also has to end, and be seen to end: reports are suppressed while a
    /// restore is pending, so a restore that never finished would leave the
    /// meter frozen and give `flushScrollProgress()` nothing to save.
    static let restoreWindow: TimeInterval = 3

    /// How long a change of width keeps putting the reader back at their
    /// anchor, in seconds (#104).
    ///
    /// It has to outlast a rotation's animation and whatever offset WebKit
    /// applies once that settles. It must also end soon, because nothing
    /// is re-measured while it runs. A scroll the reader makes in that time
    /// ends it early, so in practice the cost of setting it long is small.
    static let placeHoldWindow: TimeInterval = 1

    /// The JavaScript call that starts a restore.
    static func restoreScript(progress: Double) -> String {
        "window.\(restoreFunction) && window.\(restoreFunction)(\(min(1, max(0, progress))));"
    }
}
