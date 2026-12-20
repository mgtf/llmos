//! Stand-in for the inference binary. NVRC execs /usr/bin/kata-agent as PID 1
//! once the GPU is set up; this program takes that place and reports what it sees.
use std::fs;
use std::io::Write;

fn show(title: &str, body: &str) {
    println!("--- {title}\n{}", body.trim_end());
}

fn read(path: &str) -> String {
    fs::read_to_string(path).unwrap_or_else(|e| format!("<{e}>"))
}

fn main() {
    println!("\n=== payload started: pid={} ===", std::process::id());
    show("kernel", &read("/proc/version"));
    show("cmdline", &read("/proc/cmdline"));
    show("mounts", &read("/proc/mounts"));

    let mut gpus = Vec::new();
    if let Ok(dir) = fs::read_dir("/sys/bus/pci/devices") {
        for e in dir.flatten() {
            if read(&format!("{}/vendor", e.path().display())).trim() == "0x10de" {
                let class = read(&format!("{}/class", e.path().display()));
                gpus.push(format!("{} class={}", e.file_name().to_string_lossy(), class.trim()));
            }
        }
    }
    show("NVIDIA PCI devices", &if gpus.is_empty() { "none".into() } else { gpus.join("\n") });

    let nodes: Vec<String> = fs::read_dir("/dev")
        .map(|d| d.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| n.starts_with("nvidia")).collect())
        .unwrap_or_default();
    show("/dev/nvidia*", &if nodes.is_empty() { "none".into() } else { nodes.join(" ") });
    show("modules_disabled", &read("/proc/sys/kernel/modules_disabled"));

    println!("=== payload done, powering off ===");
    std::io::stdout().flush().ok();
    let _ = fs::write("/proc/sysrq-trigger", "o");
    loop {
        std::thread::sleep(std::time::Duration::from_secs(3600));
    }
}
