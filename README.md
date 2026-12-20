# llmos

A minimal operating system whose only job is LLM inference on a GPU: a Linux kernel, a
small init written in Rust, the GPU driver and [llama.cpp](https://github.com/ggml-org/llama.cpp).
There is no shell, no SSH, no package manager and no service manager in the image.

This is an experiment, not a product. One variant works end to end today (an arm64 VM on
Apple Silicon Macs); the NVIDIA variant only boots under emulation and has never run on a
real GPU.

## Status

| Variant | What it is | State |
| --- | --- | --- |
| Vulkan, arm64 (`gpu-mac.sh`, `serve-mac.sh`) | VM on an Apple Silicon Mac, inference on the Apple GPU | Works: all model layers on the GPU, about 120 tokens/s with Qwen2.5 1.5B (Q4_K_M) on an M4 Pro |
| NVIDIA, x86_64 (`poc.sh`) | Stock Ubuntu kernel + [NVRC](https://github.com/NVIDIA/nvrc) as PID 1 + a Rust payload | Boot chain only, under QEMU emulation. No NVIDIA driver, no inference, never tried on a GPU |

## Vulkan variant on a Mac

The guest reaches the Apple GPU through virtio-gpu: Vulkan in the guest (Mesa's Venus
driver) is forwarded to MoltenVK and Metal on the host. Venus is the only Vulkan driver in
the image, so there is no CPU fallback: if the GPU path is broken, the run fails.

### Requirements

- An Apple Silicon Mac
- Docker (builds the image)
- [krunkit](https://github.com/containers/krunkit): `brew install krunkit`
- `python3` and `curl` (for the API mode)
- A model in GGUF format in `build/models/`, for example:

```sh
mkdir -p build/models
curl -L -o build/models/qwen2.5-1.5b-instruct-q4_k_m.gguf \
  https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf
```

The first build takes a while: it compiles llama.cpp inside Docker.

### One inference, then power off

```sh
./gpu-mac.sh
```

The VM boots, runs one completion, prints it and powers itself off. The script succeeds
only if every layer of the model was offloaded to the GPU. Put your own prompt in
`build/models/prompt.txt`.

### Inference API and chat page

```sh
./serve-mac.sh
```

This runs `llama-server` in the VM until you press Ctrl-C and exposes its
OpenAI-compatible API on `http://127.0.0.1:8090` (set `PORT` to change it):

```sh
curl http://127.0.0.1:8090/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Hello"}]}'
```

The API has no authentication. It listens on the loopback interface only.

### Chat page (WebGPU)

Opening `http://127.0.0.1:8090/` in a browser shows a minimal chat page. It is one
self-contained file, `ui/index.html`, with no dependency and no build step.

Using it:

- Type a message and press Enter. The answer is streamed token by token, and the whole
  conversation is sent with each message, so the model keeps the context.
- Escape stops the answer being generated.
- A prompt after `#` in the URL is sent on load: `http://127.0.0.1:8090/#Hello`.
- The conversation lives in the page only: reloading clears it.

How it is drawn:

- The browser lays the conversation out as ordinary DOM text, made transparent. This is
  what makes the text selectable and copyable, and what handles wrapping and scrolling.
- Whenever something changes, each word is redrawn at the position the browser gave it
  on an offscreen 2D canvas, which is uploaded as a texture.
- A WebGPU fragment shader composites that texture over the background: a dark gradient,
  a glow that pulses while the model answers, and a fade at the top edge.
- Without WebGPU, the DOM text is simply made visible, so the page still works.

Markdown in answers is rendered by a small parser written in the page: headings, bold,
italic, strikethrough, inline and fenced code, nested lists, block quotes, rules and
`http(s)` links. Tables and raw HTML are not supported.

The page has been tested in Chrome only, and its few interface strings are in French.

### Settings

Environment variables for both scripts: `CPUS` (default 4), `MEMORY` in MiB (default
8192), `TIMEOUT` in seconds, `LOGLEVEL` (kernel log level). GPU memory is taken from the
host, not from the VM's memory.

Optional files in `build/models/`, read at boot without rebuilding the image:

| File | Effect |
| --- | --- |
| `prompt.txt` | Prompt for `gpu-mac.sh` |
| `args.txt` | Extra llama.cpp arguments, one per line |
| `env.txt` | Environment variables, one `KEY=VALUE` per line |
| `command.txt` | Replaces the inference command, one argument per line (for diagnostics) |

### How the image is built

`scripts/mac/image.sh` runs in a Fedora container and produces `build/mac/disk.img`: a
GPT disk with one EFI partition holding one file, a unified kernel image (kernel, command
line and the whole system as an initramfs). The initramfs contains:

- `init/`: PID 1, in Rust. It loads eight kernel modules, mounts the model directory
  (virtio-fs, read-only), starts llama.cpp and powers the VM off when it exits. In API
  mode it also relays a vsock port to `llama-server`, since the VM has no network device.
- `llama-completion` and `llama-server`, built with the Vulkan backend
- the Venus Vulkan driver and the shared libraries these binaries need

On the host, `scripts/mac/relay.py` connects a local TCP port to the VM's vsock socket and
serves the chat page.

### Pinned versions

Fedora 44, Mesa `25.3.6-102.fc44` from the `slp/mesa-libkrun-vulkan` copr and a fixed
llama.cpp commit, the same combination [RamaLama](https://github.com/containers/ramalama)
uses for this GPU path. Do not bump them blindly: Fedora 45 with its stock Mesa 26.3.2 and
a newer llama.cpp ran on the GPU but generated corrupted text.

## NVIDIA boot chain

```sh
./poc.sh
```

Needs only Docker. It downloads a stock Ubuntu kernel and the NVRC release binary, builds
`payload/` (a stand-in for the inference binary) and boots the three in an emulated x86_64
VM. The payload runs as PID 1 and reports what it sees. Without an NVIDIA GPU, NVRC stays
in CPU mode, so this checks the boot sequence and nothing else.

## Layout

```
gpu-mac.sh, serve-mac.sh   entry points of the Vulkan variant
init/                      PID 1 of the Vulkan variant (Rust)
scripts/mac/               image build (Dockerfile, image.sh) and host relay
ui/index.html              chat page
poc.sh, scripts/, payload/ NVIDIA boot chain
build/                     downloads, models and generated files (not in git)
```

## Limitations

- On a Mac this is slower to set up and no faster than running llama.cpp natively with
  Metal. The design targets dedicated GPU servers, which is the untested variant.
- No updates, monitoring, authentication or multi-model handling.
- The model is always the first `.gguf` file found in `build/models/`.

## License

[MIT](LICENSE)
