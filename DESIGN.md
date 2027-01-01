# Aggressive Sitting — design requirements

This file is the source of truth for product requirements and design decisions.
Read it before changing the project. When a requirement or design decision
changes, update this file in the same change.

The first complete version of the app is implemented. Decisions that were
open before implementation are recorded at the end.

## Purpose

Aggressive Sitting is a personal-use iPhone meditation app for the owner’s own device. App Store distribution and sale are out of scope.

The owner will sign the app with an Apple developer account and install it on
their own iPhone. Installation may be a development build from Xcode, or a
TestFlight internal-only build as described in [UPDATING.md](UPDATING.md).
TestFlight internal testing does not publish the app.

Podcast episodes are the meditation content. Listening is recorded as mindful
minutes in Apple Health.

## Platform and technology

- Target: iPhone.
- Language and UI: native Swift with SwiftUI.
- Prefer Apple’s built-in frameworks over third-party libraries.
- Playback is streaming only. Offline downloads are not required.
- Live sync between multiple devices is not required.
- Minimum iOS version: iOS 18.0.

## Navigation and screens

### Feed list

Feeds are the top-level menu.

The owner-supplied title image is shown at the top of this list.

Each build records its UTC calendar date, with no time of day, in the
built `Info.plist` key `ASBuildDate`. The checked-in plist is not edited
by the build. When that date is at least 70 days before today’s UTC
date, the feed list shows a short warning under the title image. At 83
days or more, the same warning uses a red background. The warning does
not depend on whether the app was installed from Xcode or TestFlight.
A missing or invalid build date shows no warning. The age is checked
again when the app returns to the foreground. Uploading and installing
a new build records a new date and clears the warning.

While the app launches, the system launch screen shows that same title
image on a background that matches the artwork’s edges.

The list supports pull to refresh, which reloads every subscribed feed.
A plus button opens the add-feed sheet. Swiping a feed deletes it.

### Episode list

Tapping a feed shows only that feed’s episodes.

Each row shows:

- title
- length
- date, with no time of day
- played status

Episodes are ordered newest first. Episodes with no date sort after dated
episodes, then by title.

Opening the list refreshes that feed. Pull to refresh is also available.

### Player

The player provides standard media controls for one episode:

- play and pause
- scrubbing forward and backward within that episode
- 15-second skip backward and forward, clamped to the current episode

Elapsed time at the start of an episode is shown as `0:00`. A missing or
unknown episode length is still shown as “Unknown length”.

Playback stops at the end of the episode. It never continues to another episode
the way a playlist would. Lock-screen next/previous track commands are disabled.

If the episode has no artwork, the player uses the owner-supplied title image as
fallback artwork.

A Now Playing bar on the feed and episode lists reopens the player while an
episode is loaded.

When the current episode lists a supported transcript, the player shows a
Transcript button. A timed transcript highlights the sentence that matches
the player’s position. If several cues overlap, the most recently started
active cue is highlighted, so a sentence stays highlighted while any cue
is active. Highlighting is sentence-level, because the feed’s timings are
one cue per sentence. Word-level highlighting is out of scope.
The transcript scrolls to keep the current sentence visible until the user
scrolls manually. A Follow button resumes that automatic scrolling. Tapping
a sentence seeks to its start through the same seek path as scrubbing, so
the 50% credit rule still applies. A plain-text transcript is scrollable
and selectable, with no highlight. If the episode has no supported
transcript, the player shows no transcript control.

## Feeds

The user can add and remove feeds in the app.

A feed is a standard podcast RSS feed. The app may subscribe to one or more
feeds.

The add-feed sheet asks for an HTTPS URL and optional username and password.
HTTP URLs are rejected. URLs that embed a username or password are rejected so
credentials cannot be saved in Application Support. Duplicate URLs are
rejected. The app fetches the RSS document before saving the feed.

Feed documents, artwork, episode audio, and transcripts must use HTTPS. HTTP,
FTP, file, and other schemes are rejected. The app does not add App Transport
Security exceptions for media.

