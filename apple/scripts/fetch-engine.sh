#!/bin/zsh
# Downloads the OpenCode engine named in engine.xcconfig and checks it against the pinned checksum.
set -eu
cd "${0:A:h}/.."
source ./engine.xcconfig
dir=build/engines/$ENGINE_VERSION
[[ -x $dir/opencode ]] && { echo "Engine $ENGINE_VERSION is already here."; exit 0 }
mkdir -p $dir
curl -fL -o $dir/engine.zip "https://github.com/anomalyco/opencode/releases/download/v$ENGINE_VERSION/opencode-darwin-arm64.zip"
echo "$ENGINE_ZIP_SHA256  $dir/engine.zip" | shasum -a 256 -c - || { rm $dir/engine.zip; exit 1 }
ditto -x -k $dir/engine.zip $dir && rm $dir/engine.zip
echo "Engine $ENGINE_VERSION is ready."
