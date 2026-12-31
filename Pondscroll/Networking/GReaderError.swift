//
//  GReaderError.swift
//  Pondscroll
//

import Foundation

/// Every failure the GReader layer can produce.
///
/// Deliberately flat: the UI only ever needs to distinguish "your credentials or
/// server are wrong" from "the network is having a bad day", and the sync engine
/// only needs to know whether retrying is worthwhile.
nonisolated enum GReaderError: Error, Equatable {

    /// The server URL used a scheme other than `https`. Pondscroll never speaks
    /// plaintext — see the transport decision in the implementation plan.
    case insecureScheme(String)

    /// The server URL could not be parsed, or had no host.
    case malformedServerURL(String)

    /// `ClientLogin` returned success but no `Auth=` line, or was rejected.
    case authenticationFailed

    /// A request came back 401 even after re-authenticating once.
    case unauthorized

    /// A non-2xx response that isn't 401.
    case httpFailure(status: Int)

    /// The body decoded as neither the expected JSON shape nor a known plaintext form.
    case malformedResponse(String)

    /// A mutation needed an edit token and the server refused to issue one.
    case missingEditToken

    /// The request was redirected, arrived without its `Authorization` header,
    /// and was refused. The address is the server's problem to fix, not the
    /// account's — which is the whole reason this is not `unauthorized`.
    case redirectedAndUnauthorized(host: String)

    /// A redirect pointed somewhere the request mustn't go: anywhere but the
    /// server in Settings for a login, or plain http for the rest (#135).
    case redirectRefused(host: String)

    /// An answer ran past its limit in `GReaderClient`, so it was dropped whole
    /// rather than used in part (#135).
    case responseTooLarge(megabytes: Int)
}

extension GReaderError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .insecureScheme(let scheme):
            "The server address must start with https:// (got \(scheme)://)."
        case .malformedServerURL(let string):
            "\"\(string)\" isn't a valid server address."
        case .authenticationFailed:
            "The server rejected that username or API password."
        case .unauthorized:
            "The session expired and could not be renewed."
        case .httpFailure(let status):
            "The server returned an error (HTTP \(status))."
        case .malformedResponse(let detail):
            "The server sent a response Pondscroll couldn't read: \(detail)"
        case .missingEditToken:
            "The server wouldn't issue an edit token, so changes can't be sent."
        case .redirectedAndUnauthorized(let host):
            """
            The server redirected the request to \(host), which drops the \
            sign-in credentials, and then refused it. Check the server address \
            in Settings — this isn't a problem with your username or password.
            """
        case .redirectRefused(let host):
            """
            The server tried to send Pondscroll to \(host.isEmpty ? "another address" : host), \
            so it stopped. Check the server address in Settings.
            """
        case .responseTooLarge(let megabytes):
            "The server sent more than \(megabytes) MB in one answer, so Pondscroll stopped reading it."
        }
    }
}
