#!/bin/bash
# llmos on an Apple Silicon Mac with the Apple GPU: an arm64 Linux VM (krunkit) whose whole system
# is one EFI file, running llama.cpp on Vulkan through virtio-gpu (Venus -> MoltenVK -> Metal).
# Needs Docker and krunkit (brew install krunkit). Put a .gguf model in build/models/;
# an optional build/models/prompt.txt replaces the default prompt.
set -euo pipefail
cd "$(dirname "$0")"
out=build/mac
mkdir -p "$out" build/models

ls build/models/*.gguf >/dev/null 2>&1 || { echo "no .gguf model in build/models/" >&2; exit 1; }

docker build -q -f scripts/mac/Dockerfile -t llmos-mac-tools scripts/mac >/dev/null
docker run --rm -v "$PWD":/work -e LOGLEVEL="${LOGLEVEL:-4}" llmos-mac-tools /work/scripts/mac/image.sh

# krunkit appends to its log files, so start from empty ones.
: > "$out/console.log"; : > "$out/krunkit.log"
krunkit --cpus "${CPUS:-4}" --memory "${MEMORY:-8192}" --log-file "$PWD/$out/krunkit.log" \
  --device "virtio-blk,path=$PWD/$out/disk.img,format=raw" \
  --device "virtio-fs,sharedDir=$PWD/build/models,mountTag=models" \
  --device "virtio-gpu,width=800,height=600" \
  --device "virtio-serial,logFilePath=$PWD/$out/console.log" &
vm=$!
tail -f "$out/console.log" & tailer=$!
trap 'kill $tailer $vm 2>/dev/null || true' EXIT

# The guest powers itself off when the inference is done.
for _ in $(seq "${TIMEOUT:-300}"); do kill -0 $vm 2>/dev/null || break; sleep 1; done
if kill -0 $vm 2>/dev/null; then echo "FAILED: VM still running after ${TIMEOUT:-300}s" >&2; exit 1; fi
sleep 1; kill $tailer 2>/dev/null || true; wait $tailer 2>/dev/null || true

layers=$(grep -ao 'offloaded [0-9]*/[0-9]* layers to GPU' "$out/console.log" | tail -1 || true)
if grep -aq 'llmos: inference done' "$out/console.log" && [[ "$layers" =~ offloaded\ ([0-9]+)/([0-9]+) ]] \
   && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]; then
  echo "OK: inference ran with $layers (full console log in $out/console.log)"
else
  echo "FAILED: no full-GPU inference (see $out/console.log and $out/krunkit.log)" >&2
  exit 1
fi
