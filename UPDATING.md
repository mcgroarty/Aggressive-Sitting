# Updating Aggressive Sitting on an iPhone

This guide is for putting Aggressive Sitting on one personal iPhone through
TestFlight internal testing. The app is for personal use. It is not published
on the App Store, and this guide does not cover external testers or an App
Store release.

TestFlight needs a paid Apple Developer Program membership. A free personal
team can install from Xcode, but it cannot upload builds to TestFlight. See
[Distributing your app for beta testing and releases](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases).

Keep Apple account emails, team identifiers, and signing material out of this
public repository. The steps below use only the committed bundle identifier.

Apple’s screens change. If a button label differs, follow the linked Apple
page for the current wording.

## First-time setup

Do these steps in order the first time.

### 1. Create the App Store Connect app record

An app record is the App Store Connect entry that later uploads attach to.
Creating the record does not publish the app. After you create it, the status
is Prepare for Submission. See
[Add a new app](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/).

The Account Holder must already have accepted the latest agreement in the
Business section. Creating an app requires the Account Holder, Admin, or App
Manager role.

1. Open [App Store Connect](https://appstoreconnect.apple.com/) and sign in
   with the Apple developer account.
2. Open **Apps**.
3. Click the add button (**+**) at the top left.
4. Choose **New App**.
5. Select the **iOS** platform.
6. Enter a name. **Aggressive Sitting** is fine if that store name is
   available. The name must be 2 to 30 characters.
7. Choose a primary language.
8. Choose the bundle ID `me.mcgroarty.aggressive-sitting`.
9. Enter a SKU, an internal label customers never see. `aggressive-sitting`
   is a valid SKU. A SKU can use letters, numbers, hyphens, periods, and
   underscores, and it cannot start with a hyphen, period, or underscore.
   The SKU cannot be changed later.
10. Under **User Access**, choose **Full Access**.
11. Click **Create**.

If the store name is already taken, use a variant. The name on the iPhone
Home Screen comes from the app’s bundle display name, currently
`Aggressive Sitting`, and does not change when the App Store Connect name
changes. See
[CFBundleDisplayName](https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundledisplayname)
and [App information](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information/).

The bundle ID must already be registered for the team, and it must match the
Xcode project. If it is missing from the list, register an explicit App ID
with that bundle identifier and enable HealthKit, or run the app once from
Xcode with automatic signing so Xcode registers it. See
[Register an App ID](https://developer.apple.com/help/account/identifiers/register-an-app-id/).
The bundle ID cannot be changed after the first upload.

### 2. Set the version and build numbers

Two numbers identify a build:

- **Version** is the human-facing release number. Xcode stores it as
  `MARKETING_VERSION`. It is currently `1.0`. The app’s `Info.plist` copies
  it into `CFBundleShortVersionString`.
- **Build** is a counter for uploads of that version. Xcode stores it as
  `CURRENT_PROJECT_VERSION`. It is currently `1`. The app’s `Info.plist`
  copies it into `CFBundleVersion`.

App Store Connect identifies a build by the bundle ID, the version, and the
build string. For another upload of the same version, the build number must
be higher than every build Apple has already accepted for that version.
Check the TestFlight tab for that highest uploaded build. The number in the
project can be lower if an earlier upload was not committed. The first
upload can use build `1`. If an upload fails, the same build number can be
used again. See
[Preparing your app for distribution](https://developer.apple.com/documentation/xcode/preparing-your-app-for-distribution),
[Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/),
and [Build upload statuses](https://developer.apple.com/help/app-store-connect/reference/app-uploads/build-upload-statuses/).

To edit the numbers in Xcode:

1. Open `AggressiveSitting.xcodeproj`.
2. In the project navigator, select the project.
3. Select the **AggressiveSitting** target.
4. Open the **General** tab.
5. In the **Identity** section, edit **Version** and **Build**.

Editing those fields changes `AggressiveSitting.xcodeproj`. Also set the
same values for `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in
`project.yml`, so a later `xcodegen generate` does not restore the old
numbers.

Current App Store Connect uploads of an iOS app must be built with Xcode 26
or later. This project was built with Xcode 27.2. See the supported-version
table in [Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/).

### 3. Archive the app

An archive is the release build Xcode later re-signs and uploads. See
[Creating an archive of your app](https://developer.apple.com/documentation/xcode/creating-an-archive-of-your-app).

1. In Xcode, choose the **AggressiveSitting** scheme.
2. Set the run destination to **Any iOS Device**. Some older Xcode versions
   label that destination **Any iOS Device (arm64)**. Do not archive with a
   simulator selected. A simulator destination produces an archive for that
   simulator’s device type, not an iPhone upload.
3. Confirm **Signing & Capabilities** still uses automatic signing and the
   developer team. The repository does not store a team identifier.
4. Choose **Product › Archive**.

The archive itself is a development-signed build. Distribution signing
happens in the next step. With Xcode 13 or later and the Organizer
distribution workflow, Xcode can cloud-sign the upload and manage the
distribution certificate and App Store provisioning profile. You do not
create those by hand when automatic signing is on. See
[Cloud-managed certificates](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/)
and [Create an App Store Connect provisioning profile](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/).

### 4. Upload with TestFlight Internal Only

The Organizer is a separate Xcode window. Xcode opens it after a successful
archive. You can also open it with **Window › Organizer**, or with
Option-Command-Shift-O (`⌥⌘⇧O`).

1. In the Organizer, open the **Archives** tab.
2. Select the newest Aggressive Sitting archive.
3. Click **Distribute App**.
4. Choose **TestFlight Internal Only**.
5. Finish the remaining prompts and upload.

**TestFlight Internal Only** builds are marked internal. They can be given
only to internal tester groups. They cannot be sent to external testers or
submitted to the App Store. To use a different distribution path later, you
would upload a new build with the **App Store Connect** option. See
[Distributing your app for beta testing and releases](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases)
and [Add internal testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/).

Apple processes the upload before the build appears in App Store Connect.
That often takes several minutes, and Apple sends an email when processing
finishes. See
[Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/).

Internal testing does not wait for TestFlight App Review. That review is for
external testing. See
[App build statuses](https://developer.apple.com/help/app-store-connect/reference/app-uploads/app-build-statuses/).

### 5. Export compliance

This app uses encryption only through Apple’s operating system: HTTPS with
`URLSession` for feeds, artwork, and episode audio, and the iOS Keychain for
optional feed passwords. It does not implement its own encryption.
Apple treats encryption limited to the operating system, including HTTPS
through `URLSession`, as exempt from export documentation in App Store
Connect. See
[Complying with Encryption Export Regulations](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations)
and [Export compliance documentation for encryption](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/).

The app’s `Info.plist` sets `ITSAppUsesNonExemptEncryption` to `NO`. `NO`
means the app uses no encryption, or only exempt encryption. With that key
present, App Store Connect does not ask the export compliance questions on
each upload. See
[ITSAppUsesNonExemptEncryption](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption).

If a build still says **Missing Compliance**, answer the questions in App
Store Connect. HTTPS and the Keychain are encryption, so do not answer as if
the app used none. See
[Provide export compliance information for beta builds](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-export-compliance-information-for-beta-builds/).

1. Open the app, then the **TestFlight** tab.
2. Click **Manage** next to the build.
3. Click **Provide Export Compliance Information**.
4. Answer that the app uses encryption.
5. Answer that the use is exempt because it is limited to encryption in
   Apple’s operating system. The app does not implement proprietary
   encryption, and it does not add a standard encryption library beyond
   Apple’s operating system.
6. Save. Do not upload encryption documentation for this case.

The declaration is the account holder’s responsibility. Apple’s overview is
[Overview of export compliance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/).
Apple also notes that exempt encryption can still involve a year-end
self-classification report to the U.S. government.

If the app later adds proprietary encryption, encryption that the operating
system does not provide, or a third-party crypto library, change
`ITSAppUsesNonExemptEncryption` to `YES` and revisit this section before the
next upload.

### 6. Create an internal testing group and assign the build

Internal testers must be App Store Connect users with access to the app.
One person can add their own account. See
[Add internal testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/).

1. In App Store Connect, open the app and click the **TestFlight** tab.
2. In the sidebar, click the add button (**+**) next to **Internal Testing**.
3. Name the group and click **Create**.
4. Select **Enable automatic distribution** if later uploads should reach
   this group without a manual assignment. If it is off, each new build
   must be added by hand.
5. Open the group and click **Invite Testers**.
6. Select your own App Store Connect account and click **Add**.
7. If automatic distribution is off, click **Add Builds**, choose the new
   build, enter a short **What to Test** note, and click **Add**.

Builds marked internal can be added only to internal groups. After the
build is processed, compliant, and assigned, the invited account receives
an email.

Beta app description and feedback email are required before inviting
external testers. They are not required for this internal-only path. See
[Provide test information](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-test-information/).

### 7. Install the build on the iPhone

1. On the iPhone, install Apple’s **TestFlight** app from the App Store.
2. Open the invitation email, or open TestFlight and find the invitation.
3. Accept the invitation.
4. Tap **Install**.

TestFlight installs do not require Developer Mode. See
[Enabling Developer Mode on a device](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
and [TestFlight overview](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/).

## Subsequent releases

Repeat only these steps:

1. Pull the latest `main`.
2. Set **Build** higher than the highest build already uploaded for that
   version in App Store Connect. Change **Version** only when you want a
   new human-facing release number. A new version may start its build
   number over at `1`. Keep `project.yml` in sync with the Xcode project.
3. Archive with the destination **Any iOS Device**, then **Product › Archive**.
4. In the Organizer, distribute the newest archive with **TestFlight Internal Only**.
5. After processing finishes, answer the export compliance questions only if
   App Store Connect asks, or if the build says **Missing Compliance**.
   The built app declares exempt encryption, so those questions should not
   appear.
6. Confirm the build is assigned to the internal group, or that automatic
   distribution is on and the build appears in that group.
7. On the iPhone, open TestFlight and update Aggressive Sitting.

## Notes

- Each TestFlight build expires after 90 days. Upload a fresh build before
  the current one expires. See
  [TestFlight overview](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/).
  The feed list warns when the installed build is at least 70 days old,
  and the warning turns red at 83 days. The warning uses the build’s UTC
  date and appears for Xcode installs and TestFlight installs alike.
  Uploading and installing a new build records a new date and clears the
  warning.
- An Xcode development install uses a development provisioning profile.
  Apple documents that profile lifetime as typically not more than a year.
  Those installs also require Developer Mode. A free personal team expires
  after 7 days, but TestFlight itself requires the paid developer program.
  See [TN3125: Inside Code Signing: Provisioning Profiles](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)
  and [Developer account overview](https://developer.apple.com/help/account/basics/about-your-developer-account/).
- The Xcode build and the TestFlight build use the same bundle identifier,
  `me.mcgroarty.aggressive-sitting`. Use the same signing team for both.
  iOS identifies an installed app by the team prefix plus the bundle
  identifier. When those match, installing one build replaces the other and
  keeps the app’s data, as long as the old app is not deleted first. If the
  installed app was signed by a different team, such as a free personal
  team, iOS rejects the upgrade. Delete the old app first, then install the
  new build. Deleting the app removes its on-device data. Feed passwords
  stored as iCloud Keychain items can return only when iCloud Keychain is
  enabled. See
  [TN2319: Installation Failure Troubleshooting for iOS](https://developer.apple.com/library/archive/technotes/tn2319/_index.html).
- This guide covers TestFlight internal testing only. It does not cover
  external testers or App Store release.
