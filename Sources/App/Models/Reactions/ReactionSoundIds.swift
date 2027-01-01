//
//  ReactionSoundIds.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 31/12/26.
//

import Vapor

/// A reaction and the ids of its sounds, in the reaction's order.
struct ReactionSoundIds: Content, Equatable {

    let reactionId: String
    let title: String
    let soundIds: [String]
}
