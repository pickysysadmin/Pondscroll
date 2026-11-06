//
//  AppContactTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("App contact details")
struct AppContactTests {

    @Test("The feedback link addresses the developer and names the build")
    func feedbackURL() {
        let url = AppContact.feedbackURL(version: "1.0 (2)")
        #expect(url.absoluteString == "mailto:eric@pickysysadmin.ca?subject=Pondscroll%201.0%20(2)%20feedback")
    }

    @Test("The feedback link prefills nothing but the subject")
    func feedbackURLHasNoBody() throws {
        let components = try #require(URLComponents(url: AppContact.feedbackURL(), resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.map(\.name) == ["subject"])
    }

    @Test("The Readability licence ships in the app bundle")
    func licenseIsBundled() throws {
        let license = try #require(AppContact.readabilityLicense())
        #expect(license.contains("Apache License"))
        #expect(license.contains("Version 2.0"))
    }

    @Test("The privacy manifest ships in the app bundle")
    func privacyManifestIsBundled() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        let manifest = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
    }
}
