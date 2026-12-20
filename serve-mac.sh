#!/bin/bash
# llmos as an inference API on an Apple Silicon Mac: same VM as gpu-mac.sh, but it runs
# llama-server (OpenAI-compatible HTTP API, on the Apple GPU) until you press Ctrl-C.
# The API is reachable at http://127.0.0.1:$PORT (default 8090) and on the Unix socket
# build/mac/api.sock; the same URL opened in a browser shows the chat page (ui/index.html).
# The model is the first .gguf in build/models/.
set -euo pipefail
cd "$(dirname "$0")"
out=build/mac
port=${PORT:-8090}
sock=$PWD/$out/api.sock
mkdir -p "$out" build/models

ls build/models/*.gguf >/dev/null 2>&1 || { echo "no .gguf model in build/models/" >&2; exit 1; }

docker build -q -f scripts/mac/Dockerfile -t llmos-mac-tools scripts/mac >/dev/null
docker run --rm -v "$PWD":/work -e LOGLEVEL="${LOGLEVEL:-4}" -e LLMOS_CMDLINE=llmos.serve \
  llmos-mac-tools /work/scripts/mac/image.sh

# krunkit appends to its log files, so start from empty ones.
: > "$out/console.log"; : > "$out/krunkit.log"; rm -f "$sock"
krunkit --cpus "${CPUS:-4}" --memory "${MEMORY:-8192}" --log-file "$PWD/$out/krunkit.log" \
  --device "virtio-blk,path=$PWD/$out/disk.img,format=raw" \
  --device "virtio-fs,sharedDir=$PWD/build/models,mountTag=models" \
  --device "virtio-gpu,width=800,height=600" \
  --device "virtio-vsock,port=8080,socketURL=$sock,connect" \
  --device "virtio-serial,logFilePath=$PWD/$out/console.log" &
vm=$!
python3 scripts/mac/relay.py "$port" "$sock" ui/index.html & relay=$!
trap 'kill $relay $vm 2>/dev/null || true; wait 2>/dev/null || true; rm -f "$sock"' EXIT

for _ in $(seq "${TIMEOUT:-120}"); do
  kill -0 $vm 2>/dev/null || { echo "FAILED: the VM stopped (see $out/console.log)" >&2; exit 1; }
  [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$port/health" || true)" = 200 ] && ready=1 && break
  sleep 1
done
[ -n "${ready:-}" ] || { echo "FAILED: the API did not answer within ${TIMEOUT:-120}s (see $out/console.log)" >&2; exit 1; }

layers=$(grep -ao 'offloaded [0-9]*/[0-9]* layers to GPU' "$out/console.log" | tail -1 || true)
echo "llmos API ready at http://127.0.0.1:$port ($layers). Ctrl-C stops the VM."
echo "Chat page: open http://127.0.0.1:$port/ in a browser."
echo "Try: curl http://127.0.0.1:$port/v1/chat/completions -H 'Content-Type: application/json' \\"
echo "       -d '{\"messages\":[{\"role\":\"user\",\"content\":\"Bonjour\"}]}'"
wait $vm
