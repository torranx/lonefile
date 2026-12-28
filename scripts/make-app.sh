#!/bin/bash
# Builds build/Lonefile.app. It's signed with the certificate named by SIGN_IDENTITY, or else by "git config lonefile.sign",
# so macOS sees every build as the same app and permissions last. Without either, it's signed for this Mac only.
# Nothing is sent to Apple. A build for other people's Macs also needs a Developer ID certificate and Apple's time stamp.
set -euo pipefail
cd "$(dirname "$0")/.."
xcrun swift build -c release --product LonefileApp ${BUILD_FLAGS:-}
APP="${APP_PATH:-build/Lonefile.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/LonefileApp "$APP/Contents/MacOS/Lonefile"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
WHY="Lonefile looks at file names and dates, and compares likely copies, to find what has no other copy. Your files are never changed, and only copied when you ask."
{
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.lonefile.mac</string>
<key>CFBundleName</key><string>Lonefile</string>
<key>CFBundleExecutable</key><string>Lonefile</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>30</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
PLIST
  for k in DesktopFolder DocumentsFolder DownloadsFolder RemovableVolumes NetworkVolumes FileProviderDomain PhotoLibrary Contacts CalendarsFullAccess RemindersFullAccess AppleMusic; do
    echo "<key>NS${k}UsageDescription</key><string>$WHY</string>"
  done
  echo "</dict></plist>"
} > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --options runtime --timestamp=none --sign "${SIGN_IDENTITY:-$(git config lonefile.sign || echo -)}" "$APP"
echo "Built $APP"
