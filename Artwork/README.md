# Artwork

`title-art.png` is the owner-supplied 1024×1024 title image.

The app uses it as:

- the App Store / home-screen icon (`AggressiveSitting/Assets.xcassets/AppIcon.appiconset`)
- the title image at the top of the feed list
- fallback player artwork when an episode has no artwork of its own
- the launch-screen image (`AggressiveSitting/Assets.xcassets/LaunchArt.imageset`)

The copies in the asset catalog are derived from this file. The launch
image is scaled to 220 points and its edges fade out so the square does
not sit in a visible box on `LaunchBackground`.
