//
//  PrivateCloudSummaryTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Which articles reach Private Cloud Compute, and which never do (#76).
///
/// Both models are fakes. The real one needs Apple's entitlement, a network and
/// the reader's daily allowance.
@Suite("Private Cloud Compute summaries")
@MainActor
struct PrivateCloudSummaryTests {

    private let store: SwiftDataStore
    private let device = FakeSummarizer()
    private let cloud = FakeSummarizer()
    private let settings = AppSettings(storage: InMemorySettingsStore())
    private let model: ArticleSummaryModel

    private static let fits = SummaryLengthCheck(tokens: 100, budget: 7_168, isExact: true)
    private static let tooLong = SummaryLengthCheck(tokens: 9_000, budget: 7_168, isExact: true)
    private static let cloudFits = SummaryLengthCheck(
        tokens: 9_000, budget: 31_744, isExact: false, engine: .privateCloud
    )
    private static let cloudTooLong = SummaryLengthCheck(
        tokens: 40_000, budget: 31_744, isExact: false, engine: .privateCloud
    )

    init() throws {
        store = try makeTestStore()
        device.chunks = ["From the device."]
        cloud.chunks = ["From the cloud."]
        cloud.lengthCheck = Self.cloudFits
        model = ArticleSummaryModel(
            articles: store, summarizer: device, cloudSummarizer: cloud, settings: settings
        )
    }

    private func open() async throws -> ArticleSnapshot {
        let id = Sample.itemID(1)
        try await store.upsert([Sample.item(id: id, title: "Headline", body: "<p>Body.</p>")])
        let article = try #require(try await store.article(id: id))
        await model.prepare(article: article, html: article.contentHTML)
        return article
    }

    // MARK: Off

    /// The promise in the privacy policy. Not even availability is asked for,
    /// because creating the real model contacts Apple.
    // THREAT-MODEL I12
    @Test("With the default setting, Private Cloud Compute is never touched")
    func offMeansUntouched() async throws {
        let article = try await open()
        await model.summarizeIfNeeded()
        #expect(model.summary == "From the device.")

        device.lengthCheck = Self.tooLong
        await model.prepare(article: article, html: article.contentHTML)
        #expect(model.isTooLong)
        await model.regenerate()

        device.availability = .modelNotReady
        await model.prepare(article: article, html: article.contentHTML)
        #expect(!model.isButtonVisible)
        await model.regenerate()

        #expect(!cloud.wasTouched)
    }

    // THREAT-MODEL I12
    @Test("Turning it off counts for the article already open")
    func turningOffAppliesAtOnce() async throws {
        settings.summaryPreference = .cloudFirst
        _ = try await open()

        settings.summaryPreference = .onDeviceOnly
        await model.summarizeIfNeeded()

        #expect(cloud.prompts.isEmpty)
        #expect(model.summary == "From the device.")
    }

    /// The switch can move while one model is still answering, before the
    /// article goes to the next.
    // THREAT-MODEL I12
    @Test("Turning it off while the device is trying stops the hand-over")
    func turningOffStopsTheHandOver() async throws {
        settings.summaryPreference = .cloudForLongArticles
        device.isManual = true
        _ = try await open()

        let running = Task { await model.summarizeIfNeeded() }
        #expect(await waitUntil { device.prompts.count == 1 })
        settings.summaryPreference = .onDeviceOnly
        device.failStream(SummarizationError.articleTooLong)
        await running.value

        #expect(cloud.prompts.isEmpty)
        #expect(model.phase == .failed(SummarizationError.articleTooLong.localizedDescription))
    }

    @Test("A build without the entitlement stays on the device whatever is stored")
    func missingCloudFallsBackToTheDevice() async throws {
        settings.summaryPreference = .cloudFirst
        let model = ArticleSummaryModel(articles: store, summarizer: device, settings: settings)
        let article = try await open()
        await model.prepare(article: article, html: article.contentHTML)
        await model.summarizeIfNeeded()
        #expect(model.summary == "From the device.")
    }

    // MARK: Long articles

    // THREAT-MODEL I12
    @Test("For long articles only, one that fits stays on the device")
    func shortArticleStays() async throws {
        settings.summaryPreference = .cloudForLongArticles
        _ = try await open()
        await model.summarizeIfNeeded()

        #expect(cloud.prompts.isEmpty)
        #expect(model.engine == .onDevice)
    }

