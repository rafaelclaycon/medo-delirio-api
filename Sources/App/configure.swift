//
//  configure.swift
//  medo-delirio-api
//
//  Created by Rafael Claycon Schmitt on 01/06/22.
//

import Fluent
import FluentSQLiteDriver
import Vapor

// configures your application
public func configure(_ app: Application) async throws {
    // Serves the files in /Public. `defaultFile` and the redirect make /admin open
    // Public/admin/index.html, the web admin.
    app.middleware.use(AdminPageHeadersMiddleware())
    app.middleware.use(FileMiddleware(
        publicDirectory: app.directory.publicDirectory,
        defaultFile: "index.html",
        directoryAction: .redirect
    ))
    
    let corsConfiguration = CORSMiddleware.Configuration(
        allowedOrigin: .all,
        allowedMethods: [.GET, .POST, .PUT, .OPTIONS, .DELETE, .PATCH],
        allowedHeaders: [.accept, .authorization, .contentType, .origin, .xRequestedWith, .userAgent, .accessControlAllowOrigin]
    )
    let cors = CORSMiddleware(configuration: corsConfiguration)
    app.middleware.use(cors, at: .beginning)

    if app.environment == .testing {
        app.databases.use(.sqlite(.memory), as: .sqlite)
    } else {
        app.databases.use(.sqlite(.file("db.sqlite")), as: .sqlite)
    }

    app.migrations.add(CreateShareCountStat())
    app.migrations.add(CreateClientDeviceInfo())
    app.migrations.add(CreateShareBundleIdLog())
    app.migrations.add(CreatePushDevice())
    app.migrations.add(AddDateFieldToShareCountStat())
    app.migrations.add(CreateUserFolderLog())
    app.migrations.add(CreateUserFolderContentLog())
    app.migrations.add(CreateStillAliveSignal())
    app.migrations.add(CreateUsageMetric())
    app.migrations.add(CreateUpdateEvent())
    app.migrations.add(CreateMedoContent())
    app.migrations.add(CreateAuthor())
    app.migrations.add(CreateContentFile())
    app.migrations.add(CreateMusicGenre())
    app.migrations.add(AddExternalLinksFieldToAuthor())
    app.migrations.add(AddLogDateTimeFieldToUserFolderContentLog())
    app.migrations.add(CreateReaction())
    app.migrations.add(CreateReactionSound())
    app.migrations.add(AddImageAuthorAttributionToReaction())
    app.migrations.add(AddUniqueConstraintToInstallId())
    app.migrations.add(CreateLastKnownEpisode())
    app.migrations.add(CreatePushChannel())
    app.migrations.add(CreateDeviceChannel())
    app.migrations.add(AddNotificationTrackingToLastKnownEpisode())
    app.migrations.add(MakePushTokenOptional())
    app.migrations.add(RepairShareCountStatContentTypes())
    app.migrations.add(CreateEpisode())
    app.migrations.add(CreateServerSetting())
    app.migrations.add(AddWeeklyHighlightsChannel())
    app.migrations.add(CreateWeeklyHighlightLog())
    app.migrations.add(CreateChannelSubscriptionEvent())
    app.migrations.add(AddIsWatchPairedToClientDeviceInfo())
    app.migrations.add(AddUsageMetricDateTimeIndex())
    app.migrations.add(CreatePlayLog())
    app.migrations.add(AddFeaturedRankFieldToAuthor())
    app.migrations.add(CreateCampaignPledge())
    app.migrations.add(AddShareCountStatDateTimeIndex())
    app.migrations.add(CreateSearchTermCount())
    app.migrations.add(CreateSearchLog())
    app.migrations.add(AddIsUsageDataEnabledToStillAliveSignal())
    app.migrations.add(AddStillAliveSignalInstallIdIndex())
    app.migrations.add(ReplaceStillAliveSignalInstallIdIndex())
    app.migrations.add(CreateDeviceModelRename())
    app.migrations.add(AddAuthorIdsFieldToMedoContent())

    try await app.autoMigrate()

    app.electionLiveStore = ElectionLiveStore()
    app.pushBroadcastStore = PushBroadcastStore()
    // Optional, unlike the other passwords: without it the web admin's login is off.
    app.adminSessionStore = AdminSessionStore(password: Environment.get("ADMIN_WEB_PASSWORD"))

    try routes(app)

    // Off unless CONTENT_HUB_ENABLED=true. With it off, its table and routes don't exist.
    if let contentHub = ContentHubConfig.fromEnvironment(workingDirectory: app.directory.workingDirectory) {
        try await app.enableContentHub(contentHub)
    }
    
    if Environment.get("RSS_POLLING_ENABLED")?.lowercased() == "true" {
        app.lifecycle.use(RSSPollingLifecycle())
    } else {
        app.logger.info("RSS polling is disabled (RSS_POLLING_ENABLED != true)")
    }

    if Environment.get("WEEKLY_HIGHLIGHTS_ENABLED")?.lowercased() == "true" {
        app.lifecycle.use(WeeklyHighlightsLifecycle())
    } else {
        app.logger.info("Weekly highlights is disabled (WEEKLY_HIGHLIGHTS_ENABLED != true)")
    }

    if Environment.get("ELECTION_POLLING_ENABLED")?.lowercased() == "true" {
        app.lifecycle.use(ElectionPollingLifecycle())
    } else {
        app.logger.info("Election polling is disabled (ELECTION_POLLING_ENABLED != true)")
    }
    
    if app.environment != .testing {
        app.lifecycle.use(SearchLogCleanupLifecycle())
        try await app.configurePush()
        app.databases.middleware.use(UpdateEventPushMiddleware(app: app), on: .sqlite)
    }
}
