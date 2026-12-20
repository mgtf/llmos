#!/bin/bash
# Assemble the bootable image of the arm64 Vulkan variant. Runs inside the tools
# container, with the project mounted at /work. Result: /work/build/mac/disk.img, a GPT
# disk whose EFI partition holds one file, the kernel with the whole system as initramfs.
set -euo pipefail
out=/work/build/mac
root=$out/rootfs
kver=${KVER:-$(ls /lib/modules | sort -V | tail -1)}
rm -rf "$root" && mkdir -p "$root"/{dev,proc,sys,tmp,run,models,usr/bin,usr/lib,usr/lib64,usr/local/bin,usr/share/vulkan/icd.d,usr/lib/modules}
ln -s usr/bin "$root/bin"; ln -s usr/lib "$root/lib"; ln -s usr/lib64 "$root/lib64"

CARGO_HOME=$out/cargo CARGO_TARGET_DIR=$out/target cargo build -q --release --manifest-path /work/init/Cargo.toml
install -m 0755 "$out/target/release/llmos-init" "$root/init"
install -m 0755 /usr/local/bin/* "$root/usr/local/bin/"
install -m 0755 /usr/bin/vulkaninfo "$root/usr/bin/"

# Venus only: with no other Vulkan driver in the image, nothing can fall back to the CPU.
icd=$(ls /usr/share/vulkan/icd.d/virtio_icd.*.json)
cp "$icd" "$root/usr/share/vulkan/icd.d/"
driver=$(sed -n 's/.*"library_path": *"\([^"]*\)".*/\1/p' "$icd")

# Shared libraries: the loader, the Vulkan loader and driver, and whatever the binaries link.
libs() { ldd "$@" 2>/dev/null | awk '$2=="=>"&&$3~/^\//{print $3} $1~/^\// && $1!~/:$/{print $1}' | sort -u; }
for f in $(libs "$root/init" "$root"/usr/local/bin/* "$root/usr/bin/vulkaninfo" "$driver" /usr/lib64/libvulkan.so.1) "$driver" /usr/lib64/libvulkan.so.1; do
  cp -L "$f" "$root/usr/lib64/"
done
# arm64 binaries name their loader as /lib/ld-linux-aarch64.so.1.
ln -s ../lib64/ld-linux-aarch64.so.1 "$root/usr/lib/ld-linux-aarch64.so.1"

# Kernel modules, uncompressed and listed in load order for init.
: > "$root/lib/modules/load.list"
for m in virtio_mmio virtio_pci virtio_console virtio_blk virtio_gpu fuse virtiofs vmw_vsock_virtio_transport; do
  modprobe -S "$kver" --show-depends "$m" | awk '$1=="insmod"{print $2}'
done | awk '!seen[$0]++' | while read -r ko; do
  name=$(basename "$ko" .xz)
  case "$ko" in *.xz) xz -dc "$ko" > "$root/lib/modules/$name" ;; *) cp "$ko" "$root/lib/modules/$name" ;; esac
  echo "/lib/modules/$name" >> "$root/lib/modules/load.list"
done

(cd "$root" && find . | cpio -o -H newc --quiet | zstd -q -3 -f -o "$out/initramfs.zst")
# console=ttyAMA0 (the VM's PL011 serial port) is required: with hvc0 alone the VM
# resets about 0.2 s into the kernel boot. hvc0 comes last so it is /dev/console.
ukify build --linux "/lib/modules/$kver/vmlinuz" --initrd "$out/initramfs.zst" --uname "$kver" \
  --stub /usr/lib/systemd/boot/efi/linuxaa64.efi.stub \
  --cmdline "console=ttyAMA0 console=hvc0 rdinit=/init panic=-1 loglevel=${LOGLEVEL:-4} ${LLMOS_CMDLINE:-}" --output "$out/BOOTAA64.EFI" >/dev/null 2>&1

# GPT disk with a single EFI system partition starting at 1 MiB.
mb=$(( $(stat -c %s "$out/BOOTAA64.EFI") / 1048576 + 16 ))
rm -f "$out/disk.img" && truncate -s "${mb}M" "$out/disk.img"
sgdisk -n 1:2048:0 -t 1:ef00 "$out/disk.img" >/dev/null
last=$(sgdisk -i 1 "$out/disk.img" | awk '/Last sector/{print $3}')
mformat -i "$out/disk.img@@1M" -T $(( last - 2047 )) ::
mmd -i "$out/disk.img@@1M" ::/EFI ::/EFI/BOOT
mcopy -i "$out/disk.img@@1M" "$out/BOOTAA64.EFI" ::/EFI/BOOT/BOOTAA64.EFI

echo "kernel: $kver  llama.cpp: $(cut -c1-12 /src/llama.commit)  mesa: $(rpm -q --qf '%{version}' mesa-vulkan-drivers)"
echo "image: $(du -h "$out/disk.img" | cut -f1) (initramfs $(du -h "$out/initramfs.zst" | cut -f1)), $(wc -l < "$root/lib/modules/load.list") kernel modules"
