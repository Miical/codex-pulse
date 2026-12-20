#!/bin/bash
set -eu
cd "$(dirname "$0")"
dest="../Codex Pulse.app/Contents"
mkdir -p "$dest/MacOS"
cp Info.plist "$dest/"
chmod 644 "$dest/Info.plist"
printf 'APPL????' > "$dest/PkgInfo"
cache="$PWD/../.build"
mkdir -p "$cache"
flags=()
# Some Command Line Tools installations ship duplicate SwiftBridging definitions.
maps=/Library/Developer/CommandLineTools/usr/include/swift
if [[ -f "$maps/bridging.modulemap" && -f "$maps/module.modulemap" ]] && diff -q -I "^//" "$maps/bridging.modulemap" "$maps/module.modulemap" > /dev/null; then
cat >"$cache/overlay.yaml" <<EOF
{"version":0,"roots":[{"type":"file","name":"/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap","external-contents":"$PWD/empty.map"}]}
EOF
    flags=(-vfsoverlay "$cache/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$cache/overlay.yaml")
fi
swiftc -target arm64-apple-macosx14.0 ${flags[@]+"${flags[@]}"} -module-cache-path "$cache/modules-v2" -enable-bare-slash-regex -O main.swift Stream.swift ResetForecast.swift QuotaHistory.swift StatusReadout.swift ModelPerformance.swift Panel.swift PanelShimmer.swift LiveQuota.swift -o "$dest/MacOS/Pulse"
mkdir -p "$dest/Resources"
cp o200k_base.tiktoken "$dest/Resources/"
for attempt in 1 2 3; do
    xattr -dr com.apple.FinderInfo "../Codex Pulse.app" 2>/dev/null || true
    if codesign --force --sign - "../Codex Pulse.app" && codesign --verify "../Codex Pulse.app"; then exit 0; fi
    sleep 1
done
exit 1
