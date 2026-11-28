#!/bin/zsh
# Builds "Market Leads.app" into ~/Applications. Rerun after changing the app or moving node/the repo.
set -e
cd "${0:A:h}"
swift build -c release
APP=~/Applications/"Market Leads.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MarketLeads "$APP/Contents/MacOS/"
# Rendered from the roundup logo by make-icon.swift.
cp AppIcon.icns "$APP/Contents/Resources/"
# Apps launched from Finder don't get the shell's PATH, so the node path is baked in.
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>MarketLeads</string>
  <key>CFBundleIdentifier</key><string>local.market-leads</string>
  <key>CFBundleName</key><string>Market Leads</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>RepoPath</key><string>${PWD:h}</string>
  <key>NodePath</key><string>$(command -v node)</string>
</dict></plist>
PLIST
codesign --force -s - "$APP"
echo "Built $APP"
