# Archiving and notarizing Inkfall

Use [Package.swift](../Package.swift) for development. Open
[Inkfall.xcodeproj](../Xcode/Inkfall.xcodeproj) for Xcode Cloud and
Developer ID archives. Both builds use the same SwiftPM menu module and
[helper packaging script](../Xcode/embed-helpers.sh).

## Xcode Cloud

Apple [requires an app project for a Swift package](https://developer.apple.com/documentation/xcode/building-swift-packages-or-swift-playground-app-projects-with-xcode-cloud).
Select the shared **Inkfall** scheme in the native project. The bundle ID
is `com.ericlewis.inkfall`. The app uses automatic signing. The Swift
package, native project and [app metadata](../menu/Info.plist) target
macOS 26.0 on Apple silicon, matching the v0.2.1 download.

In Xcode’s Report navigator, choose **Cloud → Inkfall → Default → main**.
The workflow builds the **Inkfall** scheme for macOS after pushes to
`main`. You can also start a build manually. The
[shared product metadata](../Xcode/Inkfall.xcodeproj/xcshareddata/xcodecloud/manifest.json)
connects the project to Inkfall in App Store Connect.

The [post-clone script](../Xcode/ci_scripts/ci_post_clone.sh) checks Swift
formatting, builds release products, runs the Xcode and SwiftPM tests,
verifies local app signatures and icons, inspects an unsigned archive, and
tests speech using dry runs and simulated providers. In all three app
bundles, it checks the app and five core executables for a single `arm64`
slice and a minimum macOS version matching `LSMinimumSystemVersion`.
Only `InkfallCapture` may link LLDB. The script also checks the Voca files
against the local installation, if present. A failure stops the build.
Look for **Run ci_post_clone.sh script** in the action log.

To reproduce the checks, select full Xcode and use a fresh clone outside
the system temporary directory. A temporary checkout can mask Xcode script
sandbox errors. The script formats files in place and fails on a diff, so
keep local edits in a separate checkout.

```sh
CI_PRIMARY_REPOSITORY_PATH="$PWD" ./Xcode/ci_scripts/ci_post_clone.sh
```

The workflow doesn’t submit to Apple’s notary service or publish a release.

See Apple’s [account and repository requirements](https://developer.apple.com/documentation/xcode/setting-up-your-project-to-use-xcode-cloud)
and [first workflow guide](https://developer.apple.com/documentation/xcode/configuring-your-first-xcode-cloud-workflow).
A clean cloud checkout builds macOS speech and ElevenLabs. Optional Voca
models stay out of Git. Build the downloadable app from a checkout with
the models installed if you want to include them.

### Changing the bundled helpers

Keep **User Script Sandboxing** enabled. The **Embed Inkfall helpers**
phase declares the script and five executables as inputs. During Archive,
`INKFALL_PRODUCTS` points to the actual SwiftPM products because the usual
build directory contains symlinks. Xcode can produce universal SwiftPM
helpers even for an Apple silicon app. The packaging script copies the
`arm64` slice before signing each helper. When adding a helper, model or license,
update [the output list](../Xcode/HelperOutputs.xcfilelist) alongside
[the packaging script](../Xcode/embed-helpers.sh). If you remove Voca from
a checkout, use **Product → Clean Build Folder** before rebuilding to keep
old files out of the app.

## Build a Developer ID archive

Use a Mac with full Xcode selected, a signed-in Apple Developer account
and a valid **Developer ID Application** identity with its private key.
Run from the repository root. If you distribute a fork, use your own team
and bundle identifier.

Set `CFBundleShortVersionString` and increment `CFBundleVersion` in
[menu/Info.plist](../menu/Info.plist) before archiving. Both app targets
read this file. Build from the source you intend to tag. A version change
requires a freshly signed and notarized archive.

For a release with local voices, run [Voca setup](../adapters/voca/README.md#get-started)
before archiving. Both the native project and the package scheme copy the
installed player, its library, models and licenses. Neither downloads models
during a build.

```sh
./adapters/voca/setup.sh
./adapters/voca/test.sh
swift test
./adapters/cloud/test.sh
```

Set `TEAM_ID` to your Apple Developer Team ID. Choose a fresh destination
for each candidate. Keep the archive until you have exported the notarized
app. Xcode records the submission status in the archive.

```sh
version=$(plutil -extract CFBundleShortVersionString raw menu/Info.plist)
build=$(plutil -extract CFBundleVersion raw menu/Info.plist)
minimum=$(plutil -extract LSMinimumSystemVersion raw menu/Info.plist)
out="$HOME/Downloads/Inkfall-v$version-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"
archive="$out/Inkfall.xcarchive"
xcodebuild -project Xcode/Inkfall.xcodeproj -scheme Inkfall \
  -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "$archive" DEVELOPMENT_TEAM="${TEAM_ID:?Set TEAM_ID first}" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" \
  OTHER_CODE_SIGN_FLAGS=--timestamp archive
app="$archive/Products/Applications/Inkfall.app"
codesign --verify --deep --strict "$app"
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
test "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$build"
```

## Submit to Apple

The next command sends the built app to Apple’s [notary service](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
It uses your Xcode account and the [Developer ID export settings](../Xcode/DeveloperID.plist).
It leaves GitHub releases untouched. Keep credentials and certificates off
the command line and out of the repository.

```sh
xcodebuild -exportArchive -archivePath "$archive" \
  -exportOptionsPlist Xcode/DeveloperID.plist -exportPath "$out/submission"
```

An upload confirmation means Apple received the app. When processing
finishes, export the app with the stapled ticket. If Xcode still reports
processing, retry only this export.

```sh
xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$out/accepted"
```

## Check the downloadable ZIP

Package the exported app and verify a fresh extraction. Run these checks
before attaching the ZIP and its checksum to a release.

```sh
cd "$out"
zip="Inkfall-v$version-macOS-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent accepted/Inkfall.app "$zip"
shasum -a 256 "$zip" > "$zip.sha256"
shasum -a 256 -c "$zip.sha256"
ditto -xk "$zip" check
app=check/Inkfall.app
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
test "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$build"
test "$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")" = "$minimum"
for binary in "$app/Contents/MacOS/Inkfall" "$app"/Contents/Helpers/{inkfall,InkfallCapture,InkfallWatchdog,SaySpeaker,ElevenLabsSpeaker}; do
  test "$(lipo -archs "$binary")" = arm64
  test "$(xcrun vtool -show-build "$binary" | awk '$1 == "minos" { print $2 }')" = "$minimum"
done
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=4 "$app"
syspolicy_check distribution "$app"
"$app/Contents/Helpers/inkfall" --list-engines
```

Expect Gatekeeper to report `Notarized Developer ID`. Check that the
intended engines appear and run the [offline compatibility check](capture.md#check-a-build-without-attaching)
with the bundled CLI. Notarization does not establish that live attachment,
speech or interruption works on another Mac.
