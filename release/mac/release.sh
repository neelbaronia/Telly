#!/bin/bash
# Use Xcode's signed-in Apple account and its automatic signing service.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

fail() { printf '%s\n' "$*" >&2; exit 1; }

mode=${1:-}
root=$(cd "$(dirname "$0")/../.." && pwd -P)
project="$root/ios/Telly.xcodeproj"
if [[ $mode == guide && $# -eq 1 ]]; then
    [[ $(uname -s) == Darwin && -t 0 ]] || fail "Run the guide in Terminal on a Mac with Xcode installed."
    project_id=$(xcodebuild -project "$project" -scheme Telly -configuration Release \
        -destination 'generic/platform=iOS' -showBuildSettings |
        awk '$1 == "PRODUCT_BUNDLE_IDENTIFIER" && !seen++ {print $3}')
    [[ -n $project_id ]] || fail "Check the Telly target's bundle identifier in Xcode."
    printf '%s\n' 'Use the Apple account signed in to Xcode. Find the Team ID under Membership details at https://developer.apple.com/account/' \
        'Xcode may register the bundle ID and manage signing with Apple. This guide asks before uploading.'
    read -r -p 'Apple Developer Team ID (10 characters): ' chosen_team
    read -r -p 'Build number [2]: ' chosen_build
    read -r -p "Bundle ID [$project_id]: " chosen_id
    set -- guide "$chosen_team" "${chosen_build:-2}" "${chosen_id:-$project_id}"
elif [[ $mode != validate && $mode != upload ]] || [[ $# -ne 3 && $# -ne 4 ]]; then
    fail "Usage: $0 guide  or  $0 validate|upload TEAM_ID BUILD_NUMBER [BUNDLE_ID]"
fi
team=$2
build=$3
[[ $team =~ ^[A-Z0-9]{10}$ ]] || fail "Enter the 10-character Apple Developer Team ID."
[[ $build =~ ^[1-9][0-9]*$ ]] || fail "Supply a new positive integer build number."
settings=(CODE_SIGN_STYLE=Automatic "DEVELOPMENT_TEAM=$team" "CURRENT_PROJECT_VERSION=$build")
if [[ $# -eq 4 ]]; then
    [[ $4 =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || fail "Enter an explicit reverse-domain bundle ID."
    settings+=("PRODUCT_BUNDLE_IDENTIFIER=$4")
fi

[[ $(uname -s) == Darwin ]] || fail "Run on a Mac with Xcode installed."
xcodebuild -version
[[ -s $root/ios/Remote/remote.html ]] || fail "The packaged remote.html resource is missing."
base="$HOME/Library/Developer/Xcode/Telly"
mkdir -p "$base"
work=$(mktemp -d "$base/build-$build.XXXXXX")
archive="$work/Telly.xcarchive"
printf 'Release files: %s\n' "$work"
cd "$work"

xcodebuild -project "$project" -scheme Telly \
    -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$archive" -allowProvisioningUpdates "${settings[@]}" archive || {
    if [[ $mode == guide ]]; then
        printf 'For an App ID error, check team %s at https://developer.apple.com/account/resources/identifiers/list and register the explicit ID %s if needed.\n' "$team" "$4" >&2
    fi
    fail "Archive failed. Check the Xcode error above."
}

export_archive() {
    local destination=$1
    local options="$work/$destination.plist"
    plutil -create xml1 "$options"
    plutil -insert method -string app-store-connect "$options"
    plutil -insert destination -string "$destination" "$options"
    plutil -insert signingStyle -string automatic "$options"
    plutil -insert teamID -string "$team" "$options"
    plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"
    xcodebuild -exportArchive -archivePath "$archive" -allowProvisioningUpdates \
        -exportOptionsPlist "$options" -exportPath "$work/$destination"
}

# Verify the distribution-signed payload before requesting any upload.
export_archive export
ditto -x -k "$work/export/Telly.ipa" "$work/verify"
app="$work/verify/Payload/Telly.app"
codesign --verify --strict --deep "$app"
signature=$(codesign -dv --verbose=4 "$app" 2>&1)
grep -Fxq "TeamIdentifier=$team" <<< "$signature" || fail "The signing team does not match."
bundle=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
[[ -n $bundle && $bundle == "${4:-$bundle}" ]] || fail "Unexpected bundle identifier."
[[ $(plutil -extract CFBundleVersion raw "$app/Info.plist") == "$build" ]] || fail "Unexpected build number."
[[ -s $app/remote.html ]] || fail "Missing remote interface in the exported app."
[[ -s $app/ThirdPartyNotices.txt && -s $app/PrivacyInfo.xcprivacy ]] || fail "Missing notices or privacy manifest."
printf 'Local verification passed for %s, build %s.\n' "$bundle" "$build"
if [[ $mode == guide ]]; then
    version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
    cat <<GUIDE

Open https://appstoreconnect.apple.com/apps for team $team.
For Telly updates, verify the bundle ID on the existing record (6849915763).
Only choose + → New App for a separate app with a unique name and SKU.

    Platform       iOS
    Language       English (U.S.)
    Bundle ID      $bundle
    SKU            TELLY-IOS-001 (if unused)

Save the record before continuing. This archive contains version $version, build $build.
GUIDE
    if read -r -p 'Type UPLOAD to send this archive to Apple, or press Return to skip: ' answer && [[ $answer == UPLOAD ]]; then
        mode=upload
    else
        printf 'Upload skipped. Archive saved at %s\n' "$archive"
    fi
fi
if [[ $mode == upload ]]; then
    export_archive upload
    printf 'Xcode reported a successful upload. Check processing in App Store Connect.\n'
fi
