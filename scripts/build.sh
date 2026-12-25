#!/bin/zsh
# Builds dist/Tappy.app. With --install it also copies it to /Applications.
set -euo pipefail
cd "${0:A:h}/.."
# Say what is missing before spending minutes on a build.
[[ "$(uname -m)" == arm64 ]] || { echo "Tappy needs a Mac with Apple silicon."; exit 1; }
(( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || { echo "Tappy needs macOS 26 or later."; exit 1; }
xcrun --find actool > /dev/null 2>&1 || { echo "Tappy needs Xcode, not only the Command Line Tools. Install it from the App Store, open it once, then run: sudo xcode-select -s /Applications/Xcode.app"; exit 1; }
command -v uv > /dev/null || { echo "Tappy needs uv, which sets up the model engine. Install it with: brew install uv"; exit 1; }
swift build -c release
app=dist/Tappy.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Tappy "$app/Contents/MacOS/Tappy"
cp Resources/*.(md|json|py|txt|png) "$app/Contents/Resources/"
# uv sets up the model engine on a Mac that doesn't have it yet.
cp "$(command -v uv)" "$app/Contents/Resources/uv"
# Every file the code names has to be in there, or that part of Tappy runs
# without its instructions and nobody is told.
for file in $(grep -hoE '"[A-Za-z0-9_-]+\.(md|json|py|txt|png)"' Sources/Tappy/*.swift | tr -d '"' | sort -u) actions.json; do
  [[ -s "Resources/$file" && ! -s "$app/Contents/Resources/$file" ]] && { echo "error: $file is missing from the app"; exit 1; }
  grep -qE "(Resources\.(text|url)|short)\(\"$file\"" Sources/Tappy/*.swift && [[ ! -s "$app/Contents/Resources/$file" ]] && { echo "error: $file is named in the code but doesn't exist"; exit 1; }
done
# Apple's layered icon, so macOS keeps it blue with dark icons switched on too.
xcrun actool Resources/Tappy.icon --compile "$app/Contents/Resources" --app-icon Tappy --platform macosx --minimum-deployment-target 26.0 --output-partial-info-plist "$(mktemp)" --errors > /dev/null
# A new number each time, or macOS keeps showing the icon it saw first.
build=$(date +%Y%m%d%H%M)
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Tappy</string>
<key>CFBundleDisplayName</key><string>Tappy</string>
<key>CFBundleIdentifier</key><string>ai.alpha.tappy</string>
<key>CFBundleExecutable</key><string>Tappy</string>
<key>CFBundleIconFile</key><string>Tappy</string>
<key>CFBundleIconName</key><string>Tappy</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>$build</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>© 2026 Alpha AI</string>
<key>NSMicrophoneUsageDescription</key><string>Tappy listens for “Hey Tappy” and when you press its shortcut. Your voice becomes text on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Tappy turns your voice into text on this Mac.</string>
<key>NSContactsUsageDescription</key><string>Tappy looks up the people you name when you email or message them.</string>
</dict></plist>
P
# One steady signature keeps the permissions you granted after a rebuild.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$app/Contents/Resources/uv"
codesign --force --sign "${identity:--}" "$app"
codesign --verify --strict "$app" && echo "Built $app"
[[ -n "$identity" ]] || echo "Note: no Apple Development certificate was found, so macOS will ask for Tappy's permissions again after each rebuild. README.md says how to avoid that."
if [[ "${1:-}" == --install ]]; then
  # ditto adds to what is there, so files that are gone from the build go first.
  rm -rf /Applications/Tappy.app
  ditto "$app" /Applications/Tappy.app
  register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$register" -u "$PWD/$app" || true
  "$register" -f /Applications/Tappy.app
  touch /Applications/Tappy.app
  echo "Installed /Applications/Tappy.app"
fi
