//
//  ArticlePlainTextMemoryTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import Darwin
@testable import Pondscroll

/// The other half of issue #42: not what the stripper returns, but what it
/// costs to return it.
///
/// **Its own suite, and its own file, on purpose.** Everything here allocates
/// megabytes and samples a kernel counter to do it, which is slower than the
/// rest of the unit target put together. `scripts/run-tests.sh unit mac fast`
/// skips it by name:
///
///     -skip-testing:PondscrollTests/ArticlePlainTextMemoryTests
///
/// so it can stay out of a per-commit lane and still run before a release.
/// Nothing else in the target should be added here — the moment this suite
/// holds a test someone needs on every commit, it stops being skippable.
///
/// **What is asserted is a ratio, not a number.** The amplification #42
/// reported was linear and stable across three orders of magnitude — 4 MB in,
/// 265 MB out; 32 MB in, 2107 MB out — and it is linear because the defect was
/// structural: `omittingEmptySubsequences: false` materialises one `Substring`
/// per newline, `map` a `String` per line, `filter` a third array, and all
/// three are live when `joined` runs. So the bound here is a multiple of the
/// input, which is the same on any machine, rather than a megabyte figure,
/// which is not.
///
/// **Live heap bytes, not `phys_footprint`, and the difference is not
/// academic.** `phys_footprint` is the counter jetsam kills on, so it is the
/// obvious thing to measure and it was what this suite measured first. It does
/// not work in a warm process: malloc holds freed pages rather than returning
/// them, so a 130 MB allocation in a test target that has already run six
/// hundred tests is served entirely from cache and the counter never moves.
/// Run alone, the calibration below saw the pre-fix collapse at 65x. Run at the
/// end of the full unit target, it saw it at 1.0x — and every other test here
/// would have passed for the same empty reason.
///
/// `malloc_zone_statistics(...).size_in_use` is the live-bytes counter instead:
/// it rises the moment memory is allocated and falls the moment it is freed,
/// whether or not the pages went back to the kernel. That is the quantity #42
/// was actually about — how much is alive at one time — and it is measurable
/// from a warm process.
///
/// It is read from a background thread every millisecond across the call and
/// the maximum kept, because the peak is transient by construction: the three
/// intermediate collections are freed the instant `joined` returns, so a
/// before-and-after reading would show nothing at all.
@Suite("Article plain text — allocation ceiling")
nonisolated struct ArticlePlainTextMemoryTests {

    /// Big enough that the ratio is unambiguous, small enough that three cases
    /// run in seconds on a fanless M4 Air in a debug build. #42 is linear, so
    /// nothing is lost by measuring it here rather than at the 32 MB the audit
    /// used.
    static let inputBytes = 2_000_000

    /// Peak footprint may not exceed `multiple` times the input, plus 8 MB of
    /// slack for a debug build's bookkeeping and whatever the process happened
    /// to be holding when the sampler started.
    ///
    /// Four is the default because four is what the streaming path costs by
    /// construction: the input, the copy `removingRawTextElements` returns,
    /// the scanner's output buffer, and the collapse buffer. Measured on an M4
    /// Air, the three cases below land at 2-4x. The spelling the fix replaced
    /// lands at 65x — see `theLegacySpellingBreachesTheCeiling`, which holds
    /// this same ceiling against it and requires it to fail.
    static func ceiling(forInput bytes: Int, multiple: Int = 4) -> UInt64 {
        UInt64(multiple * bytes + 8 * 1_024 * 1_024)
    }

    // MARK: - The cases

    /// **The case that fails before the collapse rewrite.**
    ///
    /// This is the payload from the finding, at a sixteenth of its size: one
    /// ordinary paragraph followed by empty ones. It is about 3 KB gzipped on
    /// the wire and the reader renders it as a single paragraph, so nothing
    /// about the article looks unusual — the amplification is entirely in what
    /// the stripper does with it. Measured against the pre-fix spelling this
    /// peaked at 27x the input; the ceiling is 4x.
    @Test("A flood of empty paragraphs does not amplify")
    func emptyParagraphFloodStaysBounded() {
        let html = "<p>An ordinary opening paragraph.</p>"
            + String(repeating: "<p></p>", count: Self.inputBytes / 7)

        let measured = Self.peakFootprint {
            ArticlePlainText.from(html)
        }

        // The output is one line: the amplification bought nothing.
        #expect(measured.value == "An ordinary opening paragraph.")
        Self.expectBounded(measured, input: html.utf8.count, case: "empty-paragraph flood")
    }

    /// The same shape with the markup taken away, which is where the 65x came
    /// from — every newline in the input materialised a `Substring` of its own.
    @Test("A flood of bare newlines does not amplify")
    func newlineFloodStaysBounded() {
        let text = String(repeating: "\n", count: Self.inputBytes)

        let measured = Self.peakFootprint {
            ArticlePlainText.collapse(text)
        }

        #expect(measured.value.isEmpty)
        Self.expectBounded(measured, input: text.utf8.count, case: "newline flood")
    }

    /// The control the audit used: the same number of bytes with nothing to
    /// collapse. It is here so a failure above can be read as "the collapse
    /// amplified" rather than "the machine was busy" — this one allocates the
    /// output it is asked for and no more, under either spelling.
    @Test("A body with nothing to collapse costs what it should")
    func plainTextControlStaysBounded() {
        let text = String(repeating: "a", count: Self.inputBytes)

        let measured = Self.peakFootprint {
            ArticlePlainText.collapse(text)
        }

        #expect(measured.value.count == Self.inputBytes)
        Self.expectBounded(measured, input: text.utf8.count, case: "plain-text control")
    }

    /// Entity decoding is twenty `replacingOccurrences` passes, each building a
    /// whole new string, and it is the other place on this path where a
    /// rewrite could start holding all twenty at once instead of two.
    ///
    /// **Twelve rather than four, and the difference is the point.** Twenty
    /// sequential full-string rewrites cost more high-water than one streaming
    /// pass does — measured at 9.2x on an M4 Air, against 2-4x for the cases
    /// above — because each round allocates its output before the previous
    /// round's input is released. That is a real cost of the current spelling
    /// and it is bounded: two copies live, twenty times over. What this
    /// ceiling exists to catch is the change that makes those twenty
    /// *concurrent* — a `map` over the entity table, say — which lands past
    /// 40x and is #42's shape in a different function.
    @Test("Entity decoding holds two copies at a time, not twenty")
    func entityDecodingStaysBounded() {
        // Every entity in the table appears, so no pass short-circuits.
        let unit = "&amp;&lt;&gt;&quot;&apos;&nbsp;&#39;&hellip;&mdash;&ndash;"
        let html = String(repeating: unit, count: Self.inputBytes / unit.utf8.count)

        let measured = Self.peakFootprint {
            ArticlePlainText.from(html)
        }

        #expect(!measured.value.isEmpty)
        Self.expectBounded(measured, input: html.utf8.count, multiple: 12, case: "entity soup")
    }

    // MARK: - Calibration

    /// **The test that gives the four above their meaning.**
    ///
    /// A memory ceiling nothing can breach is not a ceiling, and every bias in
    /// this measurement points at a pass: malloc serves from cached pages, the
    /// sampler can miss a peak between two reads, the baseline is subtracted.
    /// So the instrument is pointed at the defect itself — the pre-fix
    /// `collapse`, kept verbatim in `ArticlePlainTextPropertyTests` — and
    /// required to *fail* the same ceiling.
    ///
    /// If this ever passes, nothing above is measuring anything and the suite
    /// is reporting green for the wrong reason.
    @Test("The measurement can still see the regression it guards")
    func theLegacySpellingBreachesTheCeiling() {
        let text = String(repeating: "\n", count: Self.inputBytes)

        let measured = Self.peakFootprint {
            ArticlePlainTextPropertyTests.legacyCollapse(text)
        }

        let limit = Self.ceiling(forInput: text.utf8.count)
        let ratio = Double(measured.peakDelta) / Double(text.utf8.count)
        #expect(
            measured.peakDelta > limit,
            """
            the pre-fix collapse peaked at only \(measured.peakDelta / 1_048_576) MB \
            (\(String(format: "%.1f", ratio))x), inside the \(limit / 1_048_576) MB ceiling — \
            so the ceiling is not measuring anything and neither is this suite.
            """
        )
    }

    // MARK: - Measuring

    /// A result and the peak footprint reached while producing it.
    struct Measurement<Value> {
        let value: Value
        /// Bytes above the footprint at the moment sampling started, clamped
        /// at zero.
        let peakDelta: UInt64
    }

    private static func expectBounded<Value>(
        _ measured: Measurement<Value>,
        input: Int,
        multiple: Int = 4,
        case name: String
    ) {
        let limit = ceiling(forInput: input, multiple: multiple)
        let ratio = Double(measured.peakDelta) / Double(max(input, 1))
        #expect(
            measured.peakDelta <= limit,
            """
            \(name): peaked at \(measured.peakDelta / 1_048_576) MB \
            over a \(input / 1_048_576) MB input (\(String(format: "%.1f", ratio))x), \
            ceiling \(limit / 1_048_576) MB. Issue #42 is back.
            """
        )
    }

    /// Runs `work` with a sampler thread reading live heap bytes alongside it.
    ///
    /// The lazy statics in `ArticlePlainText` — the entity table, the block
    /// element set — are forced first, so their one-time cost is in the
    /// baseline rather than in the measurement.
    static func peakFootprint<Value>(_ work: () -> Value) -> Measurement<Value> {
        _ = ArticlePlainText.from("<p>warm the statics&nbsp;up</p>")

        let sampler = FootprintSampler()
        sampler.start()
        let value = work()
        let peak = sampler.stop()

        return Measurement(value: value, peakDelta: peak)
    }

    /// Reads the default malloc zone's live byte count on a thread of its own.
    ///
    /// A thread rather than a `Task`: the work being measured is synchronous
    /// and would starve a cooperative-pool sampler that shared its core budget,
    /// and the whole point is to sample *during* the call.
    final class FootprintSampler: @unchecked Sendable {

        private let lock = NSLock()
        private var peak: UInt64 = 0
        private var baseline: UInt64 = 0
        private var running = false

        func start() {
            baseline = Self.footprint() ?? 0
            lock.withLock { peak = baseline; running = true }

            let thread = Thread { [self] in
                while lock.withLock({ running }) {
                    if let now = Self.footprint() {
                        lock.withLock { peak = max(peak, now) }
                    }
                    // A millisecond: fine enough to catch a peak that lasts
                    // hundreds of them, coarse enough not to be the load.
                    usleep(1_000)
                }
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }

        /// The peak above the baseline, clamped — a footprint that fell during
        /// the call means the process gave pages back, not that it used a
        /// negative number of them.
        func stop() -> UInt64 {
            // One last reading on this thread, in case the work finished
            // between two samples.
            let final = Self.footprint() ?? 0
            return lock.withLock {
                running = false
                let highest = max(peak, final)
                return highest > baseline ? highest - baseline : 0
            }
        }

        /// Bytes currently allocated in the default malloc zone.
        ///
        /// `size_in_use`, not `max_size_in_use`: the latter is a high-water
        /// mark for the life of the process, so in a target that has already
        /// run hundreds of tests it is pinned above anything one case does.
        /// And not `phys_footprint`, for the reason in the suite comment — it
        /// measures pages the process holds, which is not the same question as
        /// how much it has alive.
        ///
        /// Swift's `String` and `Array` storage come from the default zone, so
        /// one zone is the whole of what this path allocates.
        static func footprint() -> UInt64? {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(malloc_default_zone(), &stats)
            return UInt64(stats.size_in_use)
        }
    }
}
