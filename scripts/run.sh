#!/bin/sh
# Assemble a read-only root image (NVRC as init, the payload in place of kata-agent)
# and boot it in QEMU. Runs inside the tools container, with the project mounted at /work.
set -eu
cd /work/build

# NVRC mounts /proc, /sys, /run and /tmp itself and expects the kernel to have
# mounted devtmpfs on /dev, which it does for a root block device (not for an initramfs).
rm -rf rootfs rootfs.img
mkdir -p rootfs/proc rootfs/sys rootfs/dev rootfs/run rootfs/tmp rootfs/var rootfs/sbin rootfs/bin rootfs/usr/bin
ln -s ../run rootfs/var/run
install -m 0755 nvrc/NVRC-x86_64-unknown-linux-musl rootfs/sbin/init
# NVRC ends by exec'ing this hardcoded path as PID 1.
install -m 0755 target/x86_64-unknown-linux-musl/release/payload rootfs/usr/bin/kata-agent
mke2fs -q -t ext4 -d rootfs rootfs.img 16M

timeout "${TIMEOUT:-300}" qemu-system-x86_64 -M q35 -cpu max -smp 2 -m 1024 \
  -display none -monitor none -serial stdio -no-reboot \
  -kernel kernel/vmlinuz \
  -append "console=ttyS0 root=/dev/vda ro panic=-1 loglevel=7 nvrc.log=${NVRC_LOG:-debug} ${EXTRA_CMDLINE:-}" \
  -drive file=rootfs.img,format=raw,if=virtio,readonly=on ${EXTRA_QEMU:-}
