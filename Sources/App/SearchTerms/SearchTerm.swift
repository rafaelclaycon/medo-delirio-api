//
//  SearchTerm.swift
//  medo-delirio-api
//

import Foundation

/// What someone typed in the app's search, ready to be counted.
///
/// The app cleans terms the same way before sending them (its own `SearchTerm`), so
/// something that looks personal shouldn't even get here. This is the second check.
enum SearchTerm {

    static let lengths = 2...60
    /// Phone numbers and CPFs have more digits than this. Dates and years don't.
    static let maxDigits = 6

    /// Lowercase, without accents or extra spaces, so spellings count together. `nil` for
    /// what isn't counted: too short, too long to be a search, or possibly personal.
    static func clean(_ text: String) -> String? {
        let term = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")

        guard
            lengths.contains(term.count),
            !term.contains("@"),
            !term.contains("://"),
            term.count(where: \.isNumber) <= maxDigits
        else { return nil }
        return term
    }
}
