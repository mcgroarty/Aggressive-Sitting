# Aggressive Sitting

Aggressive Sitting is a personal-use iPhone meditation app. Podcast episodes
are the meditation content. Listening is recorded as mindful minutes in Apple
Health.

The app is **planned and not yet implemented**. This repository currently holds
the design and the instructions that keep that design current.

Product requirements and design decisions live in [DESIGN.md](DESIGN.md).
Coding agents should follow [AGENTS.md](AGENTS.md).

## Status

Nothing in the app has been built yet. There is no Xcode project, no playback,
and no HealthKit integration in this repository.

When implementation starts, this README will describe setup, usage, and the
current architecture.

## What the app will do

- Subscribe to one or more standard podcast RSS feeds, including optional
  username and password for a feed.
- Show feeds as the top-level menu. Opening a feed shows only that feed’s
  episodes, newest first, with title, length, date, and played status.
- Play one episode at a time, with play/pause and scrubbing. Playback stops at
  the end of the episode and does not continue to another episode.
- Keep playing in the background and from the lock screen, still one episode
  at a time.
- Credit the full episode length as mindful minutes in Apple Health once
  playback reaches or passes the halfway point, and mark the episode played.
- Resume an unfinished episode where it was left. Open an already played
  episode from the beginning.
- Let the user mark an episode unplayed, which removes that episode’s Health
  credit so a later listen can count again.
- Stream episodes. Offline downloads are not part of the plan.

The owner will sign the app with an Apple developer account and install it on
their own iPhone. Distribution and sale are out of scope.

## How the planned app fits together

The first version is native Swift with SwiftUI, using Apple’s built-in
frameworks where they cover the need.

Conceptually the pieces are:

1. **Feed list** — the home screen. The user adds or removes RSS feeds here.
2. **Episode list** — one feed at a time, loaded from that feed’s RSS.
3. **Player** — streams the selected episode and exposes standard transport
   controls in the app, in the background, and on the lock screen.
4. **Local state** — feeds, episode played status, and resume positions stored
   in Application Support so they are included in iCloud device backups.
5. **Keychain** — optional feed credentials, stored as iCloud Keychain items so
   they can transfer through iCloud Keychain synchronization, which is separate
   from device backup, and sent only over HTTPS to the exact host of that feed.
6. **Apple Health** — a mindful session written when an episode counts as
   listened, linked to local state by an app-generated identifier so the
   credit can be withdrawn later, including after a restore to a new iPhone.

Artwork supplied for the project will be added when implementation starts. It
will be used as the app icon and as a title image, including as fallback
player artwork when an episode has none.

The UI will be built in a working form first and refined afterward.

## Privacy

This repository is public. Documentation, tests, and fixtures use fictional
data. Real feed URLs, credentials, signing identifiers, and personal details
do not belong here.

## Documentation map

| File | Role |
| --- | --- |
| [DESIGN.md](DESIGN.md) | Agreed requirements and design decisions |
| [README.md](README.md) | Human overview, status, and how the app fits together |
| [AGENTS.md](AGENTS.md) | Instructions for coding agents |
| [CLAUDE.md](CLAUDE.md) | Pointer so Claude Code loads `AGENTS.md` |
| [.cursor/rules/read-design-docs.mdc](.cursor/rules/read-design-docs.mdc) | Always-applied Cursor / Grok Build rule |
| [.github/copilot-instructions.md](.github/copilot-instructions.md) | Pointer for GitHub Copilot |
| [.github/pull_request_template.md](.github/pull_request_template.md) | Pull request checklist for design and docs |

When requirements or design decisions change, update `DESIGN.md` in the same
change. When features, setup, usage, or architecture change, update this
README in the same change.

## License

This project is licensed under the GNU General Public License v3.0. See
[LICENSE](LICENSE).
