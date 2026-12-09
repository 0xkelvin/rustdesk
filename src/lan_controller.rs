#[cfg(not(any(target_os = "android", target_os = "ios")))]
mod imp {
    use std::{
        fs::{self, File},
        net::{IpAddr, Ipv4Addr, UdpSocket},
        path::{Path, PathBuf},
        process::{Child, Command, Stdio},
        sync::{Mutex, Once},
        thread,
        time::Duration,
    };

    use hbb_common::{config::Config, log, sodiumoxide::randombytes};
    use serde_json::json;

    #[cfg(unix)]
    extern "C" {
        fn atexit(cb: extern "C" fn()) -> std::os::raw::c_int;
    }

    #[cfg(unix)]
    extern "C" fn on_process_exit() {
        stop_server();
    }

    static REGISTER_ATEXIT: Once = Once::new();

    struct LanServerState {
        hbbs: Option<Child>,
        hbbr: Option<Child>,
        pin: String,
        public_key: String,
        running_lan_ip: String,
        client_synced: bool,
        last_error: String,
    }

    impl Default for LanServerState {
        fn default() -> Self {
            Self {
                hbbs: None,
                hbbr: None,
                pin: String::new(),
                public_key: String::new(),
                running_lan_ip: String::new(),
                client_synced: false,
                last_error: String::new(),
            }
        }
    }

    lazy_static::lazy_static! {
        static ref STATE: Mutex<LanServerState> = Mutex::new(LanServerState::default());
    }

    fn ensure_atexit_registered() {
        #[cfg(unix)]
        REGISTER_ATEXIT.call_once(|| unsafe {
            let _ = atexit(on_process_exit);
        });
    }

    fn data_dir() -> PathBuf {
        let base = Config::file()
            .parent()
            .map(|p| p.to_path_buf())
            .unwrap_or_else(std::env::temp_dir);
        let dir = base.join("lan-controller");
        let _ = fs::create_dir_all(&dir);
        dir
    }

    pub fn generate_random_pin() -> String {
        let bytes = randombytes::randombytes(4);
        let val = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
        format!("{:06}", (val % 900_000) + 100_000)
    }

    fn load_saved_pin(dir: &Path) -> Option<String> {
        let raw = fs::read_to_string(dir.join(".lan-pin")).ok()?;
        let pin = raw.trim().to_owned();
        if pin.is_empty() {
            None
        } else {
            Some(pin)
        }
    }

    fn save_pin(dir: &Path, pin: &str) -> Result<(), String> {
        fs::write(dir.join(".lan-pin"), format!("{pin}\n"))
            .map_err(|e| format!("Failed to save PIN: {e}"))
    }

