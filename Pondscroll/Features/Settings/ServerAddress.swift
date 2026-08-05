//
//  ServerAddress.swift
//  Pondscroll
//

import Foundation

/// Turns what the user typed into a server URL, or says why it can't.
///
/// Split out from the sign-in view so the rules are testable without a form.
/// Chunk 7's Settings account section validates through this same function.
nonisolated enum ServerAddress {

    /// Parses a typed address.
    ///
    /// A bare host gains `https://`, because typing `rss.example.com` means
    /// exactly one thing and refusing it is pedantry. An explicit `http://` is
    /// rejected rather than upgraded: silently changing what the user asked for
    /// is how a transport rule becomes a surprise. Everything else follows the
    /// same validation `GReaderEndpoint` applies at request time, so an address
    /// this accepts can't fail differently on the first real call.
    static func parse(_ input: String) -> Result<URL, GReaderError> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.malformedServerURL(trimmed))
        }

        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate) else {
            return .failure(.malformedServerURL(trimmed))
        }

        do {
            // Validating through the endpoint rather than re-checking the scheme
            // here means there's one definition of an acceptable server URL.
            _ = try GReaderEndpoint(serverURL: url)
        } catch let error as GReaderError {
            return .failure(error)
        } catch {
            return .failure(.malformedServerURL(trimmed))
        }

        return .success(url)
    }
}
