#!/bin/sh
# stamp-build-date.sh
# Aggressive Sitting
#
# Copies the checked-in Info.plist into DERIVED_FILE_DIR and writes the
# UTC calendar date of this build into that copy. Xcode then uses the
# generated plist as INFOPLIST_FILE. The checked-in file is not edited,
# so a build does not dirty the git working tree.
#
# The date has no time of day. That keeps two builds on the same UTC day
# identical in this field, which helps reproducible builds.
#
# If SOURCE_DATE_EPOCH is set, the date comes from that Unix timestamp.
# Otherwise the script uses the current UTC date. Xcode archives, local
# runs, and CI all execute this same script.

set -eu

source_plist="${SRCROOT}/AggressiveSitting/Info.plist"
generated_plist="${DERIVED_FILE_DIR}/AggressiveSitting-Info.plist"
if [ ! -f "$source_plist" ]; then
    echo "error: source Info.plist not found at ${source_plist}" >&2
    exit 1
fi

if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    # Reject a non-integer so a bad override cannot stamp a nonsense date.
    case "$SOURCE_DATE_EPOCH" in
        ''|*[!0-9]*)
            echo "error: SOURCE_DATE_EPOCH must be a Unix timestamp in seconds" >&2
            exit 1
            ;;
    esac
    # macOS `date -r` reads a Unix timestamp. `-u` formats it in UTC.
    build_date="$(date -u -r "$SOURCE_DATE_EPOCH" +%Y-%m-%d)"
else
    build_date="$(date -u +%Y-%m-%d)"
fi

mkdir -p "$DERIVED_FILE_DIR"
cp "$source_plist" "$generated_plist"

# PlistBuddy edits the generated plist. Delete first so a rebuild
# replaces the placeholder instead of failing because the key exists.
/usr/libexec/PlistBuddy -c "Delete :ASBuildDate" "$generated_plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :ASBuildDate string ${build_date}" "$generated_plist"

echo "Stamped ASBuildDate ${build_date}"
