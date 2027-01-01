//
//  ReactionsController.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 01/05/24.
//

import Vapor
import Fluent

// MARK: - GET

struct ReactionsController {

    func getReactionHandlerV4(req: Request) async throws -> Reaction {
        guard
            let rawId = req.parameters.get("reactionId", as: String.self),
            let reactionId = UUID(uuidString: rawId)
        else {
            throw Abort(.badRequest)
        }
        guard let reaction = try await Reaction.query(on: req.db)
            .filter(\.$id == reactionId)
            .first()
        else {
            throw Abort(.notFound)
        }
        return reaction
    }

    func getReactionSoundsHandlerV4(req: Request) async throws -> [ReactionSound] {
        guard let reactionId = req.parameters.get("reactionId", as: String.self) else {
            throw Abort(.badRequest)
        }
        return try await ReactionSound.query(on: req.db)
            .filter(\.$reactionId == reactionId)
            .all()
    }

    func getAllReactionsHandlerV4(req: Request) async throws -> [Reaction] {
        try await Reaction.query(on: req.db)
            .all()
    }

    /// Which sounds each reaction has, all in one go and with nothing else, for the app to find
    /// what someone's favorites have in common. Reactions without sounds are left out.
    func getReactionSoundIdsHandlerV4(req: Request) async throws -> [ReactionSoundIds] {
        let reactions = try await Reaction.query(on: req.db)
            .sort(\.$position)
            .all()
        let sounds = try await ReactionSound.query(on: req.db)
            .sort(\.$position)
            .all()
        // Reaction ids are kept as text here, so their case can differ.
        let soundsByReaction = Dictionary(grouping: sounds) { UUID(uuidString: $0.reactionId) }

        return reactions.compactMap { reaction in
            guard let id = reaction.id, let sounds = soundsByReaction[id] else { return nil }
            return ReactionSoundIds(reactionId: id.uuidString, title: reaction.title, soundIds: sounds.map(\.soundId))
        }
    }

    func getReactionsForSoundHandler(req: Request) async throws -> [Reaction] {
        guard let soundId = req.parameters.get("soundId", as: String.self) else {
            throw Abort(.badRequest)
        }
        let reactions = try await ReactionSound.query(on: req.db)
            .filter(\.$soundId == soundId)
            .all()
        let reactionIds = reactions.compactMap { UUID(uuidString: $0.reactionId) }

        return try await Reaction.query(on: req.db)
            .filter(\.$id ~~ reactionIds)
            .all()
    }
}

// MARK: - POST

extension ReactionsController {

    func postCreateReactionHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.reactionsPassword) else {
            throw Abort(.forbidden)
        }

        let content = try req.content.decode(Reaction.self)

        try await req.db.transaction { transaction in
            try await content.save(on: transaction)
        }

        return .ok
    }

    func postAddSoundsToReactionHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.reactionsPassword) else {
            throw Abort(.forbidden)
        }

        let sounds = try req.content.decode([ReactionSound].self)

        try await req.db.transaction { transaction in
            for sound in sounds {
                try await sound.save(on: transaction)
            }
        }
        return .ok
    }
}


// MARK: - PUT

extension ReactionsController {

    func putUpdateReactionHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.reactionsPassword) else {
            throw Abort(.forbidden)
        }

        let reaction = try req.content.decode(Reaction.self)

        guard let existingReaction = try await Reaction.find(reaction.id, on: req.db) else {
            throw Abort(.notFound)
        }
        existingReaction.title = reaction.title
        existingReaction.position = reaction.position
        existingReaction.image = reaction.image
        existingReaction.lastUpdate = reaction.lastUpdate
        existingReaction.attributionText = reaction.attributionText
        existingReaction.attributionURL = reaction.attributionURL

        try await existingReaction.save(on: req.db)
        return .ok
    }
}


// MARK: - DELETE

extension ReactionsController {

    func deleteAllReactionsHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.reactionsPassword) else {
            throw Abort(.forbidden)
        }
        do {
            try await Reaction.query(on: req.db).delete()
        } catch {
            req.logger.error("Failed to delete reactions: \(error.localizedDescription)")
            throw Abort(.internalServerError, reason: "Failed to delete Reactions.")
        }
        return .ok
    }

    /// Deletes all sounds for all Reactions.
    func deleteAllReactionSoundsHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.reactionsPassword) else {
            throw Abort(.forbidden)
        }
        do {
            try await ReactionSound.query(on: req.db).delete()
        } catch {
            req.logger.error("Failed to delete reaction sounds: \(error.localizedDescription)")
            throw Abort(.internalServerError, reason: "Failed to delete Reaction sounds.")
        }
        return .ok
    }

    /// Deletes all sounds for a specific Reaction.
    func deleteReactionSoundsHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.reactionsPassword) else {
            throw Abort(.forbidden)
        }

        guard let reactionId = req.parameters.get("id", as: String.self) else {
            throw Abort(.badRequest)
        }

        let contents = try await ReactionSound.query(on: req.db)
            .filter(\.$reactionId == reactionId)
            .all()
        for content in contents {
            try await content.delete(on: req.db)
        }
        return .ok
    }

    func deleteReactionHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.reactionsPassword) else {
            throw Abort(.forbidden)
        }
        guard
            let reactionIdString = req.parameters.get("id", as: String.self),
            let reactionId = UUID(uuidString: reactionIdString)
        else {
            throw Abort(.badRequest)
        }
        try await Reaction.query(on: req.db)
            .filter(\.$id == reactionId)
            .delete()
        return .ok
    }
}

// MARK: - Routes

extension ReactionsController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let v4 = routes.grouped("api", "v4")

        v4.get("reactions", use: getAllReactionsHandlerV4)
        v4.get("reaction", ":reactionId", use: getReactionHandlerV4)
        v4.get("reaction-sounds", ":reactionId", use: getReactionSoundsHandlerV4)
        v4.get("reaction-sound-ids", use: getReactionSoundIdsHandlerV4)
        v4.get("reactions-for-sound", ":soundId", use: getReactionsForSoundHandler)
        v4.post("create-reaction", use: postCreateReactionHandlerV4)
        v4.post("add-sounds-to-reaction", use: postAddSoundsToReactionHandlerV4)
        v4.put("reaction", use: putUpdateReactionHandlerV4)
        v4.delete("delete-all-reactions", use: deleteAllReactionsHandlerV4)
        v4.delete("delete-all-reaction-sounds", use: deleteAllReactionSoundsHandlerV4)
        v4.delete("delete-reaction-sounds", ":id", use: deleteReactionSoundsHandlerV4)
        v4.delete("delete-reaction", ":id", use: deleteReactionHandlerV4)
    }
}
