#!/bin/bash
set -eu
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
device=$(xcrun simctl list devices available -j | python3 -c 'import sys,json; a=[d for runtime,ds in json.load(sys.stdin)["devices"].items() if "iOS" in runtime for d in ds if d["name"].startswith("iPhone")]; print(next((d for d in a if "Pro Max" in d["name"]),a[0])["udid"])')
xcrun simctl boot "$device" || true
app=/tmp/Screen.app
mkdir -p "$app" screens
cp App/Fonts/*.ttf "$app/"
xcrun swiftc -parse-as-library -sdk "$sdk" -target arm64-apple-ios17.0-simulator App/Logic.swift App/Photo.swift App/PhotoView.swift App/ContentView.swift tests/Screen.swift -o "$app/Screen"
python3 - <<'PY'
import plistlib
with open("/tmp/Screen.app/Info.plist","wb") as f:
    plistlib.dump(dict(CFBundleIdentifier='com.kagan.screen',CFBundleVersion="1",CFBundleShortVersionString="1.0",CFBundleExecutable='Screen',CFBundlePackageType="APPL",CFBundleName='Screen',UILaunchScreen={},MinimumOSVersion="17.0",UIDeviceFamily=[1],UIAppFonts=["SourceSans3-400.ttf","PlayfairDisplay-600.ttf"]),f)
PY
codesign --force -s - "$app"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
for state in empty result silent live setup thread photo; do
  xcrun simctl launch --terminate-running-process "$device" com.kagan.screen "$state"
  sleep 4
  xcrun simctl io "$device" screenshot "screens/$state.png"
done

xcrun simctl ui "$device" appearance dark
xcrun simctl launch --terminate-running-process "$device" com.kagan.screen live
sleep 3
xcrun simctl io "$device" screenshot screens/dark.png
