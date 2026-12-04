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

To build and run this project, you'll need:

- A Mac running macOS 13.5 Ventura or later;
- Xcode 15.2 or later;
- admin privileges on the Mac's user account to run and bind the server to the 8080 port.

That's it.

## Curious about how this runs?

This is an API built for the [Medo e Delírio iOS app](https://github.com/rafaelclaycon/MedoDelirioBrasilia) written in 100% Swift that relies on the [Vapor framework](https://vapor.codes) to work. It runs on a Linux VM (Ubuntu to be specific) that costs me just 5 Dollars a month and serves an average of 5,000 unique monthly users, sync system and all. I think that's pretty neat.

## Releasing

GitHub Actions runs the tests on every push to `main` and on pull requests. Releases are built there too, so the server never compiles anything.

**1. Tag the release.** Tags are the date. For a second release on the same day, add a number with a dot: `v2026.12.01.2`. A hyphen would sort before the plain date.

```bash
git tag v2026.12.01 && git push origin v2026.12.01
```

The Release workflow runs the tests, builds the server binary for Ubuntu 22.04, crashes it on purpose to check that it prints a backtrace, and publishes it as a GitHub Release. Follow it in the Actions tab, or with `gh run watch`. If any step fails, nothing is published, and GitHub emails you (on by default, under Actions in your notification settings).

Never move or reuse a tag. The workflow can't publish a release whose name already exists, and servers that already downloaded that tag keep their copy.

**2. Deploy it.** On the server, from the checkout, as the user that owns it, without `sudo`:

```bash
./scripts/deploy.sh v2026.12.01
```

The script downloads the release and checks its checksum. It fast-forwards the checkout to the tag, swaps in the binary and restarts the service. If the API doesn't answer within a minute, it shows the latest logs and puts the previous binary back. It asks for `sudo` itself, only to restart the service and read its logs. Deploy to the dev server first, then to production.

**To roll back**, deploy an older tag the same way. `./scripts/deploy.sh server-built` goes back to the last binary the server compiled itself.

[Phase 6 of the modernization plan](docs/vapor-modernization-plan.md#phase-6-ci-and-releases-on-github-actions-) explains how all of this works.

## 🚧 Work in Progress 🚧

This project does not use random access tokens. This is a small project coded by just me (a mostly front-end person) and no personal life-threatening information is sent back and forth. Since February 2026, nginx is used as a reverse proxy to handle HTTPS.

That said, if you want to help make this better, you're more than welcome to do so by opening a pull request (let's see some code!).

## About this repo

Rafael C. Schmitt – [@mitt_rafael@toot.wales](https://toot.wales/@mitt_rafael)

Distributed under the MIT license. See ``LICENSE`` for more information.
