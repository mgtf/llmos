#!/bin/bash
# llmos boot test: stock Ubuntu kernel + NVRC as PID 1 + payload/ in place of kata-agent,
# booted in an emulated x86_64 VM. Needs only Docker; downloads and generated files go to build/.
set -euo pipefail
cd "$(dirname "$0")"

docker build -q -f scripts/Dockerfile.tools -t llmos-poc-tools scripts >/dev/null

# Kernel and NVRC release binary.
docker run --rm -v "$PWD":/work llmos-poc-tools /work/scripts/fetch.sh

# Payload: static x86_64 binary. rust-lld links it without a C cross toolchain,
# so this also works from an arm64 host.
docker run --rm -v "$PWD":/work -w /work/payload \
  -e CARGO_TARGET_DIR=/work/build/target -e RUSTFLAGS="-C linker=rust-lld" rust:1-slim \
  sh -c 'rustup target add x86_64-unknown-linux-musl >/dev/null 2>&1 && cargo build --release --target x86_64-unknown-linux-musl'

# Root image and boot. The payload powers the VM off when it is done.
docker run --rm -v "$PWD":/work llmos-poc-tools /work/scripts/run.sh | tee build/boot.log

if grep -q 'payload started: pid=1' build/boot.log; then
  echo "OK: the payload ran as PID 1 (full console log in build/boot.log)"
else
  echo "FAILED: the payload did not start (see build/boot.log)" >&2
  exit 1
fi