The app’s `Info.plist` sets `ITSAppUsesNonExemptEncryption` to false. The
only encryption is the operating system’s HTTPS and Keychain support, which
Apple treats as exempt from export documentation. If proprietary encryption,
non-OS encryption, or a third-party crypto library is added later, that key
must become true and the export-compliance notes must be revisited.

### Optional credentials

A feed may optionally have a username and password.

If credentials are present:

- Store them in the iOS Keychain as iCloud Keychain items so they can transfer
  to a new iPhone. iCloud Keychain synchronization is separate from iCloud
  device backup and works only when iCloud Keychain is enabled (see Persistence
  and device transfer).
- Send them only over HTTPS.
- Send them only to the exact host of the feed URL.
- Use them for every asset fetched from that same host, including artwork,
  episode audio, and transcripts, not only the RSS document.

Assets on any other host load without those credentials.

### Removing a feed

Removing a feed deletes all local data associated with that feed, including its
stored credentials and any transcript text cached in memory for that
subscription. A download that finishes after the removal is discarded, and
the loader does not try the next transcript link for that removed feed.

Removal does **not** delete mindful minutes already credited to Apple Health.

Re-adding the same feed starts fresh. Listening again after a re-add may credit
minutes again. That outcome is accepted.

## Playback

- Stream episodes; do not require offline copies.
- Load credentialed same-host episode audio with the supported
  `AVAssetResourceLoader` API and `URLSession`, not undocumented AVFoundation
  HTTP-header options. Public, empty-credential, and off-host audio retain the
  normal `AVURLAsset` path. For resource-loader audio, validate
  every requested URL and redirect as HTTPS, and attach feed credentials only
  when the current request is to the feed's exact host. Reject HTTPS-to-HTTP
  redirects. Stream byte ranges so seeking does not require buffering the
  complete episode before playback.
- For protected audio, advertise emulated seeking when a full response has
  a known length. Supply only recognized audiovisual content types, using the
  file extension when the MIME type is generic or unrecognized. Fail metadata
  requests with unknown resource length and open-ended streams that finish
  before the known resource end; do not report them as successful completion.
  Accept only 200 and 206 responses, request identity encoding so byte
  offsets match delivered audio, remember a resource length learned by an
  earlier request, and fall back to the original URL's extension for the
  content type after a redirect.
  When a server ignores Range and the loader must discard a prefix, it logs an
  error so the owner can tell whether a shared-stream design is ever needed.
- Keep playback and seeking inside the current episode.
- Stop at the end of the episode. Do not auto-advance.
- Support background playback.
- Support lock screen (and equivalent system now-playing) controls, with the
  same single-episode behavior as in-app controls.
- Report a playback failure and stop showing the episode as playing.
  Pressing Play after a failure reloads the stream from the saved position.
  If playback fails or pauses before a seek finishes, keep the requested
  seek target instead of the player's temporary zero or previous playhead.
- Pause and update the transport state when audio is interrupted. Resume
  after the interruption only if the episode was playing beforehand and the
  user did not pause, finish, or fail in the meantime.
- Ignore delayed end and failure callbacks that belong to an earlier
  playback session or a replaced item.

### Resume

Each episode resumes at the position where the user left off.

Opening an already played episode starts it from the beginning.

## Mindful minutes and Apple Health

Register mindful minutes with Apple Health using HealthKit mindful sessions.
The app claims the HealthKit entitlement and does not claim HealthKit
background delivery. Listening is credited from playback, not from HealthKit
observer queries.

Credit is based on intent to listen, not on uninterrupted playback:

- When playback **reaches or passes 50%** of an episode, credit the **full
  episode length** to Apple Health and mark the episode as played.
- Pausing has no effect on this rule.
- Skipping has no effect on this rule, except that skipping **directly past
  50%** also counts as a listen.
- Credit uses the episode length, not the amount of time actually played.

