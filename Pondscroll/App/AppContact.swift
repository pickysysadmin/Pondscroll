//
//  AppContact.swift
//  Pondscroll
//

import Foundation

/// Where people reach the developer, and what the app is required to credit.
nonisolated enum AppContact {

    static let email = "eric@pickysysadmin.ca"

    static let website = URL(
        string: "https://pondscroll.pickysysadmin.ca/"
    )!

    /// The same page the App Store listing gives as its support URL.
    static let help = URL(string: "https://pondscroll.pickysysadmin.ca/support/")!

    /// App Review guideline 5.1.1 wants this reachable from inside the app as
    /// well as in the App Store Connect metadata.
    static let privacyPolicy = URL(string: "https://pondscroll.pickysysadmin.ca/privacy/")!

    /// The version goes in the subject so a report says which build it's about.
    /// There is deliberately no prefilled body: nothing about the person's
    /// server or account should leave the app without them typing it.
    static func feedbackURL(version: String = AppVersion.display) -> URL {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = email
        components.queryItems = [URLQueryItem(name: "subject", value: "Pondscroll \(version) feedback")]
        return components.url ?? URL(string: "mailto:\(email)")!
    }

    /// The Apache 2.0 text that has to ship alongside Readability.js. Nil only
    /// if the file fell out of the bundle, which a unit test guards against.
    static func readabilityLicense(in bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: "Readability-LICENSE", withExtension: "txt") else {
            return nil
        }
        // network-rule: a file in the app bundle.
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
