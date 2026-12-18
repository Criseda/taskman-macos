#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Builds v1 and v2 of a Sparkle test app (both ad-hoc signed), serves v2 from a local appcast,
# runs v1 and reports whether v2 ends up installed, still ad-hoc signed, quarantined or not, and runnable.
set -e
W=${1:?work dir}; SPARKLE=${2:?unpacked Sparkle dir}
cd "${0:A:h}"; SRC=$PWD
rm -rf "$W/build" "$W/serve" "$W/installed"; mkdir -p "$W/build" "$W/serve" "$W/installed"

# EdDSA key pair made with openssl, so nothing is written to the login keychain.
openssl genpkey -algorithm ed25519 -outform DER -out "$W/key.der" 2>/dev/null
tail -c 32 "$W/key.der" | base64 > "$W/ed_private_seed.txt"
PUB=$(openssl pkey -inform DER -in "$W/key.der" -pubout -outform DER | tail -c 32 | base64)

build() { # version
  local app="$W/build/v$1/UpdaterSpike.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
  cp -R "$SPARKLE/Sparkle.framework" "$app/Contents/Frameworks/"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.criseda.taskman.spike.updater</string>
<key>CFBundleExecutable</key><string>UpdaterSpike</string>
<key>CFBundleName</key><string>UpdaterSpike</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$1.0</string>
<key>CFBundleVersion</key><string>$1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>SUFeedURL</key><string>http://127.0.0.1:8123/appcast.xml</string>
<key>SUPublicEDKey</key><string>$PUB</string>
<key>SUEnableAutomaticChecks</key><false/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
  swiftc -O -parse-as-library -swift-version 6 -F "$SPARKLE" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks "$SRC/UpdaterSpike.swift" -o "$app/Contents/MacOS/UpdaterSpike" 2>&1 | grep error: || true
  codesign -f -s - --deep "$app" 2>&1 | grep -v "replacing existing" || true
}
build 1; build 2

(cd "$W/build/v2" && ditto -c -k --keepParent UpdaterSpike.app "$W/serve/UpdaterSpike-2.0.zip")
SIG=$("$SPARKLE/bin/sign_update" --ed-key-file "$W/ed_private_seed.txt" -p "$W/serve/UpdaterSpike-2.0.zip")
if [ -n "$TAMPER" ]; then # sign different bytes: Sparkle must refuse the update
  echo tampered > "$W/other.bin"; SIG=$("$SPARKLE/bin/sign_update" --ed-key-file "$W/ed_private_seed.txt" -p "$W/other.bin")
fi
LEN=$(stat -f%z "$W/serve/UpdaterSpike-2.0.zip")
cat > "$W/serve/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>UpdaterSpike</title>
<item><title>2.0</title><sparkle:version>2</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
<enclosure url="http://127.0.0.1:8123/UpdaterSpike-2.0.zip" length="$LEN" type="application/octet-stream" sparkle:edSignature="$SIG"/></item>
</channel></rss>
XML

# Install v1 as a user would after "Open Anyway": downloaded (quarantined) zip, unpacked, quarantine cleared.
cp -R "$W/build/v1/UpdaterSpike.app" "$W/installed/"
python3 -m http.server 8123 --bind 127.0.0.1 --directory "$W/serve" >/dev/null 2>&1 &
SERVER=$!
trap "kill $SERVER 2>/dev/null" EXIT
sleep 1
log="$W/run.log"; : > "$log"
open -n --stdout "$log" --stderr "$log" "$W/installed/UpdaterSpike.app"
for i in {1..60}; do grep -qE "running version 2|ERROR|no update" "$log" && break; sleep 1; done
sleep 2
echo "--- app log"; grep -vE "^\s*$" "$log" | tail -12
echo "--- on disk after update"
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$W/installed/UpdaterSpike.app/Contents/Info.plist"
codesign -dv "$W/installed/UpdaterSpike.app" 2>&1 | grep -E "Signature|TeamIdentifier"
codesign --verify --deep --strict "$W/installed/UpdaterSpike.app" && echo "signature verifies"
xattr -p com.apple.quarantine "$W/installed/UpdaterSpike.app" 2>/dev/null && echo "(quarantined)" || echo "not quarantined"
spctl --assess -vv "$W/installed/UpdaterSpike.app" 2>&1 | head -2
echo "--- relaunch installed app"
pkill -f installed/UpdaterSpike.app/Contents/MacOS/UpdaterSpike || true
sleep 1; : > "$log"; open -n --stdout "$log" --stderr "$log" "$W/installed/UpdaterSpike.app"; sleep 4
grep "running version" "$log" || echo "did not start"
pkill -f installed/UpdaterSpike.app/Contents/MacOS/UpdaterSpike || true
