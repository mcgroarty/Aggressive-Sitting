# Aggressive Sitting — design requirements

This file is the source of truth for product requirements and design decisions.
Read it before changing the project. When a requirement or design decision
changes, update this file in the same change.

The app is **planned and not yet implemented**. Implementation details that are
still open are listed at the end; they are not extra requirements.

## Purpose

Aggressive Sitting is a personal-use iPhone meditation app for the owner’s own device. Distribution and sale are out of scope.

The owner will sign the app with an Apple developer account and install it on
their own iPhone.

Podcast episodes are the meditation content. Listening is recorded as mindful
minutes in Apple Health.

## Platform and technology

- Target: iPhone.
- Language and UI: native Swift with SwiftUI.
- Prefer Apple’s built-in frameworks over third-party libraries.
- Playback is streaming only. Offline downloads are not required.
- Live sync between multiple devices is not required.

## Navigation and screens

### Feed list

Feeds are the top-level menu.

The owner-supplied title image belongs at the top of this list once artwork is
added.

### Episode list

Tapping a feed shows only that feed’s episodes.

Each row shows:

- title
- length
- date, with no time of day
- played status

Episodes are ordered newest first.

### Player

The player provides standard media controls for one episode:

- play and pause
- scrubbing forward and backward within that episode

Playback stops at the end of the episode. It never continues to another episode
the way a playlist would.

If the episode has no artwork, the player uses the owner-supplied title image as
fallback artwork once that image is in the repository.

## Feeds

The user can add and remove feeds in the app.

A feed is a standard podcast RSS feed. The app may subscribe to one or more
feeds.

### Optional credentials

A feed may optionally have a username and password.

If credentials are present:

- Store them in the iOS Keychain as iCloud Keychain items so they can transfer
  to a new iPhone. iCloud Keychain synchronization is separate from iCloud
  device backup and works only when iCloud Keychain is enabled (see Persistence
  and device transfer).
- Send them only over HTTPS.
- Send them only to the exact host of the feed URL.
- Use them for every asset fetched from that same host, including artwork and
  episode audio, not only the RSS document.

Assets on any other host load without those credentials.

### Removing a feed

Removing a feed deletes all local data associated with that feed, including its
stored credentials.

Removal does **not** delete mindful minutes already credited to Apple Health.

Re-adding the same feed starts fresh. Listening again after a re-add may credit
minutes again. That outcome is accepted.

## Playback

- Stream episodes; do not require offline copies.
- Keep playback and seeking inside the current episode.
- Stop at the end of the episode. Do not auto-advance.
- Support background playback.
- Support lock screen (and equivalent system now-playing) controls, with the
  same single-episode behavior as in-app controls.

### Resume

Each episode resumes at the position where the user left off.

Opening an already played episode starts it from the beginning.

## Mindful minutes and Apple Health

Register mindful minutes with Apple Health using HealthKit mindful sessions.

Credit is based on intent to listen, not on uninterrupted playback:

- When playback **reaches or passes 50%** of an episode, credit the **full
  episode length** to Apple Health and mark the episode as played.
- Pausing has no effect on this rule.
- Skipping has no effect on this rule, except that skipping **directly past
  50%** also counts as a listen.
- Credit uses the episode length, not the amount of time actually played.

### Replays

Replays do not count. An already played episode earns no additional mindful
minutes.

### Marking an episode unplayed

The user can mark an episode as unplayed.

Doing so:

- Withdraws and deletes that episode’s associated mindful minutes from Apple
  Health.
- Clears the played status so a later listen can count again.

Track the association between each episode and its Health entry so withdrawal
targets the correct record.

If the currently playing episode is marked unplayed, stop playback and reset
that episode to the beginning.

## Persistence and device transfer

All persistent app state must transfer successfully to a new iPhone.

Application Support data and feed credentials use different transfer paths:

- Store persistent app state other than credentials in Application Support, and
  include that state in iCloud device backups.
- Only recreatable caches, such as artwork, may be excluded from backup.
- Store feed credentials in the Keychain as iCloud Keychain items. Those items
  transfer through iCloud Keychain synchronization, which is independent of
  device backup and requires iCloud Keychain to be enabled. Device backup alone
  is not the credential transfer path.
- Link each Health entry with an app-generated identifier stored both locally
  and in the Health entry metadata, so withdrawal still works after transfer.
- Keep a stable bundle identifier and signing team.

Do not commit the bundle identifier, signing team, or other signing material to
this public repository. Keep those values stable on the owner’s machines.

## Artwork

The owner supplied artwork that may be committed to this repository, including
derivatives.

Use it as:

- the app icon
- a title image in the app

Suggested placement:

- at the top of the feed list
- as fallback artwork in the player when an episode has no artwork

The artwork files will be added when implementation starts.

## User interface

Build the app first, then iterate on the UI. Visual polish is not a gate for
the first working version.

## Code comments and learning

The owner is an experienced C/C++ developer who has not used Swift before.

Code must be very well commented so the owner can learn from it. Include brief
explanations of anything beyond language basics, such as Swift-specific features
and Apple frameworks. Compare with C++ where that helps.

`README.md` should also explain how the app fits together.

## Tests, builds, and dependencies

- Include automated tests and builds in GitHub Actions.
- Add Dependabot for Swift packages and for GitHub Actions.
- Tests use fictional data only.

## Public repository privacy

This repository is public. It must not reveal anything personal.

Do not commit:

- personal names or other personal information
- real podcast feed URLs
- credentials or secrets
- signing or team identifiers
- local machine paths

Use neutral wording in documentation, comments, tests, fixtures, and commit
messages.

## Out of scope

- App Store distribution or sale
- Offline episode downloads
- Playlist-style continuous playback across episodes
- Live sync between multiple devices
- Third-party frameworks when an Apple framework covers the need

## Open until implementation

These items are intentionally undecided. Record the choice here when it is
made:

- Exact bundle identifier (chosen at first signing, then kept stable)
- Layout, typography, and other visual details beyond the navigation and
  artwork placement above
- How the user enters a feed URL and optional credentials
- Empty, loading, and error states
- Feed refresh behavior
- Handling of episodes that lack a duration, date, or title
- Which calendar and time zone are used for the date shown on an episode
- Health permission prompt timing
- Minimum iOS version
