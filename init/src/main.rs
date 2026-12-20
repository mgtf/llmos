//! PID 1 of the arm64 Vulkan variant. The whole system is an initramfs: this program
//! sets up the kernel interfaces, loads the few drivers the image ships, mounts the
//! host's model directory and runs one inference on the GPU, then powers the VM off.
use std::ffi::CString;
use std::fs;
use std::io;
use std::net::{Shutdown, TcpStream};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

const MODELS: &str = "/models";
const RENDER_NODE: &str = "/dev/dri/renderD128";
/// llama-server listens here inside the VM; the host reaches it through vsock port API_PORT.
const API_PORT: u16 = 8080;
const DEFAULT_PROMPT: &str = "Explain in two sentences what an operating system kernel does.";

fn mount(src: &str, target: &str, fstype: &str, flags: libc::c_ulong) -> Result<(), String> {
    fs::create_dir_all(target).ok();
    let (s, t, f) = (CString::new(src).unwrap(), CString::new(target).unwrap(), CString::new(fstype).unwrap());
    let r = unsafe { libc::mount(s.as_ptr(), t.as_ptr(), f.as_ptr(), flags, std::ptr::null()) };
    if r == 0 { Ok(()) } else { Err(format!("mount {fstype} on {target}: {}", std::io::Error::last_os_error())) }
}

/// The initramfs has no /dev/console node, so the kernel starts us without stdio.
fn attach_console() {
    if let Ok(f) = fs::OpenOptions::new().read(true).write(true).open("/dev/console") {
        for fd in 0..3 {
            unsafe { libc::dup2(f.as_raw_fd(), fd) };
        }
    }
}

fn load_modules() {
    // One path per line, already in dependency order (written by scripts/mac/image.sh).
    for path in fs::read_to_string("/lib/modules/load.list").unwrap_or_default().lines() {
        let Ok(f) = fs::File::open(path) else { println!("init: missing module {path}"); continue };
        let r = unsafe { libc::syscall(libc::SYS_finit_module, f.as_raw_fd(), c"".as_ptr(), 0) };
        if r != 0 {
            let e = std::io::Error::last_os_error();
            if e.raw_os_error() != Some(libc::EEXIST) {
                println!("init: loading {path} failed: {e}");
            }
        }
    }
}

fn wait_for(path: &str, timeout: Duration) -> bool {
    let start = Instant::now();
    while !Path::new(path).exists() {
        if start.elapsed() > timeout { return false; }
        std::thread::sleep(Duration::from_millis(50));
    }
    true
}

fn run(program: &str, args: &[&str]) -> bool {
    println!("\n=== init: {program} {}", args.join(" "));
    match Command::new(program).args(args).status() {
        Ok(s) => { println!("=== init: {program} -> {s}"); s.success() }
        Err(e) => { println!("=== init: {program} did not start: {e}"); false }
    }
}

fn first_model() -> Option<String> {
    let mut names: Vec<String> = fs::read_dir(MODELS).ok()?.flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.ends_with(".gguf")).collect();
    names.sort();
    names.first().map(|n| format!("{MODELS}/{n}"))
}

/// The VM has no network device. The API server only needs the loopback interface.
fn loopback_up() -> Result<(), String> {
    unsafe {
        let s = libc::socket(libc::AF_INET, libc::SOCK_DGRAM, 0);
        let mut req: libc::ifreq = std::mem::zeroed();
        req.ifr_name[0] = b'l' as libc::c_char;
        req.ifr_name[1] = b'o' as libc::c_char;
        let mut r = libc::ioctl(s, libc::SIOCGIFFLAGS, &mut req);
        if r == 0 {
            req.ifr_ifru.ifru_flags |= libc::IFF_UP as libc::c_short;
            r = libc::ioctl(s, libc::SIOCSIFFLAGS, &req);
        }
        let e = io::Error::last_os_error();
        libc::close(s);
        if r == 0 { Ok(()) } else { Err(format!("bringing lo up: {e}")) }
    }
}

