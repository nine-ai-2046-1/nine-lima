//! NIN-782 ephemeral verbs: stub limactl only (no VM, no Tailscale node).
//! The stub is stateful via $HOME/instances.tsv and logs every argv line
//! to calls.log so ordering (pull/logout before delete, stop before
//! clone) and secret hygiene (key never in argv) can be asserted.
use serde_json::Value;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Command;

fn stub(tag: &str, instances: &[(&str, &str)]) -> (PathBuf, PathBuf) {
    let dir = std::env::temp_dir().join(format!(
        "lima-cli-ephemeral-{}-{}",
        std::process::id(),
        tag.replace(|c: char| !c.is_alphanumeric(), "_")
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(dir.join("home/.lima")).unwrap();
    let mut tsv = String::new();
    for (name, status) in instances {
        tsv.push_str(&format!("{name}\t{status}\n"));
        fs::create_dir_all(dir.join(format!("home/.lima/{name}"))).unwrap();
    }
    fs::write(dir.join("home/instances.tsv"), tsv).unwrap();
    let script = r#"#!/bin/bash
echo "$*" >> "$HOME/calls.log"
case "$1" in
  --version) echo 'limactl version 2.3.0' ;;
  list) cat "$HOME/instances.tsv" ;;
  stop|start)
    name="$2"
    status=Stopped; [ "$1" = start ] && status=Running
    awk -v n="$name" -v s="$status" 'BEGIN{FS=OFS="\t"} $1==n{$2=s} {print}' \
      "$HOME/instances.tsv" > "$HOME/instances.tsv.tmp"
    mv "$HOME/instances.tsv.tmp" "$HOME/instances.tsv" ;;
  clone)
    mkdir -p "$HOME/.lima/$3"
    printf '%s\tStopped\n' "$3" >> "$HOME/instances.tsv" ;;
  copy)
    # copy -r NAME:GUEST HOST
    mkdir -p "$(dirname "$4")"
    echo pulled > "$4" ;;
  shell)
    if [ "$4" = tailscale ]; then
      if [ -e "$HOME/fail-logout" ]; then echo 'logout boom' >&2; exit 1; fi
      echo logged-out
    else
      cat > "$HOME/key-stdin.txt"
      echo reauth-ok
    fi ;;
  delete)
    name="${@: -1}"
    awk -v n="$name" 'BEGIN{FS=OFS="\t"} $1!=n {print}' \
      "$HOME/instances.tsv" > "$HOME/instances.tsv.tmp"
    mv "$HOME/instances.tsv.tmp" "$HOME/instances.tsv"
    rm -rf "$HOME/.lima/$name" ;;
esac
"#;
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
        .stdin(std::process::Stdio::null())
        .output()
        .unwrap();
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let value: Value = serde_json::from_str(stdout.trim()).unwrap_or(Value::Null);
    (out.status.code().unwrap_or(-1), value, stdout)
}

fn calls(dir: &PathBuf) -> String {
    fs::read_to_string(dir.join("home/calls.log")).unwrap_or_default()
}

fn pos(haystack: &str, needle: &str) -> usize {
    haystack.find(needle).unwrap_or_else(|| panic!("missing '{needle}' in calls:\n{haystack}"))
}

#[test]
fn clone_preflight_refusals() {
    let (dir, limactl) = stub("preflight", &[("base", "Stopped"), ("taken", "Stopped")]);
    // empty / same name: warning + abort
    let (rc, env, _) = run(&dir, &limactl, &["clone-vm", "", "new1", "--json"]);
    assert_eq!(rc, 5);
    assert!(env["error"]["message"].as_str().unwrap().contains("empty"));
    let (rc, env, _) = run(&dir, &limactl, &["clone-vm", "base", "base", "--json"]);
    assert_eq!(rc, 5);
    assert!(env["error"]["message"].as_str().unwrap().contains("warning"));
    // SRC missing / DST exists
    let (rc, env, _) = run(&dir, &limactl, &["clone-vm", "ghost", "new1", "--json"]);
    assert_eq!(rc, 4);
    assert!(env["error"]["message"].as_str().unwrap().contains("lima-cli list"));
    let (rc, _, _) = run(&dir, &limactl, &["clone-vm", "base", "taken", "--json"]);
    assert_eq!(rc, 3);
    assert!(!calls(&dir).contains("clone base"), "no clone on preflight refusal");
}

