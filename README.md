# Aggressive Sitting

Aggressive Sitting is a personal-use iPhone meditation app. Podcast episodes
are the meditation content. Listening is recorded as mindful minutes in Apple
Health.

The first complete version is implemented. Open `AggressiveSitting.xcodeproj`
in Xcode, select a signing team, and install the app on an iPhone.

To put the app on that iPhone through TestFlight internal testing, follow
[UPDATING.md](UPDATING.md). That path is for personal use and does not
publish the app. Current App Store Connect uploads of an iOS app must be
built with Xcode 26 or later.

Product requirements and design decisions live in [DESIGN.md](DESIGN.md).
Coding agents should follow [AGENTS.md](AGENTS.md).

## Status

The repository contains a native SwiftUI iPhone app, unit tests, GitHub
Actions that build the app and run those tests, and Dependabot configuration.

The owner still needs to sign the app with an Apple developer account and
install it on a physical iPhone. Background playback, lock-screen controls,
iCloud Keychain transfer, Health permissions, and device backup should be
checked on that device.

## What the app does

- Subscribe to one or more standard podcast RSS feeds, including optional
  username and password for a feed. Feeds and episode assets must use HTTPS.
- Show feeds as the top-level menu. Opening a feed shows only that feed’s
  episodes, newest first, with title, length, date, and played status.
  When the installed build is at least 70 days old, a short warning under
  the title image says to install a new build before the 90-day expiry.
  At 83 days the warning turns red. Installing a new build resets it.
- Play one episode at a time, with play/pause and scrubbing. Playback stops at
  the end of the episode and does not continue to another episode.
- Show a transcript from the player when the feed provides WebVTT, SubRip,
  or plain text. Timed transcripts highlight the current sentence and can
  seek by tapping a sentence. If cues overlap, the most recently started
  active sentence stays highlighted.
- Keep playing in the background and from the lock screen, still one episode
  at a time.
- Credit the full episode length as mindful minutes in Apple Health once
  playback reaches or passes the halfway point, and mark the episode played.
- Resume an unfinished episode where it was left. Open an already played
  episode from the beginning.
- Let the user mark an episode unplayed, which removes that episode’s Health
  credit so a later listen can count again.
- Stream episodes. Offline downloads are not part of the plan.

## Setup and signing

1. Install Xcode 16 or later. This project was built with Xcode 27.2.
2. Open `AggressiveSitting.xcodeproj`.
3. Select the **AggressiveSitting** target, then **Signing & Capabilities**.
4. Choose your Apple developer team. The repository does not contain a team
   identifier. Automatic signing needs the HealthKit capability on the App ID.
   Do not add HealthKit Background Delivery unless the app later starts using
   observer queries.
5. Connect an iPhone, select it as the run destination, and run the app.
6. On the iPhone, trust the developer if iOS asks, and allow Health access
   when the app first starts playback.

A development install from Xcode needs Developer Mode and lasts only as long
as its development provisioning profile. [UPDATING.md](UPDATING.md) describes
the other personal install path: archive the app, upload it as TestFlight
Internal Only, and install that build from the TestFlight app. Creating the
App Store Connect record and uploading an internal build does not publish
the app. The app `Info.plist` sets `ITSAppUsesNonExemptEncryption` to false
because the only encryption is HTTPS and the Keychain, both provided by iOS.
That declaration lets App Store Connect skip the export-compliance questions
on upload.

The committed bundle identifier is `me.mcgroarty.aggressive-sitting`. The unit
test bundle identifier is `me.mcgroarty.aggressive-sitting.tests`. Keep the app
identifier stable so Health records and Keychain items remain associated with
the same app.

To change the bundle identifier later, edit `PRODUCT_BUNDLE_IDENTIFIER` in
`project.yml` and the matching test identifier, then run `xcodegen generate`.
You can also change the identifiers in Xcode, but regenerating from
`project.yml` will overwrite project-file edits.

