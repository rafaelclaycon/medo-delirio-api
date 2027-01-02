//
//  MedoContent+Authors.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 01/01/27.
//

import Fluent
import Vapor

/// App versions from before `authorIds` only read `authorId`. It's normally the first author,
/// but a sound with several can have someone outside the list there, like the "Lula e
/// Bolsonaro" entry, so those versions still show everyone's name.
extension MedoContent {

    /// Every author, the primary one first. Empty for songs, which have none.
    var allAuthorIds: [String] {
        if let authorIds, !authorIds.isEmpty {
            return authorIds
        }
        return authorId.isEmpty ? [] : [authorId]
    }

    /// For content decoded from a request and about to be created: checks the authors it came
    /// with. Without `authorIds`, `authorId` stays as sent.
    func settleAuthors(on db: any Database) async throws {
        guard contentType == .sound else {
            authorIds = nil
            return
        }
        if let authorIds {
            try await setAuthors(authorIds, oldVersionsAuthorId: authorId, on: db)
        }
    }

    /// Takes the authors from an update request.
    ///
    /// A MedoHelper from before `authorIds` existed only sends `authorId`, including when it
    /// replaces a sound's file. That must not erase the other authors, so without a list only
    /// what `authorId` stands for changes.
    func updateAuthors(from request: MedoContent, on db: any Database) async throws {
        guard request.contentType == .sound else {
            authorId = request.authorId
            authorIds = nil
            return
        }
        if let sentIds = request.authorIds {
            try await setAuthors(sentIds, oldVersionsAuthorId: request.authorId, on: db)
        } else {
            updateAuthorId(to: request.authorId)
        }
    }

    private func updateAuthorId(to newId: String) {
        let currentIds = allAuthorIds
        let isOutsideTheList = !currentIds.contains(authorId)
        if isOutsideTheList, !newId.isEmpty, !currentIds.contains(newId.uppercased()) {
            authorId = newId
            return
        }
        // `authorId` is the primary author, or is about to be.
        let others = isOutsideTheList ? currentIds[...] : currentIds.dropFirst()
        let ids = newId.isEmpty ? [] : [newId] + others.filter { $0 != newId.uppercased() }
        authorId = newId
        authorIds = ids.count > 1 ? ids : nil
    }

    /// `authorIds` is only stored when there is more than one. `oldVersionsAuthorId` only
    /// counts then, and if it isn't in the list: otherwise `authorId` is the first author.
    private func setAuthors(_ sentIds: [String], oldVersionsAuthorId: String, on db: any Database) async throws {
        let ids = try await Self.validAuthorIds(from: sentIds, on: db)
        authorId = ids[0]
        authorIds = ids.count > 1 ? ids : nil

        if ids.count > 1, !oldVersionsAuthorId.isEmpty, !ids.contains(oldVersionsAuthorId.uppercased()) {
            authorId = try await Self.validAuthorIds(from: [oldVersionsAuthorId], on: db)[0]
        }
    }

    /// The ids in the order sent, without repeats and in the uppercase form authors are served
    /// with. Deleted authors pass: refusing them would block every edit to a sound that still
    /// lists one.
    private static func validAuthorIds(from sentIds: [String], on db: any Database) async throws -> [String] {
        guard !sentIds.isEmpty else {
            throw Abort(.badRequest, reason: "authorIds can't be empty.")
        }

        var ids: [UUID] = []
        for sentId in sentIds {
            guard let id = UUID(uuidString: sentId) else {
                throw Abort(.badRequest, reason: "Invalid author id: \(sentId).")
            }
            if !ids.contains(id) {
                ids.append(id)
            }
        }

        let knownIds = Set(try await Author.query(on: db).filter(\.$id ~~ ids).all(\.$id))
        if let unknownId = ids.first(where: { !knownIds.contains($0) }) {
            throw Abort(.badRequest, reason: "Unknown author: \(unknownId.uuidString).")
        }
        return ids.map(\.uuidString)
    }
}
