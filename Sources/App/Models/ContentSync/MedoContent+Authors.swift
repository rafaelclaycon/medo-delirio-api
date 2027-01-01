//
//  MedoContent+Authors.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 01/01/27.
//

import Fluent
import Vapor

extension MedoContent {

    /// Every author, the primary one first. Empty for songs, which have none.
    var allAuthorIds: [String] {
        if let authorIds, !authorIds.isEmpty {
            return authorIds
        }
        return authorId.isEmpty ? [] : [authorId]
    }

    /// For content decoded from a request and about to be created: checks the `authorIds` it
    /// came with, if any, and makes `authorId` follow them.
    func settleAuthors(on db: any Database) async throws {
        guard contentType == .sound else {
            authorIds = nil
            return
        }
        if let authorIds {
            setAuthors(try await Self.validAuthorIds(from: authorIds, on: db))
        }
    }

    /// Takes the authors from an update request.
    ///
    /// A MedoHelper from before `authorIds` existed only sends `authorId`, including when it
    /// replaces a sound's file. That must not erase the other authors, so without a list only
    /// the primary author changes.
    func updateAuthors(from request: MedoContent, on db: any Database) async throws {
        guard request.contentType == .sound else {
            authorId = request.authorId
            authorIds = nil
            return
        }
        if let sentIds = request.authorIds {
            setAuthors(try await Self.validAuthorIds(from: sentIds, on: db))
        } else {
            let newPrimary = request.authorId
            let others = newPrimary.isEmpty ? [] : allAuthorIds.dropFirst().filter { $0 != newPrimary.uppercased() }
            setAuthors([newPrimary] + others)
        }
    }

    /// `ids` must not be empty. `authorIds` is only stored when there is more than one.
    private func setAuthors(_ ids: [String]) {
        authorId = ids[0]
        authorIds = ids.count > 1 ? ids : nil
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
