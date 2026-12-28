# medo-delirio-api

![The Swift language logo shakes hands with the Vapor framework logo and with the Linux tux.](Resources/readme_banner.png)

This is the server counterpart to the [Medo e Delírio iOS/iPadOS/macOS app](https://github.com/rafaelclaycon/MedoDelirioBrasilia).

🌟 Star this repo! ↗️

🐙 [Sponsor me](https://github.com/sponsors/rafaelclaycon) so I can keep making cool stuff!

Prefer to do it in Reais? [Here you go](https://apoia.se/app-medo-delirio-ios).

## Features

1. **Serving New Content:** Seamlessly supports a custom content delivery system built entirely on Apple-native technologies.
2. **Push Notifications:**
- Stores user push notification tokens.
- Sends push notifications to keep users updated.
3. **User Insights (Anonymized)**:
- Collects anonymized device model names and active user data.
- Tracks anonymized content-sharing and play statistics (opt-out available in the app).
- Stores anonymized usage metrics.
4. **Content Sharing Rankings**:
Delivers Top 10 Most Shared Content rankings to the app (all-time and date-specific).
5. **Developer Metrics**: Provides total user base counts for the curious developer.
6. **Feature Flags**: Offers on/off switches for controlling app-side content.

## How to run this project

You'll need Swift 6.2 or later: Xcode 26 or later on a Mac, or the Swift toolchain on Linux. The tests use Swift 6.2's raw identifiers for their names, and releases are built with Swift 6.4.

**To run the tests**, no setup is needed. They use an in-memory database and set their own passwords:

```bash
swift test
```

**To run the server on your machine:**

1. Copy the example configuration:

   ```bash
   cp .env.example .env
   ```

   The placeholder values work for local use, except for the push key. Set the three `*_ENABLED` flags to `false`, so the server doesn't poll the RSS feed or the election results, or send the weekly highlights.

2. Put a real private key in `APNS_PRIVATE_KEY`, or the server won't start. A throwaway key is enough for local work; pushes just won't reach anyone. This prints one on a single line, ready to paste:

   ```bash
   openssl ecparam -genkey -name prime256v1 -noout | openssl pkcs8 -topk8 -nocrypt | awk 'NF {printf "%s\\n", $0}'
   ```

3. Start the server. It listens on `http://127.0.0.1:8080` and uses `db.sqlite` in the project folder, creating it if it isn't there. If that file is a copy of production data, the server runs against it and applies any new migrations to it, so keep a spare copy:

   ```bash
   swift run Run serve
   ```

   To run it from Xcode instead, open `Package.swift`. Then, under Product → Scheme → Edit Scheme → Run → Options, set the working directory to the project folder, so the server finds `.env` and `Public/`.

To point MedoHelper at it, launch MedoHelper with the `-USE_LOCAL_SERVER` argument.

## Web admin

`/admin` is MedoHelper for the browser, served from `Public/admin`: plain HTML, CSS and JavaScript modules, with no build step and no libraries. So far it has the login and the Visão Geral screen.

Its login is off until `ADMIN_WEB_PASSWORD` is set in `.env`. Make it long and random: it counts as every other admin password. Locally, open `http://127.0.0.1:8080/admin`.

## Curious about how this runs? 🐧

On Linux! People tend to think of Swift as a language for Apple devices, but it has run on Linux since Apple open-sourced it in 2015. That's what makes this API possible, and cheap: I get to write the server in the same language as the [app](https://github.com/rafaelclaycon/MedoDelirioBrasilia), and run it on a free operating system, on the smallest machine I could rent.

That machine is a Nanode, Linode's cheapest plan. It costs me just 5 dollars a month and serves an average of 5,000 unique monthly users, sync system and all. I think that's pretty neat.

Behind the scenes:

- **The machine:** 1 CPU core, 1 GB of memory and 25 GB of disk.
- **The system:** Ubuntu 22.04. systemd keeps the API running and nginx sits in front of it, handling HTTPS.
- **The server:** 100% Swift, on the [Vapor framework](https://vapor.codes).
- **The database:** SQLite, so it's a single file and there's no database server to pay for or look after.
- **The builds:** GitHub Actions compiles each release on Linux, with the Swift runtime inside the binary. The Nanode only downloads it, which leaves its one core free for the API.

So thank you, Linus Torvalds and everyone who works on Linux, and everyone who works on Swift for Linux. 💚

## Releasing

GitHub Actions runs the tests on every push to `main` and on pull requests. Releases are built there too, so the server never compiles anything.

**1. Tag the release.** Tags are the date. For a second release on the same day, add a number with a dot: `v2026.12.01.2`. A hyphen would sort before the plain date.

```bash
git tag v2026.12.01 && git push origin v2026.12.01
```

The Release workflow runs the tests, builds the server binary for Ubuntu 22.04, tries it on 22.04 and 24.04, where it also crashes it on purpose to check that it prints a backtrace, and publishes it as a GitHub Release. Follow it in the Actions tab, or with `gh run watch`. If any step fails, nothing is published, and GitHub emails you (on by default, under Actions in your notification settings).

Never move or reuse a tag. The workflow can't publish a release whose name already exists, and servers that already downloaded that tag keep their copy.

**2. Deploy it.** On the server, from the checkout, as the user that owns it, without `sudo`:

```bash
./scripts/deploy.sh v2026.12.01
```

The script downloads the release and checks its checksum. It fast-forwards the checkout to the tag, swaps in the binary and restarts the service. If the API doesn't answer within a minute, it shows the latest logs and puts the previous binary back. It asks for `sudo` itself, only to restart the service and read its logs. Deploy to the dev server first, then to production.

**To roll back**, deploy an older tag the same way. `./scripts/deploy.sh server-built` goes back to the last binary the server compiled itself.

[Phase 6 of the modernization plan](docs/vapor-modernization-plan.md#phase-6-ci-and-releases-on-github-actions-) explains how all of this works.

## Security

This is a small project, coded by just me (a mostly front-end person). It stores no personal information: only anonymous install IDs, device models, push tokens and usage statistics. What people search for in the app stays linked to the install ID for about a day, for the web admin's journeys. After that, only a total per term per day is kept.

Admin routes are protected by a few fixed passwords rather than per-user accounts. The passwords only travel in the `Authorization: Bearer` header, never in URLs, and they're compared in constant time. Since February 2026, nginx sits in front of the API as a reverse proxy and handles HTTPS.

The web admin logs in with one more password, `ADMIN_WEB_PASSWORD`, and from then on sends a cookie that the page's scripts can't read (`HttpOnly`) and that the browser doesn't attach to requests started by other sites (`SameSite=Strict`). A login lasts 30 days, or until the server restarts. After 5 wrong passwords in 15 minutes, the login refuses everyone until those 15 minutes pass. That count is shared by all visitors, so someone can keep the web login locked, but can't guess faster. MedoHelper isn't affected.

If you want to help make this better, you're more than welcome to open a pull request (let's see some code!).

## About this repo

Rafael C. Schmitt – [@mitt_rafael@toot.wales](https://toot.wales/@mitt_rafael)

Distributed under the MIT license. See ``LICENSE`` for more information.
