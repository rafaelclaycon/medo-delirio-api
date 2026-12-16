//
//  LatestEpisodesResponse.swift
//  medo-delirio-api
//

import Vapor

/// One of the podcast's newest episodes, as the RSS polling stored it. The web admin
/// pairs these with the transcript manifest to show which episodes have a transcript.
struct LatestEpisode: Content, Equatable {
    /// The same ID the transcript files use (`transcripts/v1/<id>.srt`).
    let id: String
    let title: String
    /// ISO 8601, or nil when the feed didn't give one.
    let pubDate: String?
}
