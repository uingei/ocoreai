#!/bin/bash
set -euo pipefail
# Single source of truth for version: the git tag, via scripts/version.sh
# (CI exports OCOREAI_VERSION from GITHUB_REF_NAME; a hand-run build derives
# from the same ladder, so it can never stamp a stale number).
VERSION="$(bash "$(dirname "$0")/version.sh")"
BUILD="1"
APP_NAME="ocoreai"

# 1. Clean release build. On the DELIVERY route, not the ambient toolchain. A host whose newest SDK
#    ships CoreAI.framework otherwise builds the macOS-27 shape right here, and step 1b (correctly)
#    refuses it: the DMG path only ever worked on hosts old enough to still default to SDK 26. The
#    route is resolved by the resolver that owns it, so this script decides the artefact's shape
#    wherever it runs. A caller that already pinned a route (`make release`, CI) is honoured as-is.
if [ -z "${SDKROOT:-}" ]; then
  echo "🔨 Resolving the delivery route (CoreAI-free SDK)..."
  eval "$(bash "$(dirname "$0")/toolchain-contract.sh" print-delivery-env)"
fi
# `--traits appStore` has exactly one runtime effect in the whole tree (`App.swift`'s bridge branch —
# grep '#if.*appStore' Sources/ Tests/ returns that one site): it turns the local inference API OFF
# unless `OCOREAI_ENABLE_HTTP=1`. That rule exists for App Store review, and the store route was
# retired (no `appstore` make-target survives), yet it was applied to the only artefact a stranger
# installs — so the shipped desktop app ran zero listeners and no external harness could reach the
# engine it hosts. The DMG therefore ships both layers by default; `APPSTORE_TRAIT=1` puts the
# constraint back for a build that actually goes through the store.
TRAITS=()
if [ -n "${APPSTORE_TRAIT:-}" ]; then TRAITS=(--traits appStore); fi
echo "🔨 Building release... sdk=${SDKROOT:-ambient} traits=${TRAITS[*]:-none (bridge on by default)}"
swift build -c release ${TRAITS[@]+"${TRAITS[@]}"} ${OCOREAI_DELIVERY_FLAGS:-}

# 1b. Judge the shape of what ships. A bare `swift build` produces whichever shape the ambient
#     SDK carries, and this script's output is the bundle a user installs: an SDK-26 image and a
#     host whose SDK ships CoreAI.framework do not build the same product under the same name.
#     R1 names the CoreAI-free build as the delivery form, so the artifact, not the environment,
#     is what gets asserted here. Failure names the remedy; `set -e` keeps the bundle unbuilt.
bash "$(dirname "$0")/release-artifact-check.sh" delivery .build/release/ocoreai

# 2. Create .app bundle
echo "📦 Creating $APP_NAME.app..."
APP_DIR="build/${APP_NAME}.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

# 3. Copy binary
cp .build/release/ocoreai "$APP_DIR/Contents/MacOS/"

# 3b. Copy the MLX metal shader library (default.metallib).
# MLX (device.cpp load_default_library) resolves the metallib, in order:
#   ① <binary dir>/mlx.metallib
#   ② <binary dir>/Resources/mlx.metallib
#   ③ any loaded NSBundle named $SWIFTPM_BUNDLE (mlx-swift_Cmlx) →
#      <bundle>/Contents/Resources/default.metallib
#   ④ <binary dir>/Resources/default.metallib
# A bare SwiftPM executable finds it via ③; a hand-built .app does NOT,
# because the .build/out/Products bundle is not inside the app bundle.
# All 5 misses → "Failed to load the default metallib. library not found"
# → the engine cannot start on MLX models (verified 2026-09-17: .app
# launched without metallib → MLX error at boot). So we ship it ourselves
#. Path ① for the binary-in-place case and path ③ for the
# NSBundle.allBundles case.
METALLIB_BUNDLE="mlx-swift_Cmlx.bundle"
# The ladder has one home (scripts/resolve-metallib.sh. § Working here, "one resolver, one ladder",
# and the inline four-glob copy here was its second home). Two reasons this belongs to the ladder and
# not to a glob list in the bundling script: a layout the globs do not name does not fail, it falls
# back to whatever older payload a stale scratch tree happens to hold, and the .app a stranger
# installs then carries shader bytes that its own build never compiled; and the ladder prints WHICH
# RUNG WON, so the artifact's provenance is in the build log rather than inferred afterwards.
LADDER_LOG="$(mktemp)"
if ! METALLIB_SRC="$(bash "$(dirname "$0")/resolve-metallib.sh" .build 2>"$LADDER_LOG")"; then
  sed 's/^/   /' "$LADDER_LOG"; rm -f "$LADDER_LOG"
  echo "❌ no MLX shader payload to ship — the .app would die at the first Metal allocation" \
       "(engine cannot start on MLX models). Remedy is the ladder's, above."
  exit 1