    fn write_keypair(dir: &Path, pub_key: &str, sec_key: &str) -> Result<(), String> {
        let sk_path = dir.join("id_ed25519");
        let pk_path = dir.join("id_ed25519.pub");
        fs::write(&sk_path, sec_key.as_bytes())
            .map_err(|e| format!("Failed to write {}: {e}", sk_path.display()))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&sk_path, fs::Permissions::from_mode(0o600));
        }
        fs::write(&pk_path, pub_key.as_bytes())
            .map_err(|e| format!("Failed to write {}: {e}", pk_path.display()))?;
        Ok(())
    }

    fn is_usable_lan_v4(addr: Ipv4Addr) -> bool {
        !addr.is_loopback() && !addr.is_link_local() && !addr.is_unspecified()
    }

    pub fn detect_lan_ip() -> String {
        // Query OS routing table without sending packets (UDP connect is local-only).
        for target in ["192.0.2.1:80", "8.8.8.8:80"] {
            if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
                if sock.connect(target).is_ok() {
                    if let Ok(local) = sock.local_addr() {
                        if let IpAddr::V4(v4) = local.ip() {
                            if is_usable_lan_v4(v4) {
                                return v4.to_string();
                            }
                        }
                    }
                }
            }
        }

        // Fallback for air-gapped LANs with no default gateway.
        let mut fallback_10: Option<Ipv4Addr> = None;
        let mut fallback_172: Option<Ipv4Addr> = None;
        let mut fallback_any: Option<Ipv4Addr> = None;
        for iface in default_net::get_interfaces() {
            for v4 in &iface.ipv4 {
                let addr = v4.addr;
                if !is_usable_lan_v4(addr) {
                    continue;
                }
                let o = addr.octets();
                if o[0] == 192 && o[1] == 168 {
                    return addr.to_string();
                }
                if fallback_10.is_none() && o[0] == 10 {
                    fallback_10 = Some(addr);
                } else if fallback_172.is_none() && o[0] == 172 && (16..=31).contains(&o[1]) {
                    fallback_172 = Some(addr);
                } else if fallback_any.is_none() {
                    fallback_any = Some(addr);
                }
            }
        }
        fallback_10
            .or(fallback_172)
            .or(fallback_any)
            .map(|ip| ip.to_string())
            .unwrap_or_else(|| "127.0.0.1".to_owned())
    }

    fn short_octet_for_ip(ip: &str) -> String {
        if let Ok(v4) = ip.parse::<Ipv4Addr>() {
            if is_usable_lan_v4(v4) {
                return v4.octets()[3].to_string();
            }
        }
        String::new()
    }

    fn find_server_binary(base_name: &str) -> Option<PathBuf> {
        let bin_name = if cfg!(windows) {
            format!("{base_name}.exe")
        } else {
            base_name.to_owned()
        };

        if let Ok(exe) = std::env::current_exe() {
            if let Some(exe_dir) = exe.parent() {
                let mut candidates = vec![
                    exe_dir.join(&bin_name),
                    exe_dir.join("lan-server").join(&bin_name),
                ];
                #[cfg(target_os = "macos")]
                {
                    candidates.push(exe_dir.join("../Resources/lan-server").join(&bin_name));
                    candidates.push(exe_dir.join("../Resources").join(&bin_name));
                }
                for path in candidates {
                    if path.is_file() {
                        return Some(path);
                    }
                }
            }
        }

        if let Ok(path_var) = std::env::var("PATH") {
            for dir in std::env::split_paths(&path_var) {
                let candidate = dir.join(&bin_name);
                if candidate.is_file() {
                    return Some(candidate);
                }
            }
        }

        None
    }

    fn cleanup_stale_pid(dir: &Path, base_name: &str) {
        let pid_path = dir.join(format!("{base_name}.pid"));
        let Ok(raw) = fs::read_to_string(&pid_path) else {
            return;
        };
        let _ = fs::remove_file(&pid_path);
        let Ok(pid) = raw.trim().parse::<u32>() else {
            return;
        };
        if pid == 0 {
            return;
        }
        #[cfg(unix)]
        {
            if let Ok(out) = Command::new("ps")
                .args(["-p", &pid.to_string(), "-o", "comm="])
                .output()
            {
                let comm = String::from_utf8_lossy(&out.stdout);
                if comm.contains(base_name) {
                    let _ = Command::new("kill").arg(pid.to_string()).status();
                    thread::sleep(Duration::from_millis(80));
                }
            }
        }
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x08000000;
            let expected = format!("{base_name}.exe");
            if let Ok(out) = Command::new("tasklist")
                .args(["/FI", &format!("PID eq {pid}"), "/NH"])
                .creation_flags(CREATE_NO_WINDOW)
                .output()
            {
                let line = String::from_utf8_lossy(&out.stdout).to_lowercase();
                if line.contains(&expected) {
                    let _ = Command::new("taskkill")
                        .args(["/PID", &pid.to_string(), "/F"])
                        .creation_flags(CREATE_NO_WINDOW)
                        .status();
                    thread::sleep(Duration::from_millis(80));
                }
            }
        }
    }

    fn stop_children_locked(state: &mut LanServerState) {
        if let Some(mut child) = state.hbbs.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
        if let Some(mut child) = state.hbbr.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
        state.running_lan_ip.clear();
        let dir = data_dir();
        let _ = fs::remove_file(dir.join("hbbs.pid"));
        let _ = fs::remove_file(dir.join("hbbr.pid"));
    }

    fn is_child_alive(slot: &mut Option<Child>) -> bool {
        if let Some(child) = slot.as_mut() {
            match child.try_wait() {
                Ok(None) => true,
                _ => {
                    *slot = None;
                    false
                }
            }
        } else {
            false
        }
    }

    fn tail_log_line(path: &Path) -> String {
        let Ok(content) = fs::read_to_string(path) else {
            return String::new();
        };
        content
            .lines()
            .rev()
            .find(|l| !l.trim().is_empty())
            .unwrap_or("")
            .trim()
            .to_owned()
    }

    fn spawn_binary(bin: &Path, args: &[&str], dir: &Path, log_name: &str) -> Result<Child, String> {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if let Ok(meta) = fs::metadata(bin) {
                let mode = meta.permissions().mode();
                if mode & 0o111 == 0 {
                    let _ = fs::set_permissions(bin, fs::Permissions::from_mode(mode | 0o755));
                }
            }
        }

        let log_path = dir.join(log_name);
        let stdout_file = File::create(&log_path)
            .map_err(|e| format!("Failed to open {}: {e}", log_path.display()))?;
        let stderr_file = stdout_file
            .try_clone()
            .map_err(|e| format!("Failed to clone log handle: {e}"))?;

        let mut cmd = Command::new(bin);
        cmd.args(args)
            .current_dir(dir)
            .stdin(Stdio::null())
            .stdout(Stdio::from(stdout_file))
            .stderr(Stdio::from(stderr_file));

        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x08000000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }

        cmd.spawn()
            .map_err(|e| format!("Failed to launch {}: {e}", bin.display()))
    }

    fn start_locked(state: &mut LanServerState, requested_pin: Option<String>) {
        ensure_atexit_registered();
        state.last_error.clear();

        let dir = data_dir();
        stop_children_locked(state);
        cleanup_stale_pid(&dir, "hbbs");
        cleanup_stale_pid(&dir, "hbbr");

        let pin = match requested_pin {
            Some(p) if !p.trim().is_empty() => p.trim().to_owned(),
            _ => {
                if !state.pin.is_empty() {
                    state.pin.clone()
                } else {
                    load_saved_pin(&dir).unwrap_or_else(generate_random_pin)
                }
            }
        };

        let (pub_key, sec_key) = crate::common::derive_lan_keypair_from_pin(&pin);
        if pub_key.is_empty() || sec_key.is_empty() {
            state.last_error = "Invalid PIN".to_owned();
            return;
        }
        if let Err(e) = save_pin(&dir, &pin) {
            state.last_error = e;
            return;
        }
        if let Err(e) = write_keypair(&dir, &pub_key, &sec_key) {
            state.last_error = e;
            return;
        }
        state.pin = pin;
        state.public_key = pub_key.clone();

        let Some(hbbs_bin) = find_server_binary("hbbs") else {
            state.last_error = "Bundled hbbs server binary not found".to_owned();
            return;
        };
        let Some(hbbr_bin) = find_server_binary("hbbr") else {
            state.last_error = "Bundled hbbr relay binary not found".to_owned();
            return;
        };

        let lan_ip = detect_lan_ip();
        let relay_arg = format!("{lan_ip}:21117");

        let hbbs_child = match spawn_binary(&hbbs_bin, &["-r", &relay_arg, "-k", "_"], &dir, "hbbs.log") {
            Ok(c) => c,
            Err(e) => {
                state.last_error = e;
                return;
            }
        };
        let hbbr_child = match spawn_binary(&hbbr_bin, &["-k", "_"], &dir, "hbbr.log") {
            Ok(c) => c,
            Err(e) => {
                let mut h = hbbs_child;
                let _ = h.kill();
                let _ = h.wait();
                state.last_error = e;
                return;
            }
        };

        let _ = fs::write(dir.join("hbbs.pid"), hbbs_child.id().to_string());
        let _ = fs::write(dir.join("hbbr.pid"), hbbr_child.id().to_string());
        state.hbbs = Some(hbbs_child);
        state.hbbr = Some(hbbr_child);
        state.running_lan_ip = lan_ip;

        // Give hbbs/hbbr a brief moment to bind ports before checking liveness and syncing local client.
        thread::sleep(Duration::from_millis(180));

        let hbbs_ok = is_child_alive(&mut state.hbbs);
        let hbbr_ok = is_child_alive(&mut state.hbbr);
        if !hbbs_ok || !hbbr_ok {
            let hbbs_err = tail_log_line(&dir.join("hbbs.log"));
            let hbbr_err = tail_log_line(&dir.join("hbbr.log"));
            stop_children_locked(state);
            state.client_synced = false;
            state.last_error = if !hbbs_ok && !hbbs_err.is_empty() {
                format!("hbbs exited: {hbbs_err}")
            } else if !hbbr_ok && !hbbr_err.is_empty() {
                format!("hbbr exited: {hbbr_err}")
            } else {
                "Server failed to start (ports 21115-21119 may already be in use)".to_owned()
            };
            log::error!("LAN controller start failed: {}", state.last_error);
            return;
        }

        crate::ui_interface::apply_lan_controller_client_config(&pub_key);
        state.client_synced = true;
        log::info!(
            "LAN controller server started (ip={}, pin_len={})",
            state.running_lan_ip,
            state.pin.len()
        );
    }

    fn build_status_json(state: &mut LanServerState, auto_restart_on_ip_change: bool) -> String {
        let dir = data_dir();
        if state.pin.is_empty() {
            if let Some(saved) = load_saved_pin(&dir) {
                let (pk, _) = crate::common::derive_lan_keypair_from_pin(&saved);
                state.pin = saved;
                state.public_key = pk;
            }
        }

        let detected_ip = detect_lan_ip();
        let mut hbbs_alive = is_child_alive(&mut state.hbbs);
        let mut hbbr_alive = is_child_alive(&mut state.hbbr);

        // If Wi-Fi / LAN IP changed while running, transparently restart hbbs with the new relay IP.
        if auto_restart_on_ip_change
            && hbbs_alive
            && hbbr_alive
            && detected_ip != "127.0.0.1"
            && !state.running_lan_ip.is_empty()
            && detected_ip != state.running_lan_ip
        {
            log::info!(
                "LAN controller IP changed from {} to {}, restarting local server",
                state.running_lan_ip,
                detected_ip
            );
            let current_pin = state.pin.clone();
            start_locked(state, Some(current_pin));
            hbbs_alive = is_child_alive(&mut state.hbbs);
            hbbr_alive = is_child_alive(&mut state.hbbr);
        }

        let running = hbbs_alive && hbbr_alive;
        let display_ip = if running && !state.running_lan_ip.is_empty() {
            state.running_lan_ip.clone()
        } else {
            detected_ip
        };
        let short_octet = short_octet_for_ip(&display_ip);

        json!({
            "running": running,
            "lan_ip": display_ip,
            "short_octet": short_octet,
            "pin": state.pin,
            "public_key": state.public_key,
            "hbbs_alive": hbbs_alive,
            "hbbr_alive": hbbr_alive,
            "client_synced": state.client_synced,
            "error": state.last_error,
        })
        .to_string()
    }

    pub fn handle_action(action: &str, arg: &str) -> String {
        let mut state = STATE.lock().unwrap();
        match action.trim() {
            "start" => {
                let req = if arg.trim().is_empty() {
                    None
                } else {
                    Some(arg.trim().to_owned())
                };
                start_locked(&mut state, req);
                build_status_json(&mut state, false)
            }
            "stop" => {
                stop_children_locked(&mut state);
                state.last_error.clear();
                build_status_json(&mut state, false)
            }
            "new_pin" => {
                let next_pin = if arg.trim().is_empty() {
                    generate_random_pin()
                } else {
                    arg.trim().to_owned()
                };
                start_locked(&mut state, Some(next_pin));
                build_status_json(&mut state, false)
            }
            "refresh_ip" => build_status_json(&mut state, true),
            _ => build_status_json(&mut state, true),
        }
    }

    pub fn stop_server() {
        if let Ok(mut state) = STATE.lock() {
            stop_children_locked(&mut state);
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn test_generate_random_pin_format() {
            for _ in 0..20 {
                let pin = generate_random_pin();
                assert_eq!(pin.len(), 6);
                assert!(pin.chars().all(|c| c.is_ascii_digit()));
                let n: u32 = pin.parse().unwrap();
                assert!((100_000..=999_999).contains(&n));
            }
        }

        #[test]
        fn test_pin_keypair_matches_known_vector() {
            let (pk, sk) = crate::common::derive_lan_keypair_from_pin("570616");
            assert_eq!(pk, "OFvLd7SxHN7W3QT6DHRiWPUVEBWx9U64G9+MEwKvk24=");
            assert!(!sk.is_empty());
        }
    }
}

#[cfg(any(target_os = "android", target_os = "ios"))]
mod imp {
    pub fn handle_action(_action: &str, _arg: &str) -> String {
        r#"{"running":false,"lan_ip":"","short_octet":"","pin":"","public_key":"","hbbs_alive":false,"hbbr_alive":false,"client_synced":false,"error":"Unsupported platform"}"#.to_owned()
    }

    pub fn stop_server() {}
}

pub use imp::{handle_action, stop_server};
