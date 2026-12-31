//
//  LocalReadabilityConfigurationTests.swift
//  PondscrollTests
//

import Testing
import WebKit
@testable import Pondscroll

/// The extraction web view's fixed flags — the same guarantees
/// `ArticleWebViewTests` holds the reader to, for the other web view that
/// renders a page the app didn't write.
@Suite("Local extraction — web view configuration")
struct LocalReadabilityConfigurationTests {

    @MainActor
    // THREAT-MODEL I17
    @Test("The page's own JavaScript does not run and nothing persists")
    func contentJavaScriptOffAndStoreNonPersistent() {
        let configuration = LocalReadabilityExtractor.makeConfiguration()
        #expect(configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
        #expect(configuration.websiteDataStore.isPersistent == false)
    }

    @MainActor
    @Test("Anything the page fetches carries Global Privacy Control")
    func globalPrivacyControlEnabled() {
        let configuration = LocalReadabilityExtractor.makeConfiguration()
        #expect(configuration.defaultWebpagePreferences.globalPrivacyControlEnabled)
    }
}
