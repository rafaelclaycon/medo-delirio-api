# Vapor Modernization Plan

Bringing `medo-delirio-api` up to current Vapor 4 / Swift 6 standards without breaking the production API.

**Baseline (Oct 2026):** Vapor 4.122, Fluent 4.13, FluentSQLiteDriver 4.9, APNS 3.0, FeedKit 9.1, Swift 6.4 toolchain.

Already modern before this plan started: async `@main` entrypoint using `Application.make` / `execute` / `asyncShutdown`, all 34 migrations are `AsyncMigration`, secrets come from environment variables, and tests use `Application.make(.testing)`.

## Status

| Phase | What | Status |
|---|---|---|
| 1 | Swift 6 language mode and `Sendable` cleanup | ✅ Done, observed in production Oct 12–26 |
| 2 | Background jobs: async RSS fetch, cancellable `Task` loops | ✅ Done, observed in production Oct 26 – Nov 1 |
| 3 | Convert the remaining `EventLoopFuture` handlers to `async`/`await` | ✅ Done, in production since mid-November |
| 4 | Optional cleanups: `RouteCollection`, Swift Testing, explicit JWTKit dependency, package layout | ✅ Done, in production since mid-November |
| 5 | Move admin passwords out of URL paths (breaking API change) | ✅ Done: header-only since Nov 28, passwords rotated, election routes off |
| 6 | Test on GitHub Actions, and build releases there instead of on the Linode | ✅ Done: every release built by GitHub Actions since Nov 28, with crash backtraces since `v2026.11.29` |
| 7 | Small cleanups: unused code, one status for wrong passwords, constant-time password checks | ✅ Done, in production since Dec 4 (`v2026.12.03`) |

---

## Phase 1: Swift 6 language mode ✅

Commits:

- `519d424` Mark Fluent models as `@unchecked Sendable`
- `a71d785` Discard the weekly highlights result in the scheduled task
- `3a40188` Adopt the Swift 6 language mode

What changed:

- **24 Fluent models** now declare `@unchecked Sendable`. Vapor recommends this for Fluent models because they are mutable classes with property wrappers. It only affects compilation. No model instance is stored in shared state; they are created per request.
- **`ExternalLink`** changed from `final class` to `struct`. It isn't used anywhere else.
- **`WeeklyHighlightsLifecycle`** now writes `_ = await service.sendWeeklyHighlights()`. The function keeps its warning for unused results, because the manual route uses the result.
- **`Package.swift`:**
  - `swift-tools-version` 5.10 → 6.0, which enables Swift 6 mode.
  - macOS 12 → 13.
  - Dependency minimums raised from `4.0.0` to the versions we build against.
  - `Package.resolved` did not change.
- **Shared ISO 8601 formatters** in `Date+.swift` and `ElectionLiveUsageSeries.swift` are marked `nonisolated(unsafe)`. They are configured once and never mutated. They were deliberately *not* replaced with `ISO8601FormatStyle`, because their strings are stored in SQLite and compared as text.
- **`WeeklyHighlightsService.brtDateFormatter`** changed from `static var` to `static let`. `DateFormatter` is already `Sendable`.
- **`ReleaseConfigs.swift`** now uses `@preconcurrency import JWTKit`, because jwt-kit 4 does not mark its types as `Sendable`.

Result: the build has no warnings or errors in project code, and all 134 tests pass.

### Deploy checklist

- [x] The production build environment uses **Swift 6.0 or newer**. The server has Swift 6.3.3, installed with swiftly.
- [x] The release build succeeds on the server: `swift build -c release` took 138 s with Swift 6.3.3 on Linux.
- [x] Deployed on 2026-10-12. The server moved from `31148b4` to `3a40188`, so `3a40188` was the only new commit in this deploy.

### What to watch during the observation week

Phase 1 is expected to change almost nothing at runtime: the Sendable annotations only matter to the compiler, and the formatters and date strings are unchanged. Swift 6 mode does add runtime actor-isolation checks. The project has no `@MainActor` code, only plain actors (`ElectionLiveStore`, `EventIdWrapper`, `ContentUpdatePushService`, `APNsProviderToken`), so a crash from these checks is unlikely. That is still the main runtime change to watch for.