/// Accept connections from the host on a vsock port and relay each one to the API
/// server on 127.0.0.1. krunkit maps the vsock port to a Unix socket on the host.
fn relay_vsock_to_api() -> Result<(), String> {
    let fd = unsafe { libc::socket(libc::AF_VSOCK, libc::SOCK_STREAM, 0) };
    if fd < 0 { return Err(format!("vsock socket: {}", io::Error::last_os_error())); }
    let mut addr: libc::sockaddr_vm = unsafe { std::mem::zeroed() };
    addr.svm_family = libc::AF_VSOCK as libc::sa_family_t;
    addr.svm_cid = libc::VMADDR_CID_ANY;
    addr.svm_port = API_PORT as u32;
    let size = std::mem::size_of::<libc::sockaddr_vm>() as libc::socklen_t;
    if unsafe { libc::bind(fd, &addr as *const _ as *const libc::sockaddr, size) } != 0 || unsafe { libc::listen(fd, 64) } != 0 {
        return Err(format!("vsock listen on port {API_PORT}: {}", io::Error::last_os_error()));
    }
    std::thread::spawn(move || loop {
        let c = unsafe { libc::accept(fd, std::ptr::null_mut(), std::ptr::null_mut()) };
        if c < 0 { continue; }
        let host = unsafe { OwnedFd::from_raw_fd(c) };
        std::thread::spawn(move || {
            // Refused while the model is still loading: the host simply retries.
            let Ok(api) = TcpStream::connect(("127.0.0.1", API_PORT)) else { return };
            let (Ok(host_rd), Ok(api_rd)) = (host.try_clone(), api.try_clone()) else { return };
            let up = std::thread::spawn(move || {
                let _ = io::copy(&mut fs::File::from(host_rd), &mut &api);
                let _ = api.shutdown(Shutdown::Write);
            });
            let _ = io::copy(&mut &api_rd, &mut fs::File::from(host.try_clone().unwrap()));
            unsafe { libc::shutdown(host.as_raw_fd(), libc::SHUT_WR) };
            let _ = up.join();
        });
    });
    Ok(())
}

fn lines(text: &str) -> impl Iterator<Item = &str> {
    text.lines().map(str::trim).filter(|l| !l.is_empty())
}

fn work(serve: bool) -> Result<(), String> {
    if !wait_for(RENDER_NODE, Duration::from_secs(10)) {
        return Err(format!("{RENDER_NODE} did not appear: no virtio-gpu device or driver"));
    }
    mount("models", MODELS, "virtiofs", libc::MS_RDONLY)?;
    let model = first_model().ok_or(format!("no .gguf file in {MODELS}"))?;

    // Optional tuning without rebuilding the image: env.txt holds KEY=VALUE lines,
    // args.txt one extra llama.cpp argument per line (later ones win).
    for line in fs::read_to_string(format!("{MODELS}/env.txt")).unwrap_or_default().lines() {
        if let Some((k, v)) = line.split_once('=') { std::env::set_var(k.trim(), v.trim()); }
    }
    let extra = fs::read_to_string(format!("{MODELS}/args.txt")).unwrap_or_default();

    run("/usr/bin/vulkaninfo", &["--summary"]);
    // -ngl 999: every layer on the GPU. The image ships no CPU Vulkan driver,
    // so the only Vulkan device llama.cpp can pick is the host GPU.
    // -lv 4 makes llama.cpp log how many layers it put on the GPU, which the host scripts check.
    let mut args = vec!["-m", model.as_str(), "-ngl", "999", "-lv", "4"];

    if serve {
        loopback_up()?;
        relay_vsock_to_api()?;
        let port = API_PORT.to_string();
        args.extend(["--host", "127.0.0.1", "--port", port.as_str()]);
        args.extend(lines(&extra));
        // Runs until the host stops the VM.
        run("/usr/local/bin/llama-server", &args);
        return Err("the API server stopped".into());
    }

    let prompt = fs::read_to_string(format!("{MODELS}/prompt.txt")).unwrap_or(DEFAULT_PROMPT.into());
    args.extend(["-no-cnv", "--no-warmup", "-n", "128", "--temp", "0", "-p", prompt.trim()]);
    args.extend(lines(&extra));
    // command.txt (one argument per line) replaces the inference command, for diagnostics.
    let command = fs::read_to_string(format!("{MODELS}/command.txt")).unwrap_or_default();
    let custom: Vec<&str> = lines(&command).collect();
    let ok = match custom.split_first() {
        Some((program, rest)) => run(program, rest),
        None => run("/usr/local/bin/llama-completion", &args),
    };
    if ok { Ok(()) } else { Err("inference failed".into()) }
}

fn main() {
    let _ = mount("devtmpfs", "/dev", "devtmpfs", 0);
    // The console is a virtio device and the virtio-mmio transport is a module,
    // so nothing can be printed before the modules are in.
    load_modules();
    attach_console();
    println!("\n=== llmos init started: pid={} ===", std::process::id());
    for (src, target, fstype) in [("proc", "/proc", "proc"), ("sysfs", "/sys", "sysfs"), ("tmpfs", "/tmp", "tmpfs"), ("tmpfs", "/run", "tmpfs")] {
        if let Err(e) = mount(src, target, fstype, 0) { println!("init: {e}"); }
    }
    std::env::set_var("HOME", "/tmp");
    std::env::set_var("XDG_RUNTIME_DIR", "/run");

    // "llmos.serve" on the kernel command line: serve the HTTP API instead of one inference.
    let serve = fs::read_to_string("/proc/cmdline").unwrap_or_default().split_whitespace().any(|w| w == "llmos.serve");
    match work(serve) {
        Ok(()) => println!("\n=== llmos: inference done ==="),
        Err(e) => println!("\n=== llmos: FAILED: {e} ==="),
    }
    unsafe {
        libc::sync();
        libc::reboot(libc::RB_POWER_OFF);
    }
    loop { std::thread::sleep(Duration::from_secs(3600)); }
}
