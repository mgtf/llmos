# Build environment and source of every guest file for the arm64 Vulkan variant:
# Fedora kernel, Mesa's Venus Vulkan driver, llama.cpp built with the Vulkan backend,
# and the tools that assemble the bootable image.
#
# Fedora release, Mesa build and llama.cpp commit follow what RamaLama pins for the same
# GPU path (krunkit on macOS), with Mesa from the slp/mesa-libkrun-vulkan copr. Do not
# bump them blindly: Fedora 45 with its stock Mesa 26.3.2 and llama.cpp 80d05b1e6341 ran
# on the GPU but generated corrupted text. Which of the two was at fault was not isolated.
FROM fedora:44
ARG MESA=25.3.6-102.fc44
RUN dnf -y --setopt=install_weak_deps=False install dnf-plugins-core \
    && dnf -y copr enable slp/mesa-libkrun-vulkan \
    && dnf -y --setopt=install_weak_deps=False install \
      gcc-c++ cmake ninja-build git-core cargo glslc vulkan-headers vulkan-loader-devel \
      mesa-vulkan-drivers-$MESA vulkan-loader vulkan-tools \
      kernel-core kernel-modules-core kernel-modules kmod \
      systemd-ukify systemd-boot-unsigned mtools gdisk dosfstools cpio xz zstd curl-minimal findutils file \
    && dnf clean all
RUN dnf -y --setopt=install_weak_deps=False install spirv-headers-devel && dnf clean all
ARG LLAMA_COMMIT=8642541b255bfb5dc39cd351a178be09013a55d6
RUN git init -q /src/llama.cpp && cd /src/llama.cpp \
    && git fetch -q --depth 1 https://github.com/ggml-org/llama.cpp "$LLAMA_COMMIT" && git checkout -q FETCH_HEAD \
    && echo "$LLAMA_COMMIT" > /src/llama.commit \
    && cmake -S /src/llama.cpp -B /src/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
         -DGGML_VULKAN=ON -DBUILD_SHARED_LIBS=OFF -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
         -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF \
    && cmake --build /src/build --target llama-completion llama-server \
    && install -m 0755 /src/build/bin/llama-completion /src/build/bin/llama-server /usr/local/bin/ \
    && rm -rf /src/build /src/llama.cpp