- [ ] **Startup logs:** look for "RSS polling scheduled every 20 minutes", "Weekly highlights scheduled every Friday at 18:00 BRT…", and the election polling line if it is enabled.
- [ ] **No crashes or restarts.** Search the logs for `Incorrect actor executor assumption` or other Swift runtime traps.
- [ ] **Content sync:** the app still downloads new sounds, songs, authors and update events. `dateTime` and `dateAdded` strings still look like `2026-10-12T21:00:00.000Z`.
- [ ] **Push notifications:**
  - At least one push is delivered, either a new-episode push or a content update push. This exercises the APNS JWT configuration in `ReleaseConfigs.Push`.
- [ ] **RSS polling:** "RSS poll: checking feed…" appears every 20 minutes, and new episodes are detected.
- [ ] **Weekly highlights:** sent on **Friday at 18:00 BRT**. Check that a `WeeklyHighlightLog` row is written for that day.
- [ ] **Statistics and rankings endpoints** respond as before. These include the share, play and episode rankings.
- [ ] **Election endpoints and the usage series**, if election polling is enabled.

### Rollback

All three commits can be reverted independently and none of them touch the database schema:

```bash
git revert 3a40188 a71d785 519d424
```

To roll back only the toolchain requirement, reverting `3a40188` is enough. The other two commits compile fine under Swift 5.10.

---

## Phase 2: Background jobs

**Why:** `RSSPollingService.checkForNewEpisode()` calls `FeedParser(URL:).parse()`, which is a **blocking** network request. That's why `RSSPollingLifecycle` runs it on `DispatchQueue.global`. Separately, `RSSPollingLifecycle` and `WeeklyHighlightsLifecycle` use `eventLoop.scheduleRepeatedTask`, start a `Task {}` that is never cancelled, and are not stopped on shutdown. `ElectionPollingLifecycle` already uses the better pattern.

**Changes:**

1. **RSS fetch:**
   - Download the feed with `app.client.get(feedURL)`, which uses async AsyncHTTPClient.
   - Parse the body with `FeedParser(data:)`. This needs no FeedKit upgrade; FeedKit 10 also offers an async API if we upgrade later.
   - Make `checkForNewEpisode()` `async` and remove the inner unstructured `Task`, so processing the episode and syncing episodes happen in order inside the job.
2. **Lifecycles:** rewrite `RSSPollingLifecycle` and `WeeklyHighlightsLifecycle` in the style of `ElectionPollingLifecycle`:
   - Each runs one long-lived `Task` that loops with `try await Task.sleep(for:)`.
   - The task is stored and cancelled in `shutdown` (or use `didBootAsync` / `shutdownAsync`).
   - Remove the `DispatchQueue` and `scheduleRepeatedTask` usage.
3. **Weekly highlights timing:** recompute "next Friday 18:00 BRT" on every iteration instead of adding a fixed 7-day interval. A fixed interval drifts if the job takes time, and is wrong if a timezone rule ever changes.

**Risk:** medium. These jobs send push notifications to every user, so a bug can double-send or skip a send.

**Safeguards already in place:**
- The new-episode cooldown in `LastKnownEpisode`.
- `WeeklyHighlightLog` records each send to prevent duplicates.
- Each job can be turned off with an env flag: `RSS_POLLING_ENABLED` and `WEEKLY_HIGHLIGHTS_ENABLED`.

**Verification:**
- [x] Unit tests for parsing the feed from `Data` (`RSSPollingServiceTests`). They use inline Spreaker-shaped XML instead of a fixture file and cover a valid feed, too few items, a latest item without a GUID, and invalid XML.
- [x] Unit tests for the "next Friday 18:00 BRT" calculation (`WeeklyHighlightsScheduleTests`), covering just before and just after 18:00 on a Friday and a server clock in UTC.
- [x] One-off check of the full poll against the live feed in the testing environment (in-memory database, no push): 901 episodes synced, and a second run correctly found nothing new.
- [x] After deploy (`fde8909`, Oct 26): the first poll ran 6 s after boot, the next one exactly 20 minutes later, and the Friday weekly highlights and new-episode notifications went out as usual.

**What was done (Oct 26):**

