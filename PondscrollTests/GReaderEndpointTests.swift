//
//  GReaderEndpointTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Endpoint construction")
struct GReaderEndpointTests {

    // MARK: Transport policy

    // THREAT-MODEL I19
    @Test("http:// is rejected outright")
    func plaintextIsRejected() throws {
        // Not a warn-and-proceed: the plan settled on https everywhere, so this
        // is the single place that decision is enforced.
        #expect(throws: GReaderError.insecureScheme("http")) {
            try GReaderEndpoint(serverURLString: "http://rss.pickysysadmin.ca/")
        }
    }

    @Test("Other schemes are rejected too", arguments: ["ftp://rss.pickysysadmin.ca", "file:///tmp/x"])
    func exoticSchemesAreRejected(urlString: String) throws {
        #expect(throws: GReaderError.self) {
            try GReaderEndpoint(serverURLString: urlString)
        }
    }

    @Test("A URL with no scheme is malformed, not insecure")
    func schemelessURLIsMalformed() throws {
        #expect(throws: GReaderError.malformedServerURL("rss.pickysysadmin.ca")) {
            try GReaderEndpoint(serverURLString: "rss.pickysysadmin.ca")
        }
    }

    @Test("https:// is accepted")
    func httpsIsAccepted() throws {
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca/")
        #expect(endpoint.apiRoot.absoluteString == "https://rss.pickysysadmin.ca/api/greader.php")
    }

    @Test("Surrounding whitespace is trimmed before validation")
    func whitespaceIsTrimmed() throws {
        let endpoint = try GReaderEndpoint(serverURLString: "  https://rss.pickysysadmin.ca/\n")
        #expect(endpoint.apiRoot.absoluteString == "https://rss.pickysysadmin.ca/api/greader.php")
    }

    @Test("A pasted greader.php URL isn't doubled up")
    func fullAPIURLIsNotDuplicated() throws {
        // Users copy this straight out of the FreshRSS profile page.
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca/api/greader.php")
        #expect(endpoint.apiRoot.absoluteString == "https://rss.pickysysadmin.ca/api/greader.php")
    }

    @Test("A subdirectory install keeps its path")
    func subdirectoryInstallIsPreserved() throws {
        let endpoint = try GReaderEndpoint(serverURLString: "https://example.com/freshrss/")
        #expect(endpoint.apiRoot.absoluteString == "https://example.com/freshrss/api/greader.php")
    }

    // MARK: Encoding

    @Test("Reserved characters in category names are escaped")
    func categoryNamesAreEscaped() {
        // URLComponents would leave the ampersand alone — it's a legal query
        // character — and split the query in half. Hence the hand-rolled encoder.
        #expect(GReaderFormEncoding.escape("user/-/label/Category&3")
                == "user%2F-%2Flabel%2FCategory%263")
        #expect(GReaderFormEncoding.escape("user/-/label/Category 1")
                == "user%2F-%2Flabel%2FCategory%201")
        #expect(GReaderFormEncoding.escape("user/-/label/Category,2")
                == "user%2F-%2Flabel%2FCategory%2C2")
    }

    @Test("Unreserved characters are left alone")
    func unreservedCharactersSurvive() {
        #expect(GReaderFormEncoding.escape("abcXYZ019-._~") == "abcXYZ019-._~")
    }

    @Test("A plus sign is escaped rather than read as a space")
    func plusIsEscaped() {
        #expect(GReaderFormEncoding.escape("a+b") == "a%2Bb")
    }

    @Test("Repeated parameter names are preserved in order")
    func repeatedParametersSurvive() {
        // stream/items/contents identifies items with a repeated `i=`.
        let query = GReaderFormEncoding.query([("i", "1"), ("i", "2"), ("i", "3")])
        #expect(query == "i=1&i=2&i=3")
    }

    // MARK: Requests

    @Test("ClientLogin posts the credentials as a form")
    func clientLoginShape() throws {
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca")
        let request = endpoint.clientLogin(username: "claude", password: "p@ss word")

        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString
                == "https://rss.pickysysadmin.ca/api/greader.php/accounts/ClientLogin")
        #expect(String(decoding: request.httpBody!, as: UTF8.self)
                == "Email=claude&Passwd=p%40ss%20word")
    }

    @Test("GET requests hang off /reader/api/0/ and ask for JSON")
    func getShape() throws {
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca")
        let request = endpoint.get("subscription/list")

        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString
                == "https://rss.pickysysadmin.ca/api/greader.php/reader/api/0/subscription/list?output=json")
    }

    @Test("The token endpoint opts out of output=json")
    func tokenRequestIsPlaintext() throws {
        // It answers with a bare token, and asking for JSON makes FreshRSS
        // return the token wrapped in nothing useful.
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca")
        let request = endpoint.get("token", json: false)
        #expect(request.url?.query == nil)
    }

    @Test("Stream queries escape the stream id")
    func streamQueryEscaping() throws {
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca")
        let request = endpoint.get(
            "stream/items/ids",
            query: [
                ("s", StreamID.category("Category&3").rawValue),
                ("n", "1000"),
                ("xt", StreamID.read.rawValue),
            ]
        )
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            .percentEncodedQuery

        #expect(query == "s=user%2F-%2Flabel%2FCategory%263"
                + "&n=1000"
                + "&xt=user%2F-%2Fstate%2Fcom.google%2Fread"
                + "&output=json")
    }

    @Test("POST bodies carry the edit token as T")
    func postCarriesEditToken() throws {
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca")
        let request = endpoint.post(
            "edit-tag",
            form: [("i", "tag:google.com,2005:reader/item/00065840df55c158"),
                   ("a", StreamID.read.rawValue)],
            editToken: "TOKEN"
        )

        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type")
                == "application/x-www-form-urlencoded")

        let body = String(decoding: request.httpBody!, as: UTF8.self)
        #expect(body.hasSuffix("&T=TOKEN"))
        #expect(body.contains("a=user%2F-%2Fstate%2Fcom.google%2Fread"))
    }

    @Test("A POST without an edit token omits T entirely")
    func postWithoutEditToken() throws {
        // stream/items/contents is a POST purely because of body length; it
        // isn't a mutation and FreshRSS doesn't want a token for it.
        let endpoint = try GReaderEndpoint(serverURLString: "https://rss.pickysysadmin.ca")
        let request = endpoint.post("stream/items/contents", form: [("i", "1")], editToken: nil)
        #expect(String(decoding: request.httpBody!, as: UTF8.self) == "i=1")
    }
}
