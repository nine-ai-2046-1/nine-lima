//! Black-box tests with a stub limactl (no VM, no entitlement needed).
use serde_json::Value;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Command;

fn stub(mode: &str) -> (PathBuf, PathBuf) {
    let dir = std::env::temp_dir().join(format!(
        "lima-cli-test-{}-{}",
        std::process::id(),
        mode.replace(|c: char| !c.is_alphanumeric(), "_")
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(dir.join("home/.lima/vm1")).unwrap();
    fs::write(dir.join("home/.lima/vm1/lima.yaml"), "vmType: vz\n").unwrap();
    fs::write(dir.join("home/.lima/vm1/ha.stdout.log"), "line1\nline2\n").unwrap();
    let health = match mode {
        "pass" => r#"{"schema":"nine-lima-health/1","ok":true,"vm":"vm1","checked_at":"2026-12-20T00:00:00Z","checks":[],"summary":{"pass":9,"warn":0,"fail":0,"skip":1},"freshness_age_hours":1.0}"#,
        "warn" => r#"{"schema":"nine-lima-health/1","ok":true,"vm":"vm1","checked_at":"2026-12-20T00:00:00Z","checks":[],"summary":{"pass":8,"warn":1,"fail":0,"skip":1},"freshness_age_hours":200.0}"#,
        "fail" => r#"{"schema":"nine-lima-health/1","ok":false,"vm":"vm1","checked_at":"2026-12-20T00:00:00Z","checks":[],"summary":{"pass":7,"warn":0,"fail":1,"skip":1},"freshness_age_hours":1.0}"#,
        "garbage" => "not json at all",
        _ => "",
    };
    let shell_body = match mode {
        "missing" => "echo 'limactl shell: /usr/local/bin/nine-lima-health: No such file or directory' >&2; exit 127".to_string(),
        "slow" => "sleep 5".to_string(),
        _ => format!("printf '%s\\n' '{health}'"),
    };
    let status = if mode == "stopped" { "Stopped" } else { "Running" };
    let script = format!(
        "#!/bin/bash\necho \"$*\" >> \"{}/calls.log\"\ncase \"$1\" in\n  --version) echo 'limactl version 2.3.0' ;;\n  list) printf 'vm1\\t{status}\\n' ;;\n  shell) {shell_body} ;;\nesac\n",
        dir.display()
    );
    let limactl = dir.join("limactl");
    fs::write(&limactl, script).unwrap();
    fs::set_permissions(&limactl, fs::Permissions::from_mode(0o755)).unwrap();
    (dir, limactl)
}

fn run(dir: &PathBuf, limactl: &PathBuf, args: &[&str]) -> (i32, Value, String) {
    let out = Command::new(env!("CARGO_BIN_EXE_lima-cli"))
        .args(args)
        .env("HOME", dir.join("home"))
        .env("LIMA_CLI_LIMACTL", limactl)
        .output()
        .unwrap();
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let value: Value = serde_json::from_str(stdout.trim()).unwrap_or(Value::Null);
    (out.status.code().unwrap_or(-1), value, stdout)
}

#[test]
fn health_exit_codes_and_envelope() {
    for (mode, code, ok) in [("pass", 0, true), ("warn", 13, true), ("fail", 14, false)] {
        let (dir, limactl) = stub(mode);
        let (rc, env, _) = run(&dir, &limactl, &["health", "vm1", "--json"]);
        assert_eq!(rc, code, "mode {mode}");
        assert_eq!(env["schema"], "lima-cli/1");
        assert_eq!(env["ok"], ok, "mode {mode}");
        assert_eq!(env["exit_code"], code);
        assert_eq!(env["data"]["health"]["schema"], "nine-lima-health/1");
    }
}

#[test]
fn health_error_paths() {
    let (dir, limactl) = stub("missing");
    assert_eq!(run(&dir, &limactl, &["health", "vm1", "--json"]).0, 9);
    let (dir, limactl) = stub("stopped");
    assert_eq!(run(&dir, &limactl, &["health", "vm1", "--json"]).0, 3);
    let (dir, limactl) = stub("pass");
    assert_eq!(run(&dir, &limactl, &["health", "nope", "--json"]).0, 4);
    let (dir, limactl) = stub("garbage");
    assert_eq!(run(&dir, &limactl, &["health", "vm1", "--json"]).0, 8);
    let (dir, limactl) = stub("slow");
    assert_eq!(run(&dir, &limactl, &["health", "vm1", "--json", "--timeout", "1"]).0, 7);
    let (dir, limactl) = stub("pass");
    assert_eq!(run(&dir, &limactl, &["health", "../etc", "--json"]).0, 5);
}

#[test]
fn list_status_health_opt_in() {
    let (dir, limactl) = stub("warn");
    let (rc, env, _) = run(&dir, &limactl, &["list", "--json"]);
    assert_eq!(rc, 0);
    assert!(env["data"]["instances"][0].get("health").is_none());
    let calls = fs::read_to_string(dir.join("calls.log")).unwrap();
    assert!(!calls.contains("shell"), "list must not shell by default: {calls}");

    let (rc, env, _) = run(&dir, &limactl, &["status", "vm1", "--json", "--health"]);
    assert_eq!(rc, 0);
    assert_eq!(env["data"]["health"]["warn"], 1);
    assert_eq!(env["data"]["health"]["freshness_age_hours"], 200.0);
}

#[test]
fn schema_matches_contract_file() {
    let (dir, limactl) = stub("pass");
    let (rc, env, _) = run(&dir, &limactl, &["schema", "--json"]);
    assert_eq!(rc, 0);
    let contract: Value = serde_json::from_str(
        &fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../agents/lima-cli/contract.json"
        ))
        .unwrap(),
    )
    .unwrap();
    assert_eq!(env["data"]["contract"], contract);
}

#[test]
fn secret_argv_and_usage() {
    let (dir, limactl) = stub("pass");
    let (rc, env, _) = run(&dir, &limactl, &["list", "--json", "--tailscale-auth-key", "x"]);
    assert_eq!(rc, 12);
    assert_eq!(env["error"]["code"], "SECURITY_REFUSED");
    assert!(env["error"]["message"].as_str().unwrap().contains("--tailscale-auth-key-file"));
    assert_eq!(run(&dir, &limactl, &["bogus-verb", "--json"]).0, 2);
}

#[test]
fn logs_and_wait_ready() {
    let (dir, limactl) = stub("pass");
    let (rc, env, _) = run(&dir, &limactl, &["logs", "vm1", "--json", "--lines", "1"]);
    assert_eq!(rc, 0);
    assert_eq!(env["data"]["logs"][0]["lines"][0], "line2");
    assert_eq!(run(&dir, &limactl, &["logs", "vm1", "--json", "--stage", "../x"]).0, 5);
    let (rc, env, _) = run(&dir, &limactl, &["wait-ready", "vm1", "--json", "--timeout", "5"]);
    assert_eq!(rc, 0);
    assert_eq!(env["data"]["ready"], true);
}