- **RSS fetch:** `checkForNewEpisode()` is `async`. It downloads the feed with `app.client` (30 s timeout) and parses it with `FeedParser(data:)` on `app.threadPool`. The parse takes ~0.1 s on a Mac and longer on the Nanode, and with 1 CPU the concurrency pool has a single thread, so blocking work stays off it.
- **Parse output:** `parseFeed` maps FeedKit items into a `Sendable` `FeedEpisode` struct, so FeedKit types don't spread into the sync code.
  - **Later (Dec 26):** FeedKit is gone. `PodcastFeedParser` reads the four fields we use with Foundation's `XMLParser`. FeedKit 10 rejects the whole feed when any field in it is malformed, which would have stopped new-episode notifications. Both gave the same 917 episodes for that day's feed.
- **Polls run one after another:** processing the episode and syncing episodes happen in order inside the poll. The next 20-minute wait starts only after a poll finishes. This also closes a latent double-send: before, if sending new-episode pushes (0.5 s per device) took longer than 20 minutes, the next poll could see the old GUID still in the database and notify everyone again.
- **Lifecycles:** `RSSPollingLifecycle` and `WeeklyHighlightsLifecycle` follow the `ElectionPollingLifecycle` pattern: one stored `Task`, cancelled in `shutdown`. The `DispatchQueue` and `scheduleRepeatedTask` usage is gone.
- **Weekly highlights:** the next Friday 18:00 BRT is recomputed before every wait, and the "next run in …" line is logged each time. The 60-second minimum wait stays, and the existing once-per-day guard in `sendWeeklyHighlights` still prevents duplicate sends.
- **Not done:** `PushBroadcastController` also starts a `Task {}` that isn't cancelled on shutdown. Its state lives in memory and is lost on restart anyway, so cancelling it wouldn't change much. Left as is.

---

## Phase 3: `EventLoopFuture` → `async`/`await`

About 87 `EventLoopFuture` usages remain in 8 controllers:

| Controller | `EventLoopFuture` | Test coverage |
|---|---|---|
| `StatisticsController` | ~~59~~ ✅ 0 | ✅ In 9 batches, Nov 1–2: batch 1 (sound share rankings, device counts), batch 2 (song share and episode play charts), batch 3 (posting share stats and bundle ids), batch 4 (reaction stats), batch 5 (active users and sessions), batch 6 (device, model and iOS version analytics), batch 7 (navigation and app version analytics), batch 8 (episode, share clip and chapter analytics), batch 9 (Retro 2025, tested on test-registered routes since its routes are off) |
| `ReactionsController` | ~~10~~ ✅ 0 | ✅ `ReactionsControllerTests` (converted Nov 1) |
| `AuthorsController` | ~~5~~ ✅ 0 | ✅ `AuthorsControllerTests`, every handler (converted Nov 1) |
| `UpdateEventsController` | ~~5~~ ✅ 0 | ✅ `UpdateEventsControllerTests` (converted Nov 1) |
| `MusicGenresController` | ~~3~~ ✅ 0 | ✅ `MusicGenresControllerTests` (converted Nov 1) |
| `SongsController` | ~~2~~ ✅ 0 | ✅ `SongsControllerTests` (converted Nov 1) |
| `SoundsController` | ~~2~~ ✅ 0 | ✅ `SoundsControllerTests` (converted Nov 1) |
| `StatusCheckController` | ~~1~~ ✅ 0 | ✅ `StatusCheckControllerTests` (converted Nov 1) |

**Approach:**

- Convert one controller per commit. Change `.flatMap` / `.map` chains to `try await`, and replace `req.eventLoop.makeSucceededFuture(x)` with `x`.
- **Before converting a controller without coverage, add a request-level test** that pins its current JSON response. Authors, update events, songs, sounds and music genres drive the app's content sync, so a changed response shape breaks the app for every user.
- Watch for subtle behaviour differences:
  - Errors thrown inside `flatMapThrowing` versus `Abort` statuses.
  - The order of side effects, such as writes that used to run concurrently and now run one after another.
  - `UpdateEventPushMiddleware` firing on saves.
- Do `StatisticsController` last. It is the largest file (about 2,800 lines) and has active feature work, so convert it in small batches between feature commits.

**Risk:** low to medium. This is mechanical work and tests can verify it, as long as tests are written first.

**What was done (Nov 1–2):** no `EventLoopFuture` code is left in `Sources/App`. Every controller or batch landed as two commits: tests that pin the old behaviour, then the conversion. The suite now has 324 tests.

