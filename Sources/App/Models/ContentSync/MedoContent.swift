//
//  Content.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 30/04/23.
//

import Fluent
import Vapor

final class MedoContent: Model, Content, @unchecked Sendable {

    static let schema = "MedoContent"
    
    @ID(key: .id)
    var id: UUID?

    @Field(key: "title")
    var title: String
    
    /// The only author that app versions from before `authorIds` know. See `MedoContent+Authors`.
    @Field(key: "authorId")
    var authorId: String

    /// Every author in order, the primary one first, for a sound that has more than one.
    /// Nil otherwise: read `allAuthorIds` to cover both.
    ///
    /// `@OptionalField` because requests from an older MedoHelper don't have the key.
    @OptionalField(key: "authorIds")
    var authorIds: [String]?

    @Field(key: "description")
    var description: String
    
    @Field(key: "fileId")
    var fileId: String
    
    @Field(key: "creationDate")
    var creationDate: String
    
    @Field(key: "duration")
    var duration: Double
    
    @Field(key: "isOffensive")
    var isOffensive: Bool
    
    @Field(key: "musicGenre")
    var musicGenre: String?
    
    @Field(key: "contentType")
    var contentType: ContentType
    
    @Field(key: "isHidden")
    var isHidden: Bool
    
    init() { }
    
    init(
        sound: Sound
    ) {
        self.id = UUID(uuidString: sound.id)
        self.title = sound.title
        self.authorId = sound.authorId
        self.authorIds = sound.authorIds
        self.description = sound.description
        self.fileId = sound.filename
        self.creationDate = sound.dateAdded?.iso8601withFractionalSeconds ?? Date().iso8601withFractionalSeconds
        self.duration = sound.duration
        self.isOffensive = sound.isOffensive
        self.musicGenre = nil
        self.contentType = .sound
        self.isHidden = false
    }
    
    init(
        song: Song
    ) {
        self.id = UUID(uuidString: song.id)
        self.title = song.title
        self.authorId = ""
        self.description = song.description
        self.fileId = song.filename
        self.creationDate = song.dateAdded?.iso8601withFractionalSeconds ?? Date().iso8601withFractionalSeconds
        self.duration = song.duration
        self.isOffensive = song.isOffensive
        self.musicGenre = song.genreId
        self.contentType = .song
        self.isHidden = false
    }
}
