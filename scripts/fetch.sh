#!/bin/sh
# Fetch a stock Ubuntu x86_64 kernel and the NVRC release binary into build/.
# Runs inside the tools container, with the project mounted at /work.
set -eu
mkdir -p /work/build/kernel /work/build/nvrc

cd /work/build/kernel
base=http://archive.ubuntu.com/ubuntu
curl -fsSL "$base/dists/noble-updates/main/binary-amd64/Packages.xz" | xz -dc > Packages
ver=$(awk '/^Package: linux-image-6\.8\.0-[0-9]+-generic$/{print $2}' Packages | sed 's/linux-image-//' | sort -V | tail -1)
for p in "linux-image-$ver" "linux-modules-$ver"; do
  f=$(awk -v p="$p" '$1=="Package:"{ok=($2==p)} ok&&$1=="Filename:"{print $2}' Packages | tail -1)
  [ -f "$(basename "$f")" ] || curl -fsSLO "$base/$f"
  dpkg-deb -x "$(basename "$f")" x
done
cp "x/boot/vmlinuz-$ver" vmlinuz
cp "x/boot/config-$ver" config
echo "kernel: $ver"
# The boot in run.sh has no initramfs, so these must be built into the kernel (=y).
grep -E '^CONFIG_(VIRTIO_BLK|VIRTIO_PCI|EXT4_FS|DEVTMPFS_MOUNT|SERIAL_8250_CONSOLE)=' config

cd /work/build/nvrc
tarball=NVRC-x86_64-unknown-linux-musl.tar.xz
[ -f "$tarball" ] || curl -fsSLO "https://github.com/NVIDIA/nvrc/releases/download/v0.1.10/$tarball"
tar -xJf "$tarball"