- **SQL injection fixed, three places:**
  - `active-users-count-from/:date` and `sessions-count-from/:date` (behind the analytics password). Live in production.
  - The Retro 2025 routes. These are off, so they weren't exposed.
  - In each case a test showed an injected date reading every row on the old code.
- **Every query now binds its values.** This includes dates that were already validated or generated by the server.
- **Queries that used to run concurrently now run one after another.** SQLite serves one query at a time anyway.
- **Quirks pinned by tests, then decided on Nov 2.** Each was checked against the app, MedoHelper and the Oct 28 database copy.
  - **Fixed:** deleted reactions took top-3 slots as empty reactions (on 4 of the last 30 days); they're now left out, and titles may contain parentheses.
  - **Fixed:** top chapters counted every tap ever under MedoHelper's "Últimos 30 dias" header, with an arbitrary title; now 30 days and the latest title.
  - **Fixed:** invalid UUIDs in the content controllers return 400 instead of 500.
  - **Removed:** `install-id-count` (always 500) and `update-events-for-display` (unfinished). Neither had a single request in two weeks of nginx logs, and neither client calls them.
  - **Left as is:** a lowercase `contentId` in share posts would be missed by the charts, but none of the 806,604 stored rows has one.
  - **Left as is:** `total_timezones_count` counts installs that reported a time zone. The name is misleading, but that's the right denominator for MedoHelper's time zone pie.

---

## Phase 4: Optional cleanups

None of these change behaviour. Do them when convenient.

- ✅ **Declare JWTKit explicitly (Nov 6).** `Package.swift` now lists jwt-kit `from: "4.13.0"`, and the `JWTKit` product is in the `App` target.
  - **Why:** `APNsBroadcastClient` signs the broadcast push JWT with it, and `ReleaseConfigs` uses its `JWKIdentifier`.
  - **No version change:** `Package.resolved` is unchanged, still 4.13.5, the version APNSwift was already pulling in.
  - **What it protects against:** an APNS or APNSwift upgrade that stops depending on jwt-kit. Without the declaration, the build would fail with "no such module JWTKit" in the middle of that upgrade; with it, jwt-kit stays and the upgrade goes through.
  - **`@preconcurrency` stays** on the import in `ReleaseConfigs`, because `JWKIdentifier` isn't `Sendable` in jwt-kit 4.
  - **Undone on Dec 25:** the move to apns 5 removed jwt-kit. APNSwift 7 comes with its own token signer, which `APNsBroadcastClient` now uses too.
- ✅ **`RouteCollection` (Nov 6).** All 23 controllers register their own routes in `boot(routes:)`, in a `// MARK: - Routes` extension at the end of each file, and `routes.swift` is now just the list of `app.register(collection:)` calls.
  - **Inline closures:** the three closures that lived in `routes.swift` became named handlers. The app site association went to `ShareController`; `send-push-notification` and `test-weekly-highlights-push` went to `NotificationsController`.
  - **Proof nothing moved:** `RoutesTests` pins all 145 routes with their response types, and it passes unchanged before and after.
- ✅ **Swift Testing (Nov 2).** All 327 tests moved from `XCTVapor` + `XCTestCase` to `VaporTesting` + `@Test`, one to one, and `XCTVapor` is gone from `Package.swift`.
  - **App lifecycle:** each test runs inside `withTestApp`, built on Vapor's `withApp`. It shuts the app down even when the test throws.
  - **Parallel by default:** tests now run in parallel, so the suite takes about 5 s instead of 17 s. Each app has its own in-memory database. The password environment variables are set once per process, because `setenv` isn't safe alongside concurrent reads.
  - **Test-only change:** nothing ships to the server.
- ✅ **Package layout (Nov 6).** `Sources/Run` folded into `App`, which is now the single `executableTarget`, as in the current Vapor template. An explicit `.executable(name: "Run", …)` product keeps the binary at `.build/release/Run`, so the systemd unit doesn't change.
  - **`-cross-module-optimization` is gone.** It applied only to `App`, and controlled how much of its code other modules could inline. With a single target nothing imports `App` in release, and the dependencies were never built with it, so it was doing almost nothing.
  - **Measured on a Mac:** incremental release builds stayed at about 15–16 s, and the binary went from 59.95 MB to 59.80 MB.
  - **Booted:** the release binary boots and lists all 145 routes.
  - **On the Nanode:** compare the next deploy's `swift build -c release` time with the 138 s from Phase 1.