The Health permission prompt appears the first time the user starts playing an
episode. If Health writing fails, the episode stays unplayed so a later listen
can credit after permission is granted. The failure is shown once per
listening session rather than on every playback tick. A genuine replay,
including Play after the episode ends from the player or lock screen, starts
a new playback session and may retry the credit. Ordinary pause and resume
keep the same session and do not retry. A Health write that fails after a
replay has already started belongs to the earlier session and does not
block the new one.

A pending Health identifier is saved before the Health write so a crash
cannot leave an untracked sample. Concurrent playback callbacks credit an
episode only once. The same identifier is written as both
`HKMetadataKeyExternalUUID` and `HKMetadataKeySyncIdentifier`, with a stable
sync version of 1, so a retry of the same award does not create a second
mindful session. Withdrawal still looks the sample up by ExternalUUID.

If the RSS item has no duration, the app uses the duration reported by the
audio stream once it is known. Until a duration is known, the episode cannot
be credited.

The Health sample ends at the credit time and starts a full episode length
earlier, so Health records the episode length rather than wall-clock listening
time.

### Replays

Replays do not count. An already played episode earns no additional mindful
minutes.

### Marking an episode unplayed

The user can mark an episode as unplayed from the episode list or the player.

Doing so:

- Withdraws and deletes that episode’s associated mindful minutes from Apple
  Health.
- Clears the played status so a later listen can count again.

Track the association between each episode and its Health entry so withdrawal
targets the correct record.

If the currently playing episode is marked unplayed, stop playback and reset
that episode to the beginning.

If Health withdrawal fails because of permissions or a query error, the
played state and Health association stay in place. If Health sharing is
authorized and a successful query finds no matching sample, the sample is
treated as genuinely deleted and played state can be cleared, including
after a restore. HealthKit cannot reliably tell a deleted sample from one
that has not synchronized yet. The authorized empty-query rule is kept so
a restored phone can still mark an episode unplayed when the sample is
actually gone.

## Persistence and device transfer

All persistent app state must transfer successfully to a new iPhone.

Application Support data and feed credentials use different transfer paths:

- Store persistent app state other than credentials in Application Support, and
  include that state in iCloud device backups. If Application Support cannot
  be opened, the app does not fall back to temporary storage.
- If `state.json` cannot be read, move it aside instead of overwriting it.
  If that move fails, disable saving.
- Publish a newly added feed only after the snapshot has been saved.
- Only recreatable caches, such as artwork, may be excluded from backup.
- Store feed credentials in the Keychain as iCloud Keychain items. Those items
  transfer through iCloud Keychain synchronization, which is independent of
  device backup and requires iCloud Keychain to be enabled. Device backup alone
  is not the credential transfer path.
- Link each Health entry with an app-generated identifier stored both locally
  and in the Health entry metadata, so withdrawal still works after transfer.
- Keep a stable bundle identifier and signing team.

The app bundle identifier is `me.mcgroarty.aggressive-sitting`. The unit-test
bundle identifier is `me.mcgroarty.aggressive-sitting.tests`. The owner approved
committing these identifiers. Keep them stable.

Do not commit the signing team or other signing material to this public
repository. The owner selects a signing team in Xcode on their own machine.

## Artwork

The owner supplied artwork that is committed to this repository, including
derivatives.

Use it as:

- the app icon
- a title image in the app
- the launch-screen image

Placement:

- at the top of the feed list
- as fallback artwork in the player when an episode has no artwork
- centered on the launch screen

The launch screen uses Info.plist `UILaunchScreen` keys rather than a
storyboard. The launch image is drawn at 220 points, the same size as the
feed-list title image, and its edges fade into a background sampled from
the artwork so the square does not appear as a box. The feed list hides
the default grouped scroll background and uses that same color, so the
handoff from the launch screen does not jump to the system background.
The feed list uses the dark color scheme so its labels stay readable on
that background in both light and dark mode.

The source file is `Artwork/title-art.png`. The asset catalog copies are
derived from that file.

## User interface

The first working version uses a simple SwiftUI layout: system fonts, a grouped
list, and the title image. Visual polish can continue after this version.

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