fi
sed 's/^/   /' "$LADDER_LOG"; rm -f "$LADDER_LOG"
echo "   metallib: $METALLIB_SRC"
# Path ①. Colocated with the binary (covers 'Contents/MacOS' search)
cp "$METALLIB_SRC" "$APP_DIR/Contents/MacOS/mlx.metallib"
# Path ③. Proper NSBundle layout for MLXFoundationModels / Cmlx allBundles lookup
mkdir -p "$APP_DIR/Contents/Resources/${METALLIB_BUNDLE}/Contents/Resources"
cp "$METALLIB_SRC" "$APP_DIR/Contents/Resources/${METALLIB_BUNDLE}/Contents/Resources/default.metallib"
echo "✅ MLX metallib shipped (Contents/MacOS + Resources/${METALLIB_BUNDLE})"

# 3c. Third-party license texts (BSD-3 clause 2 / Apache-2.0 4 require the text
#     to travel with the distribution; ocoreai also carries source derived from
#     apple/coreai-models, whose header points at "the LICENSE file" while this
#     repo's LICENSE is MIT). Fails the build if any dependency text is missing.
echo "📜 Bundling third-party licenses..."
bash scripts/bundle-licenses.sh "$APP_DIR"

# 4. Generate Info.plist
cat > "$APP_DIR/Contents/Info.plist" << PLEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>oCoreai</string>
    <key>CFBundleExecutable</key><string>ocoreai</string>
    <key>CFBundleIdentifier</key><string>com.ocoreai.ocoreai</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>ocoreai</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>NSCameraUsageDescription</key><string>ocoreai uses your camera for vision input and multimodal interaction.</string>
    <key>NSMicrophoneUsageDescription</key><string>ocoreai uses your microphone for voice input and real-time audio processing.</string>
    <key>NSMainStoryboardFile</key><string></string>
    <key>NSAppleEventsUsageDescription</key><string>ocoreai needs to access Apple Events for system integration features.</string>
</dict>
</plist>
PLEOF

# 4. Copy App Icon (Info.plist references CFBundleIconFile=AppIcon.icns;
#    without this the .app has NO Dock/Finder identity and App Store
#    rejects Defect 1051 "No icns file". The source PNG is generated by
#    scripts/make_icon.swift when not already present.)
if [ ! -f "Resources/AppIcon.icns" ]; then
    echo "🎨 Generating AppIcon.icns (no Resources/AppIcon.icns)..."
    swift scripts/make_icon.swift
    SRC_PNG="build/AppIcon.src.png"
    ICONSET="build/AppIcon.iconset"
    rm -rf "$ICONSET" && mkdir -p "$ICONSET" Resources
    gen_size() { sips -z "$2" "$2" "$SRC_PNG" --out "$ICONSET/$1" >/dev/null 2>&1; }
    gen_size icon_16x16.png 16
    gen_size "icon_16x16@2x.png" 32
    gen_size icon_32x32.png 32
    gen_size "icon_32x32@2x.png" 64
    gen_size icon_128x128.png 128
    gen_size "icon_128x128@2x.png" 256
    gen_size icon_256x256.png 256
    gen_size "icon_256x256@2x.png" 512
    gen_size icon_512x512.png 512
    gen_size "icon_512x512@2x.png" 1024
    iconutil -c icns "$ICONSET" -o "Resources/AppIcon.icns"
fi
cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
echo "✅ AppIcon.icns shipped to bundle"

# 5. Copy Privacy manifest
if [ -f "PrivacyInfo.xcprivacy" ]; then
    cp PrivacyInfo.xcprivacy "$APP_DIR/Contents/Resources/"
    echo "✅ PrivacyInfo.xcprivacy copied"
else
    echo "⚠️ PrivacyInfo.xcprivacy not found"
fi

# 6. Copy entitlements reference
if [ -f "ocoreai.entitlements" ]; then
    cp ocoreai.entitlements "$APP_DIR/Contents/Resources/"
    echo "✅ entitlements copied"
fi

echo "🎉 $APP_NAME.app ready at $APP_DIR"
ls -la "$APP_DIR/"