#[test]
fn clone_running_source_and_markers() {
    let (dir, limactl) = stub("running", &[("base", "Running")]);
    let (rc, env, _) = run(&dir, &limactl, &["clone-vm", "base", "job1", "--json"]);
    assert_eq!(rc, 3);
    assert!(env["error"]["message"].as_str().unwrap().contains("--stop-source"));
    // --stop-source still needs confirmation non-interactively
    let (rc, _, _) = run(&dir, &limactl, &["clone-vm", "base", "job1", "--stop-source", "--json"]);
    assert_eq!(rc, 3);
    let (rc, env, _) = run(
        &dir, &limactl,
        &["clone-vm", "base", "job1", "--stop-source", "--yes", "--json"],
    );
    assert_eq!(rc, 0, "{env}");
    assert_eq!(env["schema"], "lima-cli/1");
    assert_eq!(env["data"]["stopped_source"], true);
    let log = calls(&dir);
    assert!(pos(&log, "stop base") < pos(&log, "clone base job1"));
    let marker = fs::read_to_string(dir.join("home/.lima/job1/nine-lima-clone-source")).unwrap();
    assert!(marker.contains("source=base"), "{marker}");
    assert!(dir.join("home/lima-shared/.instances/job1.clone-source").exists());
}

#[test]
fn clone_reauth_key_via_stdin_only() {
    let (dir, limactl) = stub("reauth", &[("base", "Stopped")]);
    let key_file = dir.join("key.txt");
    fs::write(&key_file, "tskey-fake-123\n").unwrap();
    fs::set_permissions(&key_file, fs::Permissions::from_mode(0o600)).unwrap();
    let (rc, env, stdout) = run(
        &dir, &limactl,
        &["clone-vm", "base", "job2", "--reauth",
          "--tailscale-auth-key-file", key_file.to_str().unwrap(), "--json"],
    );
    assert_eq!(rc, 0, "{env}");
    assert_eq!(env["data"]["reauth"]["state"], "done");
    assert_eq!(env["data"]["started"], true);
    let log = calls(&dir);
    assert!(pos(&log, "clone base job2") < pos(&log, "start job2"));
    assert!(log.contains("--set .param.nine_clone_reauth=true"), "{log}");
    assert!(pos(&log, "start job2") < pos(&log, "shell job2"));
    // secret hygiene: key reached guest stdin, never argv/log/envelope
    assert_eq!(fs::read_to_string(dir.join("home/key-stdin.txt")).unwrap(), "tskey-fake-123");
    assert!(!log.contains("tskey-fake-123"));
    assert!(!stdout.contains("tskey-fake-123"));
    // one-shot: markers consumed/removed after successful reauth
    assert!(!dir.join("home/.lima/job2/nine-lima-clone-source").exists());
    assert!(!dir.join("home/lima-shared/.instances/job2.clone-source").exists());
}

#[test]
fn clone_reauth_without_key_stays_pending() {
    let (dir, limactl) = stub("pending", &[("base", "Stopped")]);
    let (rc, env, _) = run(&dir, &limactl, &["clone-vm", "base", "job3", "--reauth", "--json"]);
    assert_eq!(rc, 0, "{env}");
    assert_eq!(env["data"]["reauth"]["state"], "pending-key");
    assert!(dir.join("home/.lima/job3/nine-lima-clone-source").exists());
    // key without --reauth is a usage error; argv key is security-refused
    let (rc, _, _) = run(&dir, &limactl, &["clone-vm", "base", "job4", "--tailscale-auth-key-stdin", "--json"]);
    assert_eq!(rc, 2);
    let (rc, _, _) = run(&dir, &limactl, &["clone-vm", "base", "job4", "--tailscale-auth-key", "x", "--json"]);
    assert_eq!(rc, 12);
    // world-readable key file refused
    let key_file = dir.join("key2.txt");
    fs::write(&key_file, "tskey-fake-456\n").unwrap();
    fs::set_permissions(&key_file, fs::Permissions::from_mode(0o644)).unwrap();
    let (rc, _, _) = run(
        &dir, &limactl,
        &["clone-vm", "base", "job4", "--reauth",
          "--tailscale-auth-key-file", key_file.to_str().unwrap(), "--json"],
    );
    assert_eq!(rc, 12);
}