This repository is public. It must not reveal anything personal beyond the
owner-approved bundle identifier.

Do not commit:

- personal names or other personal information, except the approved bundle
  identifier
- real podcast feed URLs
- credentials or secrets
- signing team identifiers or other signing material
- local machine paths

Use neutral wording in documentation, comments, tests, fixtures, and commit
messages.

## Out of scope

- App Store distribution or sale. TestFlight internal-only testing for the
  owner’s own iPhone is in scope and is documented in `UPDATING.md`.
- Offline episode downloads
- Playlist-style continuous playback across episodes
- Live sync between multiple devices
- Third-party frameworks when an Apple framework covers the need

## Implementation decisions

These items were open before implementation and are now decided:

- Exact bundle identifier: `me.mcgroarty.aggressive-sitting`. Test targets use
  that identifier as a prefix. The owner approved committing this value.
- Layout, typography, and other visual details: system SwiftUI fonts, inset
  grouped lists, title image at the top of the feed list, and a simple player
  with artwork, slider, play/pause, and 15-second skips.
- Launch screen: Info.plist `UILaunchScreen` with the title art and a
  matching edge background. No launch storyboard.
- Build date: a Run Script phase copies the checked-in Info.plist into
  `DERIVED_FILE_DIR` and stamps `ASBuildDate` on that copy. Xcode uses
  the generated plist, so the git working tree stays clean. If
  `SOURCE_DATE_EPOCH` is set, that timestamp supplies the UTC date;
  otherwise the script uses the current UTC date. The warning thresholds
  are 70 days, 83 days, and a 90-day expiry.
- How the user enters a feed URL and optional credentials: an Add Feed sheet
  with an HTTPS URL field, optional username, and optional password.
- Empty, loading, and error states: empty-list copy, a progress indicator while
  adding a feed, inline refresh errors, and alerts for add/refresh/Health
  failures.
- Feed refresh behavior: refresh every feed when the feed list appears, refresh
  one feed when its episode list appears, and support pull to refresh. A failed
  refresh keeps the cached episode list.
- Handling of episodes that lack a duration, date, or title: show
  “Untitled episode”, “Unknown length”, or “Unknown date”. Skip items with no
  HTTPS audio enclosure. Fill in duration from the stream when the feed
  omitted it. Overflowing or out-of-range durations are treated as unknown.
- Transport policy: HTTPS only for feeds and assets. No App Transport
  Security exceptions.
- Transcripts: collect every `podcast:transcript` link and persist the
  links with the episode. Choose format by MIME type, not by `rel`:
  `text/vtt`, then `application/x-subrip`, then `text/plain`. Ignore
  `text/html`, Podcast Index JSON, and other unsupported types. Try every
  candidate in that order, including later links of the same format, and
  fall back to plain text only after timed files fail. Fetch on demand,
  keep a small in-memory cache keyed by the feed’s local ID and the
  transcript URL, and reject files larger than 1 MiB. A rejected download
  is cancelled rather than left running. WebVTT header lines and
  identifier-only blocks do not hide the following cue. Cue text decodes
  `&nbsp;`, `&lrm;`, and `&rlm;` as well as the usual XML entities.
  Highlighting follows sentence-level cue times. When cues overlap,
  highlight the most recently started active cue. Credentialed same-host episode audio uses a
  custom-scheme resource loader backed by URLSession; redirects are checked
  individually and authorization is recalculated for each destination.
  Other episode audio retains the normal AVFoundation path.
- Missing Health sample on withdrawal: keep the association when the result
  is ambiguous because of permissions or errors; clear played state when an
  authorized successful query finds no sample. HealthKit cannot distinguish
  a deleted sample from one that has not synced yet; the empty authorized
  query remains the restore-friendly choice.
- Calendar and time zone for the date shown on an episode: the device’s current
  calendar and time zone. The time of day is never shown.
- Health permission prompt timing: the first time the user starts playing an
  episode.
- Minimum iOS version: iOS 18.0.