    @Test("For long articles only, one that doesn't fit goes to the cloud and says so")
    func longArticleGoes() async throws {
        settings.summaryPreference = .cloudForLongArticles
        device.lengthCheck = Self.tooLong
        let article = try await open()
        #expect(!model.isButtonDisabled)

        await model.summarizeIfNeeded()

        #expect(device.prompts.isEmpty)
        #expect(model.summary == "From the cloud.")
        #expect(model.engine == .privateCloud)
        let saved = try #require(try await store.article(id: article.id))
        #expect(saved.aiSummaryEngine == .privateCloud)

        // The label is still right when the cached summary is reopened.
        await model.prepare(article: nil, html: "")
        await model.prepare(article: saved, html: saved.contentHTML)
        #expect(model.engine == .privateCloud)
    }

    /// The count can be wrong, and only the model finds out.
    @Test("An article the device turns out not to fit is handed over")
    func deviceOverrunHandsOver() async throws {
        settings.summaryPreference = .cloudForLongArticles
        device.failure = SummarizationError.articleTooLong
        _ = try await open()
        await model.summarizeIfNeeded()
        #expect(model.summary == "From the cloud.")
    }

    // THREAT-MODEL I12
    @Test("Nothing else the device fails at sends the article", arguments: [
        SummarizationError.guardrailViolation, .unsupportedLanguage, .busy, .timedOut,
        .generationFailed("x"),
    ])
    func otherDeviceFailuresStay(_ failure: SummarizationError) async throws {
        settings.summaryPreference = .cloudForLongArticles
        device.failure = failure
        _ = try await open()
        await model.summarizeIfNeeded()
        #expect(cloud.prompts.isEmpty)
        #expect(model.phase == .failed(failure.localizedDescription))
    }

    /// Otherwise every article would go to Apple, which isn't what was chosen.
    // THREAT-MODEL I12
    @Test("For long articles only, a missing on-device model doesn't send everything")
    func missingDeviceModelSendsNothing() async throws {
        settings.summaryPreference = .cloudForLongArticles
        device.availability = .modelNotReady
        _ = try await open()
        #expect(!model.isButtonVisible)
        await model.summarizeIfNeeded()
        #expect(cloud.prompts.isEmpty)
    }

    @Test("Too long for both greys the button and says so")
    func tooLongForBoth() async throws {
        settings.summaryPreference = .cloudForLongArticles
        device.lengthCheck = Self.tooLong
        cloud.lengthCheck = Self.cloudTooLong
        _ = try await open()
        #expect(model.isTooLong)
        #expect(model.disabledExplanation == Self.cloudTooLong.explanation)
        #expect(Self.cloudTooLong.explanation != Self.tooLong.explanation)
    }

    // MARK: Cloud first

    @Test("Cloud first uses the cloud for a short article too")
    func cloudFirst() async throws {
        settings.summaryPreference = .cloudFirst
        _ = try await open()
        await model.summarizeIfNeeded()
        #expect(model.engine == .privateCloud)
        #expect(device.prompts.isEmpty)
    }

    @Test("Cloud first falls back to the device when the cloud can't be used", arguments: [
        SummarizationError.cloudUnreachable, .cloudUnavailable, .cloudLimitReached(resetDate: nil),
    ])
    func cloudOutageFallsBack(_ outage: SummarizationError) async throws {
        settings.summaryPreference = .cloudFirst
        cloud.failure = outage
        let article = try await open()
        await model.summarizeIfNeeded()
        #expect(model.summary == "From the device.")
        #expect(try await store.article(id: article.id)?.aiSummaryEngine == .onDevice)
    }

    @Test("An outage on an article too long for the device is reported as the outage")
    func cloudOutageWithNoFallback() async throws {
        settings.summaryPreference = .cloudFirst
        device.lengthCheck = Self.tooLong
        cloud.failure = SummarizationError.cloudUnreachable
        _ = try await open()
        await model.summarizeIfNeeded()
        #expect(model.phase == .failed(SummarizationError.cloudUnreachable.localizedDescription))
        // Trying again later may work, so the button stays live.
        #expect(!model.isTooLong)
    }

    @Test("A refusal from the cloud isn't retried on the device")
    func cloudRefusalStands() async throws {
        settings.summaryPreference = .cloudFirst
        cloud.failure = SummarizationError.guardrailViolation
        _ = try await open()
        await model.summarizeIfNeeded()
        #expect(device.prompts.isEmpty)
        #expect(model.phase == .failed(SummarizationError.guardrailViolation.localizedDescription))
    }

    // MARK: Changing the setting

    /// On iPad and Mac, Settings opens over the reader.
    @Test("Turning it on un-greys a long article that's already open")
    func turningOnReachesTheOpenArticle() async throws {
        device.lengthCheck = Self.tooLong
        let article = try await open()
        #expect(model.isButtonDisabled)

        settings.summaryPreference = .cloudForLongArticles
        await model.preferenceChanged(article: article, html: article.contentHTML)

        #expect(!model.isButtonDisabled)
    }
}