#[test]
fn pull_verb_and_overwrite_guard() {
    let (dir, limactl) = stub("pull", &[("job", "Running"), ("off", "Stopped")]);
    let host = dir.join("out/result.txt");
    let (rc, env, _) = run(
        &dir, &limactl,
        &["pull", "job", "~/work/result.txt", host.to_str().unwrap(), "--json"],
    );
    assert_eq!(rc, 0, "{env}");
    assert_eq!(fs::read_to_string(&host).unwrap().trim(), "pulled");
    assert!(calls(&dir).contains("copy -r job:~/work/result.txt"));
    // overwrite refused without --force; stopped VM refused; traversal refused
    assert_eq!(run(&dir, &limactl, &["pull", "job", "~/a", host.to_str().unwrap(), "--json"]).0, 3);
    assert_eq!(run(&dir, &limactl, &["pull", "off", "~/a", dir.join("x").to_str().unwrap(), "--json"]).0, 3);
    assert_eq!(run(&dir, &limactl, &["pull", "job", "~/../etc/passwd", dir.join("y").to_str().unwrap(), "--json"]).0, 5);
}

#[test]
fn destroy_gates_and_ordering() {
    let (dir, limactl) = stub("destroy", &[("job", "Running"), ("mother", "Running")]);
    fs::write(dir.join("home/.lima/mother/nine-lima-base"), "base\n").unwrap();
    // base marker refusal
    let (rc, env, _) = run(&dir, &limactl, &["destroy", "mother", "--no-pull", "--yes", "--json"]);
    assert_eq!(rc, 12);
    assert!(env["error"]["message"].as_str().unwrap().contains("nine-lima-base"));
    // must choose pull or --no-pull
    assert_eq!(run(&dir, &limactl, &["destroy", "job", "--yes", "--json"]).0, 3);
    // non-interactive without confirmation refused
    assert_eq!(run(&dir, &limactl, &["destroy", "job", "--no-pull", "--json"]).0, 3);
    // wrong confirm-name refused
    assert_eq!(
        run(&dir, &limactl, &["destroy", "job", "--no-pull", "--confirm-name", "nope", "--json"]).0,
        5
    );
    assert!(!calls(&dir).contains("delete"), "nothing deleted behind gates");
    // happy path: pull -> logout -> stop -> delete
    let host = dir.join("kept/result.txt");
    let spec = format!("~/work/result.txt={}", host.display());
    let (rc, env, _) = run(
        &dir, &limactl,
        &["destroy", "job", "--pull", &spec, "--confirm-name", "job", "--json"],
    );
    assert_eq!(rc, 0, "{env}");
    assert_eq!(env["data"]["destroyed"], true);
    assert_eq!(env["data"]["tailscale"], "logged-out");
    assert!(host.exists());
    let log = calls(&dir);
    assert!(pos(&log, "copy -r job:") < pos(&log, "shell job -- tailscale logout"));
    assert!(pos(&log, "shell job -- tailscale logout") < pos(&log, "delete --tty=false job"));
}

#[test]
fn destroy_logout_failure_aborts_and_stopped_rules() {
    let (dir, limactl) = stub("logoutfail", &[("job", "Running"), ("off", "Stopped")]);
    fs::write(dir.join("home/fail-logout"), "").unwrap();
    let (rc, env, _) = run(&dir, &limactl, &["destroy", "job", "--no-pull", "--yes", "--json"]);
    assert_ne!(rc, 0);
    assert_eq!(env["data"]["destroyed"], false);
    assert!(!calls(&dir).contains("delete"), "logout failure must abort destroy");
    // stopped VM: logout impossible -> refuse unless --keep-tailscale
    let (rc, _, _) = run(&dir, &limactl, &["destroy", "off", "--no-pull", "--yes", "--json"]);
    assert_eq!(rc, 3);
    let (rc, env, _) = run(
        &dir, &limactl,
        &["destroy", "off", "--no-pull", "--keep-tailscale", "--yes", "--json"],
    );
    assert_eq!(rc, 0, "{env}");
    assert_eq!(env["data"]["tailscale"], "kept");
}

#[test]
fn dry_run_mutates_nothing() {
    let (dir, limactl) = stub("dryrun", &[("base", "Stopped"), ("job", "Running")]);
    let (rc, env, _) = run(&dir, &limactl, &["clone-vm", "base", "job9", "--dry-run", "--json"]);
    assert_eq!(rc, 0);
    assert_eq!(env["data"]["dry_run"], true);
    let (rc, env, _) = run(&dir, &limactl, &["destroy", "job", "--no-pull", "--dry-run", "--json"]);
    assert_eq!(rc, 0);
    assert_eq!(env["data"]["dry_run"], true);
    let log = calls(&dir);
    assert!(!log.contains("clone base") && !log.contains("delete"), "{log}");
}