---

## Phase 5: Passwords in URL paths (needs a decision)

72 admin routes take their password as a `:password` path segment, for example `POST /api/v3/set-donor-names/:password`. Passwords in URLs end up in nginx access logs, proxy logs and shell history. (The count was 59 when this plan was written; routes added since then, like `retro2026-analytics`, follow the same pattern.)

### Who calls these routes (checked Nov 6)

**The app sends no passwords.** Every match in `MedoDelirioBrasilia` is a public GET on the same path (`v4/dynamic-banner`, `v4/money-info`, `v4/episode-highlight`, …) or a doc comment showing a manual call. Phase 5 does not need an app release.

**MedoHelper calls 52 of them**, all through `Secrets.*Password`:

| Where | Routes |
|---|---|
| `AnalyticsRepository` | 22 analytics GETs (`active-users-*`, `device-*`, `ios-version*`, `navigation-analytics`, `version-*`, `episode-analytics`, `share-clip-analytics`, `chapters-usage-analytics`, `folder-research-analytics`, `watch-pairing-rate`, `election-live-analytics` and `/series`, `games-analytics`, `retro2026-analytics`, `unique-users`) |
| `MedoHelperWidget/WidgetDataFetcher` | `widget-summary`, plus 4 of the analytics GETs above |
| `ContentRepository` | `create-sound`, `create-song`, `update-content`, `DELETE sound/:id`, `DELETE song/:id` |
| Sound, author and genre views | `import-sounds`, `import-songs`, `update-content-file`, `change-update-visibility`, `import-authors`, `create-author`, `update-author`, `DELETE author/:id`, `import-music-genres`, `create-music-genre` |
| `ReactionRepository` | `create-reaction`, `add-sounds-to-reaction`, `PUT reaction`, `delete-all-reactions`, `delete-all-reaction-sounds`, `delete-reaction-sounds/:id`, `delete-reaction/:id` |
| `PushBroadcastRepository` (one `request` helper) | `push-audience`, `GET`/`POST push-broadcasts`, `push-broadcast/:id`, `push-broadcast/:id/cancel` |
| `DonorsRepository`, `DynamicBannerRepository` | `set-donor-names`, `dynamic-banner` |

**20 have no caller in either codebase**, so they're manual calls (curl): `DELETE music-genre/:id`, `sessions-count-from`, `weekly-highlights-stats`, the 4 `election/*` admin routes, `retro-banner` (settings, set, delete), `episode-highlight` (set, delete), `money-info`, `anniversary-banner`, `promo-banner`, `rss-status`, `test-new-episode-push`, `test-weekly-highlights-push`, `repair-share-count-stat-content-types` and `replace-device-model-name`.

`POST /api/v1/send-push-notification` already takes its password in the JSON body, so it isn't part of this. Nothing calls it either.

### Plan