If you edit `project.yml`, regenerate the Xcode project with
[XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
xcodegen generate
```

The owner can also keep using the committed `.xcodeproj` without installing
XcodeGen.

### Capabilities used on device

- HealthKit, for mindful sessions. The entitlements file claims
  `com.apple.developer.healthkit` and omits HealthKit background delivery,
  which the app does not use.
- Background Modes: Audio, for lock-screen and background playback
- Keychain / iCloud Keychain, for optional feed credentials

iCloud Keychain must be enabled for credentials to transfer to a new iPhone.
Device backup alone does not transfer those credentials. Application Support
state, including played status and resume positions, is included in iCloud
device backup.

## How the app fits together

The app is native Swift with SwiftUI and Apple frameworks only.

1. **Feed list** — the home screen. The title image sits at the top. The user
   adds or removes RSS feeds here. The launch screen shows the same title
   image on a matching background while the app starts. A build-age warning
   can appear under that image. The build stamps `ASBuildDate` into the
   generated `Info.plist` as a UTC date, without editing the checked-in
   plist. `SOURCE_DATE_EPOCH` overrides the date for a reproducible build.
2. **Episode list** — one feed at a time, loaded from that feed’s RSS.
3. **Player** — streams the selected episode and exposes transport controls in
   the app, in the background, and on the lock screen. When the feed lists a
   supported transcript, a Transcript button opens the script. Timed cues
   follow the player position. When cues overlap, the most recently started
   active cue is highlighted.
4. **Local state** — feeds, episode played status, resume positions, and
   transcript links stored as JSON in Application Support so they are
   included in iCloud device backups. Transcript text is fetched on demand
   and is not saved as an offline download.
5. **Keychain** — optional feed credentials, stored as iCloud Keychain items
   and sent only over HTTPS to the exact host of that feed. Artwork is loaded
   through the credential-aware client; credentialed same-host audio uses a
   supported AVFoundation resource loader backed by URLSession. It streams
   byte ranges for seeking and rechecks HTTPS and exact-host credential
   policy on every redirect.
6. **Apple Health** — a mindful session written when an episode counts as
   listened, linked to local state by an app-generated identifier so the
   credit can be withdrawn later, including after a restore to a new iPhone.
   Retries of the same award reuse that identifier as a HealthKit sync
   identifier so a crash between the Health write and the local commit
   cannot create a second sample.

`AppStore` is the coordinator the screens observe. `PlaybackController` owns
the single `AVPlayer`. `ListenCreditPolicy` and `CredentialPolicy` hold the
rules that unit tests can check without the network or HealthKit.

Artwork lives in `Artwork/title-art.png` and is used as the app icon, the feed
list title image, fallback player artwork, and the launch-screen image.
The launch screen is configured with Info.plist `UILaunchScreen` keys, not a
storyboard. `LaunchArt` is a 220-point derivative of the title image, and
`LaunchBackground` matches the artwork’s edges. The feed list uses that same
background so the first screen matches the launch screen.

## Tests and continuous integration

Unit tests use fictional feeds, hosts, and credentials only.

In Xcode, choose the **AggressiveSitting** scheme and run tests.

From the command line, pick an available iPhone simulator and run:

```sh
xcodebuild test \
  -project AggressiveSitting.xcodeproj \
  -scheme AggressiveSitting \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

GitHub Actions builds the app for a generic iOS device and runs the unit tests
on an iPhone simulator. The workflow runs on pull requests and on pushes to
`main`, cancels superseded runs, uses a read-only `GITHUB_TOKEN`, and skips
simulator diagnostic collection so a finished test run does not wait on
`simctl diagnose`. Dependabot watches GitHub Actions and Swift package
manifests.

If Application Support cannot be opened, the app reports the failure and does
not write listening state to temporary storage.

Playback failures and Health errors are shown as alerts, including while the
player sheet is open. After a stream failure, Play reloads the episode from
the saved position. If pause or failure happens before a seek finishes, the
requested seek target is kept. A replay after a failed Health credit starts
a new listening session and can try the credit again, including when the
earlier write fails after the replay has already started. The player shows
`0:00` at the start of an episode. Cancelling Add Feed stops an in-flight
add before it is saved.

Credentialed same-host audio uses `AVAssetResourceLoader` and URLSession
rather than AVFoundation's undocumented URL-header option. The loader streams
the byte ranges requested for playback and seeking, rejects non-HTTPS redirects,
and attaches feed credentials only when each request remains on the feed's
exact host. Failed requests, including invalid credentials, stop playback
and can be retried with Play.
Known-length full responses support seeking by discarding their prefix.
Generic or unknown MIME types fall back to a recognized audiovisual file
extension. Metadata requests without a total length and open-ended streams
ending before the known resource end fail rather than reporting misleading
completion.
Only 200 and 206 responses are accepted, identity encoding is requested so
offsets match the delivered bytes, and a length learned by one request is
reused by later ones.
A server that ignores Range is logged as an error, so it is visible if that
fallback is ever worth replacing.
Public audio, empty credentials, and audio initially hosted elsewhere use
the normal `AVURLAsset` path without feed credentials.

### Needs device verification

These checks remain manual; unit tests do not verify device playback:

- [ ] Protected MP3 and M4A playback.
- [ ] Forward/backward seeking and lock-screen scrubbing.
- [ ] Same-host redirects and redirects to a CDN (no feed credentials at the CDN).
- [ ] Wrong password produces a recoverable error; correcting it allows retry.
- [ ] Playback with the screen locked and in the background.
- [ ] Audio interruptions and appropriate resume behavior.
- [ ] Public and off-host audio still play through the normal AVFoundation path.
- [ ] AirPlay, particularly for custom-loader protected audio.

## Privacy

This repository is public. Documentation, tests, and fixtures use fictional
data. Real feed URLs, credentials, signing team identifiers, and personal
details do not belong here. The owner approved committing the bundle
identifier `me.mcgroarty.aggressive-sitting`.

## Documentation map

| File | Role |
| --- | --- |
| [DESIGN.md](DESIGN.md) | Agreed requirements and design decisions |
| [README.md](README.md) | Human overview, setup, usage, and architecture |
| [UPDATING.md](UPDATING.md) | Personal TestFlight install and later updates |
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