1. **Server, non-breaking.** ✅ Done in code Nov 13.
   - `req.adminPassword` (`Sources/App/AdminPassword.swift`) returns the `:password` segment, or else the `Authorization: Bearer` token. An empty token counts as none.
   - The 62 handler checks became `guard req.adminPassword == … else { throw … }`. On the old URLs the "missing password" branch could never run, because the router doesn't match an empty segment, so dropping it changes nothing there. On the new URLs, a missing password gets the same 401 or 403 that handler gives a wrong one.
   - `admin(.POST, "x", ":password", use:)` registers each route with and without its trailing `:password`. For step 4, change that helper to register only the second one.
   - **Exception: `replace-device-model-name`.** Its password sits in the middle (`:password/:oldName/:newName`), and Vapor's router can't hold `:oldName` and `:password` at the same position (a startup crash, which the route snapshot doesn't catch because it never builds the router). Its header route is `POST replace-device-model-name?oldName=…&newName=…`, and its handler now checks the password before the names.
   - Tests: `AdminPasswordTests` takes the 72 routes from the route snapshot. For each one, a wrong password in the path, no header, `Bearer wrong`, an empty bearer and Basic auth all get the same status, 401 or 403. The right password works in both the header and the path. The snapshot now lists 217 routes.
2. **MedoHelper.** ✅ Done in code Nov 13 (MedoHelper `53dbba5`).
   - `APIClient`'s methods take an optional `password:`. Requests built by hand (donors, dynamic banner, push broadcasts, the widget) use `URLRequest(url:password:)`, or the widget's own `get(from:password:)`.
   - A script checked every changed URL against the API's header routes: all 52 calls match one, and each uses the same password as before.
   - **Order matters:** MedoHelper and its widget call production, so ship this only after step 1 is live. Against an older API, every admin call gets a 404.
   - MedoHelper's own tests didn't run. They were already broken before this change: the test target's deployment target is macOS 15.0 against the app's 26.6, and `ReactionsCRUDViewModelTests` uses members the view model no longer has.
   - Still to do by hand: update your curl notes for the 20 manual routes (`-H "Authorization: Bearer $PW"`). For `replace-device-model-name`, use `?oldName=…&newName=…`.
3. **Watch the logs.** ✅ Done Nov 14–28. A script (`scripts/count-password-path-calls.sh`, removed in step 4) counted the nginx requests that still had a password in the path, listing route patterns only, never a password. The last old-style call was the iPhone widget's `widget-summary`, at Nov 14 14:47 UTC, a minute before its update. After that, 0 for the 14 days of logs nginx keeps.
4. **Server, breaking.** ✅ Deployed Nov 28.
   - The 72 `…/:password` routes are gone. `req.adminPassword` reads only the `Authorization: Bearer` token, and the `admin(...)` helper is removed, so the routes are registered like any other.
   - `replace-device-model-name` keeps the query form (`?oldName=…&newName=…`) that has been live since step 1.
   - Tests: about 130 test calls moved to `headers: .admin` or `.bearer("wrong")`. `AdminPasswordTests` keeps an explicit list of the 73 admin routes (the 72, plus `content-file`). It checks that each is served, rejects a missing or wrong password, accepts the right one, and gets a 404 on the old URL with the password in the path. The route snapshot is down to 146 routes.
   - **Passwords rotated Nov 28.** The six that MedoHelper uses were changed in the server's `.env` and in MedoHelper's `Secrets.xcconfig`. `ELECTION_PASSWORD` was removed from `.env` instead, because the election routes only matter around elections.
5. **Election routes off.** ✅ Deployed Nov 28 (`7bb58c7`), in the first GitHub release, `v2026.11.28`.
   - All five election routes are commented out in `ElectionController`: `election/live`, plus the admin routes `election/status`, `election/settings` and `GET`/`POST election/channels`. The handlers and the polling service stay in the code for the next election. The analytics routes `election-live-analytics` and `/series` stay on, behind the analytics password.
   - Those admin routes were the only code that read `ELECTION_PASSWORD`. It's a `required(...)` value that is read lazily, so with it missing from `.env`, the first request to one of them, even with no password, hit a `fatalError` and stopped the server. With the routes commented out, nothing reads it.
   - **To bring them back:** set `ELECTION_PASSWORD` in `.env` and restart before uncommenting them, or the crash returns.
   - The route snapshot is down to 141 routes and `AdminPasswordTests` to 69 admin routes.

Each server step deploys alone, not together with any other change.

---

## Phase 6: CI and releases on GitHub Actions ✅

The Linode compiled every deploy itself (`swift build -c release`, 138 s in Phase 1), which took its one CPU and most of its 1 GB away from the API. Now GitHub builds the binary and the server only downloads it. The repo is public, so Actions minutes are free.

Commits: `e44d408` (the workflows and the deploy script), `0b25eb2` (the script stays quiet during startup and refuses root in someone else's checkout), `3c4ba44` (releases carry Swift's backtracer).

### What runs where

- **Tests** (`.github/workflows/tests.yml`): `swift test` on every push to `main`, on pull requests, and before every release. It runs in the `swift:6.4-jammy` container, the Linode's Ubuntu, and caches `.build`. The first run, Nov 28, took 7 min 26 s and was also the first time the tests ran on Linux. They all passed.
- **Releases** (`.github/workflows/release.yml`), when a `v*` tag is pushed:
  1. The tests run.
  2. `swift build -c release --static-swift-stdlib --product Run` builds the binary with the Swift runtime and Foundation inside it, so the server needs no Swift toolchain to run it.
  3. A smoke test unpacks it on a plain `ubuntu:22.04`, and since the end of December 2026 on `ubuntu:24.04` too, with no Swift installed, checks that `ldd` finds every library, and boots it with `routes --env testing`. That environment uses an in-memory database and skips push setup, so it needs no `.env` or keys.
  4. A second smoke test crashes the app on purpose and fails the release unless a backtrace comes out (see *Crash backtraces* below).
  5. It's published as a GitHub Release: `medo-delirio-api-<tag>-linux-x86_64.tar.gz`, holding `Run` and `swift-backtrace-static`, and its `.sha256`.

  For `v2026.11.28` that took about 8.5 min: tests 1 min 47 s (with the cache from `main`), build 6 min, smoke test 23 s, publish 12 s. The archive is 70 MB.
- **Deploy** (`scripts/deploy.sh <tag>`), on the server and pulled from GitHub, so GitHub holds no key to the server:
  1. Saves the binary that's running now as `server-built`, the first time, or whenever the server has compiled one itself since.
  2. Downloads the release, checks its checksum and that the server has every library it links.
  3. Fast-forwards the checkout to the tag, so `Public/` and `Resources/` match. Only forward: on a rollback the checkout stays where it is.
  4. Swaps the binary in at `.build/release/Run` with a rename, and the backtracer in beside it. Then it restarts the service and waits up to a minute for `GET /api/v2/status-check`. Startup runs the migrations, as before.
  5. If the API doesn't answer, it prints the latest logs, puts the previous binary back and restarts again.

  Releases are kept in `~/medo-delirio-api-releases`, the latest 5 plus the live one, the one before it and `server-built`. `current` in that folder names the live release.

**No server changes were needed.** The binary lands where the systemd unit's `ExecStart` already points. The toolchain and `.build` stay on the server, so building there still works as a fallback.

### How to release

```bash
git tag v2026.12.01 && git push origin v2026.12.01
```

When the Release run in the Actions tab finishes, on the Linode, as `raspberryisland`, from `~/medo-delirio-api`:

```bash
./scripts/deploy.sh v2026.12.01
```

- **Run it without `sudo`.** As root, `git fetch` and the copy would leave root-owned files in the checkout, and `sudo` moves `$HOME` to `/root`. The script refuses to run as root unless root owns the checkout, and asks for sudo itself only to restart the service and read its logs. The dev server runs everything as root, so there it runs as root.
- **Tags** are the date. For a second release the same day, add a number with a dot: `v2026.12.01.2`. A hyphen (`-2`) would sort before the plain date, as a pre-release.
- **Never move or reuse a tag.** The workflow can't publish a release whose name exists, and servers that already downloaded that tag keep their copy.

### Rollback

```bash
./scripts/deploy.sh v2026.11.28
```

Any older tag works, and is downloaded again if it was pruned. `./scripts/deploy.sh server-built` goes back to the last binary the server compiled itself.

### Things to know

- **The build image must match the server's Ubuntu, or be older.** The binary still links the system C library (glibc) dynamically. The Linode is Ubuntu 22.04, hence `swift:6.4-jammy`. If the Linode moves to 24.04, the image can move to `noble` then, not before.
- **Libraries the server must have:** `libxml2`, for the FoundationXML that `PodcastFeedParser` uses, and `libcurl4`, if a package uses FoundationNetworking. They stay dynamic. The server has them because the Swift toolchain needs them too, and `deploy.sh` stops before installing if any library is missing.
- **Crash backtraces.** On Linux, Swift prints a stack trace on a crash with a separate helper program, `swift-backtrace`. The runtime looks for it relative to where the runtime itself lives:
  - **Server-built binaries** load the runtime from the toolchain, so they find the toolchain's helper.
  - **Release binaries** carry the runtime inside `Run`, so the runtime looks next to `Run`, in `libexec/swift/linux/` and `bin/`. With nothing there, it turns backtracing off silently: a crash still logs the `Fatal error: …` line with its file and line, but no stack. That was the case for `v2026.11.28` and `v2026.11.28.2`.
  - **The fix (`3c4ba44`):** each release carries `swift-backtrace-static`, a self-contained helper, from the image it was built in, so it matches the runtime inside `Run`. `deploy.sh` installs it as `.build/release/libexec/swift/linux/swift-backtrace`, a place the runtime checks by itself. Backtracing is on by default on Linux, so the systemd unit didn't change. The backtrace goes to stderr, so it lands in the journal.
  - **Rollbacks:** a release without a helper (the two above, or `server-built`) gets the installed one removed, because a helper must match its runtime.
  - **Kept honest by the smoke test:** it starts the app with no environment and calls `unique-users`, whose password lookup hits a `fatalError`, then requires `Fatal error`, `Program crashed` and `crashed:` in the log.
  - **Side effect:** writing the backtrace adds a few seconds before systemd restarts the service after a crash.
  - **To see it on a server**, start a second copy on another port, with an in-memory database and no `.env`, and crash it:

    ```bash
    cd /tmp && (env -i ~/medo-delirio-api/.build/release/Run serve --env testing --port 8099 &) && sleep 3 && curl -s -H 'Authorization: Bearer x' localhost:8099/api/v4/unique-users; sleep 3
    ```

### Deploy checklist

- [x] Tests pass on GitHub Actions (Nov 28).
- [x] `v2026.11.28` released (Nov 28). It includes `7bb58c7`, the election routes turned off.
- [x] Deployed to the dev server (Nov 28).
- [x] Deployed to production with `deploy.sh` (Nov 28).
- [x] Crash backtraces investigated and fixed in code (`3c4ba44`).
- [x] Crash backtraces confirmed on Linux (Nov 29): the `v2026.11.29` smoke test printed the full stack of its deliberate crash, with file and line, from `ReleaseConfigs.required` up to `getUniqueUsersHandlerV4`.
- [x] `v2026.11.29` deployed to production (Nov 29), the first release with the backtracer.

---

## Phase 7: Small cleanups ✅

What was left after Phase 6, done Nov 29 and deployed Dec 4 in `v2026.12.03`. The route snapshot is down to 140 routes, `AdminPasswordTests` covers 69 admin routes, and the suite has 364 tests.

- **`version` file removed** (`759d57f`). Added in June 2022, never read by the API, its scripts or the apps.
- **`POST /api/v1/send-push-notification` removed** (`ba215a8`), with its `PushNotification` model and tests. Nothing called it: MedoHelper sends pushes through `push-broadcasts`.
- **Retro 2025 statistics removed** (`eb53ebe`): the 11 commented-out routes, their 16 handlers, 7 response models and `Retro2025StatsTests`, 732 lines. Retro 2026 has its own analytics route, and its comparison with 2025 reads usage events directly, so it's untouched. Git history keeps the rest.
  - In MedoHelper (`22e9351`): the unused `Retro2025Section` view and its rows, its models, `fetchRetro2025Dashboard` and the `Analytics.retro2025` field. Nothing showed or called them. MedoHelper's `Analytics` struct itself is unused too, and was left alone.
- **Every wrong admin password gets 403** (`0d236ea`). Push broadcasts and `rss-status` answered 401, every other admin route 403. `AdminPasswordTests` now requires 403 from all 69 routes, for a missing password, `Bearer wrong`, an empty bearer and Basic auth.
  - MedoHelper's push broadcast screen showed "wrong password" only on 401. Since `ecd73d4` it accepts both; a build older than that shows a generic "server error 403" instead.
- **Admin passwords compared in constant time** (`9e8da6e`). All 63 checks call `req.hasAdminPassword(_:)` (`Sources/App/AdminPassword.swift`), which compares the SHA-256 digests of the token and the password. swift-crypto compares digests in constant time (BoringSSL's `CRYPTO_memcmp` on Linux). A plain `==` stops at the first character that differs, so how fast a wrong guess was rejected hinted at how much of it was right. A test checks that near misses still fail: one character short, one extra, a different case.
  - The real-world risk was low: network jitter dwarfs the difference. It was cheap, though.
- **Vapor 4.122.4**, with the other package updates (`2e93890`, Nov 28, first released in `v2026.11.28.2`). 4.122.4 only changes how a request body is read as an async stream, which the API doesn't use.

### Still open, all optional

- **No rate limit on wrong passwords.** Nothing slows down someone guessing an admin password, whether by brute force or by timing. A limit in nginx or in the app would matter more than the constant-time check did.
