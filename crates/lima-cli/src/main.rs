//! lima-cli v2 — Rust orchestration layer only (NIN-783 batch 1,
//! NIN-782 ephemeral clone/pull/destroy).
//!
//! Arg parsing, JSON envelope (`lima-cli/1`), exit codes and shell-outs
//! live here. Hardened lifecycle logic stays in scripts/*.sh
//! (create-vm.sh / start-vm.sh / verify-vm.sh / proxy.sh are called,
//! never rewritten — owner decision 2026-12-20). Read-only verbs:
//! doctor, schema, list, status, logs, health, wait-ready. Ephemeral
//! verbs (NIN-782): clone-vm, pull, destroy. Other write verbs remain
//! batch 2 (see contract.json, `implemented: false`).

use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{IsTerminal, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const VERSION: &str = env!("CARGO_PKG_VERSION");
const CONTRACT_JSON: &str = include_str!("../../../agents/lima-cli/contract.json");

// Exit codes (contract.json is the source of truth; a test asserts parity).
#[allow(dead_code)] // LOCKED/NETWORK land with batch-2 locks/writes
mod exit {
    pub const OK: i32 = 0;
    pub const USAGE: i32 = 2;
    pub const PRECONDITION: i32 = 3;
    pub const NOT_FOUND: i32 = 4;
    pub const VALIDATION: i32 = 5;
    pub const LOCKED: i32 = 6;
    pub const TIMEOUT: i32 = 7;
    pub const OUTCOME_UNKNOWN: i32 = 8;
    pub const UNSUPPORTED: i32 = 9;
    pub const NETWORK: i32 = 10;
    pub const NO_VIRTUALIZATION_ENTITLEMENT: i32 = 11;
    pub const SECURITY_REFUSED: i32 = 12;
    pub const HEALTH_WARN: i32 = 13;
    pub const HEALTH_FAIL: i32 = 14;
}

fn exit_name(code: i32) -> &'static str {
    match code {
        0 => "OK",
        2 => "USAGE",
        3 => "PRECONDITION",
        4 => "NOT_FOUND",
        5 => "VALIDATION",
        6 => "LOCKED",
        7 => "TIMEOUT",
        8 => "OUTCOME_UNKNOWN",
        9 => "UNSUPPORTED",
        10 => "NETWORK",
        11 => "NO_VIRTUALIZATION_ENTITLEMENT",
        12 => "SECURITY_REFUSED",
        13 => "HEALTH_WARN",
        14 => "HEALTH_FAIL",
        _ => "OUTCOME_UNKNOWN",
    }
}

#[derive(Default, Debug)]
#[allow(dead_code)] // lock_timeout/dry_run/yes enforced in batch 2
struct Opts {
    json: bool,
    quiet: bool,
    timeout: u64,       // seconds, shell-out timeout
    lock_timeout: u64,  // accepted; enforced with locks in batch 2
    dry_run: bool,      // accepted; no-op for read-only verbs
    yes: bool,          // accepted; destructive gate is batch 2
    health: bool,
    timeout_set: bool,
    stop_source: bool,
    start: bool,
    reauth: bool,
    tailscale_key_file: Option<String>,
    tailscale_key_stdin: bool,
    force: bool,
    allow_base: bool,
    keep_tailscale: bool,
    no_pull: bool,
    confirm_name: Option<String>,
    pull_specs: Vec<String>,
    stage: Option<String>,
    lines: usize,
    interval: u64,
    positional: Vec<String>,
}

struct Outcome {
    code: i32,
    ok: bool,
    data: Value,
    error: Option<Value>,
    human: String,
}

impl Outcome {
    fn ok(data: Value, human: String) -> Self {
        Outcome { code: exit::OK, ok: true, data, error: None, human }
    }
    fn err(code: i32, message: impl Into<String>) -> Self {
        let message = message.into();
        Outcome {
            code,
            ok: false,
            data: Value::Null,
            error: Some(json!({"code": exit_name(code), "message": message.clone()})),
            human: format!("error[{}]: {}", exit_name(code), message),
        }
    }
    fn err_data(code: i32, message: impl Into<String>, data: Value) -> Self {
        let mut o = Outcome::err(code, message);
        o.data = data;
        o
    }
}

fn valid_vm_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && name.chars().next().is_some_and(|c| c.is_ascii_alphanumeric())
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/"))
}

fn lima_home() -> PathBuf {
    std::env::var_os("LIMA_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".lima"))
}

fn find_limactl() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("LIMA_CLI_LIMACTL") {
        let p = PathBuf::from(p);
        return if p.exists() { Some(p) } else { None };
    }
    let mut candidates = vec![home().join(".local/bin/limactl")];
    if let Some(path) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path) {
            candidates.push(dir.join("limactl"));
        }
    }
    candidates.into_iter().find(|p| p.exists())
}

struct RunOut {
    code: Option<i32>,
    stdout: String,
    stderr: String,
    timed_out: bool,
}

/// Run a command with argv (never a shell string) and a hard timeout.
fn run_timeout(bin: &Path, args: &[&str], timeout: Duration) -> std::io::Result<RunOut> {
    run_timeout_stdin(bin, args, timeout, None)
}

/// Like run_timeout, but optionally feeds bytes to the child's stdin.
/// Used only for the Tailscale reauth key: the secret travels on stdin,
/// never in argv, logs or the JSON envelope.
fn run_timeout_stdin(
    bin: &Path,
    args: &[&str],
    timeout: Duration,
    stdin_data: Option<&[u8]>,
) -> std::io::Result<RunOut> {
    let mut child = Command::new(bin)
        .args(args)
        .stdin(if stdin_data.is_some() { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    if let Some(data) = stdin_data {
        if let Some(mut stdin) = child.stdin.take() {
            let _ = stdin.write_all(data);
        }
    }
    let start = Instant::now();
    loop {
        match child.try_wait()? {
            Some(status) => {
                let mut stdout = String::new();
                let mut stderr = String::new();
                if let Some(mut s) = child.stdout.take() {
                    let _ = s.read_to_string(&mut stdout);
                }
                if let Some(mut s) = child.stderr.take() {
                    let _ = s.read_to_string(&mut stderr);
                }
                return Ok(RunOut { code: status.code(), stdout, stderr, timed_out: false });
            }
            None => {
                if start.elapsed() >= timeout {
                    let _ = child.kill();
                    let _ = child.wait();
                    return Ok(RunOut {
                        code: None,
                        stdout: String::new(),
                        stderr: String::new(),
                        timed_out: true,
                    });
                }
                std::thread::sleep(Duration::from_millis(25));
            }
        }
    }
}

fn entitlement_error(text: &str) -> bool {
    text.contains("VZErrorDomain")
        || text.to_lowercase().contains("virtualization entitlement")
        || text.contains("com.apple.security.virtualization")
}

#[derive(Clone)]
struct Instance {
    name: String,
    status: String,
}

fn list_instances(opts: &Opts) -> Result<Vec<Instance>, Outcome> {
    let limactl = find_limactl().ok_or_else(|| {
        Outcome::err(exit::PRECONDITION, "limactl not found; run lima-cli setup")
    })?;
    let out = run_timeout(
        &limactl,
        &["list", "--format", "{{.Name}}\t{{.Status}}"],
        Duration::from_secs(opts.timeout.max(1)),
    )
    .map_err(|e| Outcome::err(exit::OUTCOME_UNKNOWN, format!("limactl list failed: {e}")))?;
    if out.timed_out {
        return Err(Outcome::err(exit::TIMEOUT, "limactl list timed out"));
    }
    if out.code != Some(0) {
        if entitlement_error(&out.stderr) {
            return Err(Outcome::err(
                exit::NO_VIRTUALIZATION_ENTITLEMENT,
                "no virtualization entitlement (VZErrorDomain); run from Terminal/host runner",
            ));
        }
        return Err(Outcome::err(
            exit::OUTCOME_UNKNOWN,
            format!("limactl list exited {:?}: {}", out.code, out.stderr.trim()),
        ));
    }
    let mut instances = Vec::new();
    for line in out.stdout.lines() {
        let mut parts = line.splitn(2, '\t');
        if let (Some(name), Some(status)) = (parts.next(), parts.next()) {
            let name = name.trim();
            if valid_vm_name(name) {
                instances.push(Instance { name: name.to_string(), status: status.trim().to_string() });
            }
        }
    }
    Ok(instances)
}

fn instance_json(inst: &Instance) -> Value {
    let yaml = lima_home().join(&inst.name).join("lima.yaml");
    let template_sha = std::fs::read(&yaml).ok().map(|bytes| {
        let mut h = Sha256::new();
        h.update(&bytes);
        format!("{:x}", h.finalize())
    });
    json!({
        "name": inst.name,
        "status": inst.status,
        "template_sha": template_sha,
        // Batch 2 (meta marker + locks): unknown in batch 1, never guessed.
        "finalized": Value::Null,
        "golden": Value::Null,
        "locked_by": Value::Null,
    })
}

/// Run guest health; returns (exit_code, health_object_or_error_outcome).
fn run_health(opts: &Opts, name: &str, timeout_secs: u64) -> Result<(i32, Value), Outcome> {
    let instances = list_instances(opts)?;
    let inst = instances.iter().find(|i| i.name == name).ok_or_else(|| {
        Outcome::err(exit::NOT_FOUND, format!("VM '{name}' not found; see lima-cli list"))
    })?;
    if inst.status != "Running" {
        return Err(Outcome::err(
            exit::PRECONDITION,
            format!("VM '{name}' is {}, health needs Running", inst.status),
        ));
    }
    let limactl = find_limactl().unwrap();
    let epoch = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let epoch_s = epoch.to_string();
    let out = run_timeout(
        &limactl,
        &["shell", name, "--", "/usr/local/bin/nine-lima-health", "--json",
          "--host-epoch", &epoch_s],
        Duration::from_secs(timeout_secs.max(1)),
    )
    .map_err(|e| Outcome::err(exit::OUTCOME_UNKNOWN, format!("limactl shell failed: {e}")))?;
    if out.timed_out {
        return Err(Outcome::err(exit::TIMEOUT, format!("health for '{name}' timed out")));
    }
    if entitlement_error(&out.stderr) {
        return Err(Outcome::err(
            exit::NO_VIRTUALIZATION_ENTITLEMENT,
            "no virtualization entitlement (VZErrorDomain); run from Terminal/host runner",
        ));
    }
    let missing = out.code == Some(127)
        || (out.stderr.contains("nine-lima-health")
            && (out.stderr.contains("No such file") || out.stderr.contains("not found")));
    if missing {
        return Err(Outcome::err(
            exit::UNSUPPORTED,
            format!("VM '{name}' has no nine-lima-health (old image); recreate/reprovision to get health"),
        ));
    }
    let health: Value = serde_json::from_str(out.stdout.trim()).map_err(|_| {
        Outcome::err(
            exit::OUTCOME_UNKNOWN,
            format!("guest health output is not valid JSON (exit {:?})", out.code),
        )
    })?;
    if health.get("schema").and_then(Value::as_str) != Some("nine-lima-health/1") {
        return Err(Outcome::err(exit::OUTCOME_UNKNOWN, "guest health schema mismatch"));
    }
    let fail = health.pointer("/summary/fail").and_then(Value::as_u64).unwrap_or(0);
    let warn = health.pointer("/summary/warn").and_then(Value::as_u64).unwrap_or(0);
    let code = if fail > 0 {
        exit::HEALTH_FAIL
    } else if warn > 0 {
        exit::HEALTH_WARN
    } else {
        exit::OK
    };
    Ok((code, health))
}

fn health_summary(health: &Value) -> Value {
    json!({
        "ok": health.get("ok").cloned().unwrap_or(Value::Null),
        "warn": health.pointer("/summary/warn").cloned().unwrap_or(Value::Null),
        "fail": health.pointer("/summary/fail").cloned().unwrap_or(Value::Null),
        "freshness_age_hours": health.get("freshness_age_hours").cloned().unwrap_or(Value::Null),
        "checked_at": health.get("checked_at").cloned().unwrap_or(Value::Null),
    })
}

fn attach_health(opts: &Opts, inst: &Instance, obj: &mut Value) {
    if inst.status != "Running" {
        obj["health"] = Value::Null;
        obj["health_error"] = json!("PRECONDITION");
        return;
    }
    match run_health(opts, &inst.name, opts.timeout.min(10)) {
        Ok((_, health)) => obj["health"] = health_summary(&health),
        Err(o) => {
            obj["health"] = Value::Null;
            obj["health_error"] = json!(exit_name(o.code));
        }
    }
}

fn cmd_doctor(opts: &Opts) -> Outcome {
    let mut checks = Vec::new();
    let mut any_fail = false;
    let limactl = find_limactl();
    match &limactl {
        Some(p) => {
            let ver = run_timeout(p, &["--version"], Duration::from_secs(opts.timeout.max(1)))
                .ok()
                .map(|o| o.stdout.trim().to_string())
                .unwrap_or_default();
            checks.push(json!({"id":"limactl","status":"pass","detail":ver}));
        }
        None => {
            any_fail = true;
            checks.push(json!({"id":"limactl","status":"fail","detail":"not found; run lima-cli setup"}));
        }
    }
    for tool in ["ruby", "ssh"] {
        let found = std::env::var_os("PATH")
            .map(|path| std::env::split_paths(&path).any(|d| d.join(tool).exists()))
            .unwrap_or(false);
        if !found {
            any_fail = true;
        }
        checks.push(json!({"id":tool,"status":if found {"pass"} else {"fail"}}));
    }
    // Entitlement cannot be probed without starting a VM; report unknown,
    // never guess. exit 11 surfaces from real limactl calls instead.
    checks.push(json!({"id":"virtualization_entitlement","status":"unknown",
        "detail":"not probed in doctor; NO_VIRTUALIZATION_ENTITLEMENT (11) surfaces from limactl calls"}));
    checks.push(json!({"id":"os","status":"pass",
        "detail":format!("{} {}", std::env::consts::OS, std::env::consts::ARCH)}));
    let data = json!({"checks": checks, "version": VERSION});
    let human = checks.iter().map(|c| format!("{} {}", c["status"].as_str().unwrap_or("?"),
        c["id"].as_str().unwrap_or("?"))).collect::<Vec<_>>().join("\n");
    if any_fail {
        Outcome::err_data(exit::PRECONDITION, "doctor found failing checks", data)
    } else {
        Outcome::ok(data, human)
    }
}

fn cmd_schema(_opts: &Opts) -> Outcome {
    match serde_json::from_str::<Value>(CONTRACT_JSON) {
        Ok(contract) => Outcome::ok(
            json!({"contract": contract}),
            "lima-cli/1 contract (batch 1); use --json for the machine contract".into(),
        ),
        Err(e) => Outcome::err(exit::OUTCOME_UNKNOWN, format!("embedded contract invalid: {e}")),
    }
}

fn cmd_list(opts: &Opts) -> Outcome {
    match list_instances(opts) {
        Ok(instances) => {
            let mut arr = Vec::new();
            for inst in &instances {
                let mut obj = instance_json(inst);
                if opts.health {
                    attach_health(opts, inst, &mut obj);
                }
                arr.push(obj);
            }
            let human = instances.iter()
                .map(|i| format!("{}\t{}", i.name, i.status))
                .collect::<Vec<_>>().join("\n");
            Outcome::ok(json!({"instances": arr}), human)
        }
        Err(o) => o,
    }
}

fn need_name(opts: &Opts, verb: &str) -> Result<String, Outcome> {
    match opts.positional.first() {
        None => Err(Outcome::err(exit::USAGE, format!("{verb} requires NAME"))),
        Some(name) if !valid_vm_name(name) => Err(Outcome::err(
            exit::VALIDATION,
            format!("invalid VM name '{name}' (letters/digits/-/_ , max 64)"),
        )),
        Some(name) => Ok(name.clone()),
    }
}

fn cmd_status(opts: &Opts) -> Outcome {
    let name = match need_name(opts, "status") { Ok(n) => n, Err(o) => return o };
    match list_instances(opts) {
        Ok(instances) => match instances.iter().find(|i| i.name == name) {
            Some(inst) => {
                let mut obj = instance_json(inst);
                if opts.health {
                    attach_health(opts, inst, &mut obj);
                }
                let human = format!("{}\t{}", inst.name, inst.status);
                Outcome::ok(obj, human)
            }
            None => Outcome::err(exit::NOT_FOUND, format!("VM '{name}' not found; see lima-cli list")),
        },
        Err(o) => o,
    }
}

fn cmd_logs(opts: &Opts) -> Outcome {
    let name = match need_name(opts, "logs") { Ok(n) => n, Err(o) => return o };
    if let Some(stage) = &opts.stage {
        if stage.is_empty()
            || !stage.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_'))
            || stage.contains("..")
        {
            return Outcome::err(exit::VALIDATION, "invalid --stage (no path separators)");
        }
    }
    let dir = lima_home().join(&name);
    if !dir.is_dir() {
        return Outcome::err(exit::NOT_FOUND, format!("VM '{name}' not found; see lima-cli list"));
    }
    let mut files: Vec<PathBuf> = std::fs::read_dir(&dir)
        .map(|rd| rd.filter_map(|e| e.ok().map(|e| e.path()))
            .filter(|p| p.extension().is_some_and(|x| x == "log"))
            .collect())
        .unwrap_or_default();
    files.sort();
    if let Some(stage) = &opts.stage {
        files.retain(|p| p.file_name().is_some_and(|n| n.to_string_lossy().contains(stage.as_str())));
    }
    // Defence in depth: only files directly inside the instance dir.
    files.retain(|p| p.parent() == Some(dir.as_path()));
    let mut logs = Vec::new();
    let mut human = String::new();
    for f in &files {
        let text = std::fs::read_to_string(f).unwrap_or_default();
        let lines: Vec<&str> = text.lines().collect();
        let tail: Vec<&str> = lines.iter().rev().take(opts.lines).rev().cloned().collect();
        human.push_str(&tail.join("\n"));
        human.push('\n');
        logs.push(json!({
            "file": f.file_name().map(|n| n.to_string_lossy().to_string()),
            "lines": tail,
        }));
    }
    Outcome::ok(json!({"name": name, "logs": logs}), human.trim_end().to_string())
}

fn cmd_health(opts: &Opts) -> Outcome {
    let name = match need_name(opts, "health") { Ok(n) => n, Err(o) => return o };
    match run_health(opts, &name, opts.timeout) {
        Ok((code, health)) => {
            let s = &health["summary"];
            let human = format!(
                "health {name}: pass={} warn={} fail={} skip={} (health PASS != security verification; use verify-vm)",
                s["pass"], s["warn"], s["fail"], s["skip"]);
            let data = json!({"name": name, "health": health});
            if code == exit::HEALTH_FAIL {
                Outcome::err_data(code, format!("health fail for '{name}'"), data)
            } else {
                // HEALTH_WARN: exit 13 but ok stays true (owner decision).
                Outcome { code, ok: true, data, error: None, human }
            }
        }
        Err(o) => o,
    }
}

fn cmd_wait_ready(opts: &Opts) -> Outcome {
    let name = match need_name(opts, "wait-ready") { Ok(n) => n, Err(o) => return o };
    let deadline = Instant::now() + Duration::from_secs(opts.timeout.max(1));
    let mut attempts = 0u64;
    let mut last: Option<Value> = None;
    loop {
        attempts += 1;
        let remaining = deadline.saturating_duration_since(Instant::now()).as_secs();
        match run_health(opts, &name, remaining.clamp(1, 15)) {
            Ok((code, health)) => {
                let ready = health.get("ok").and_then(Value::as_bool) == Some(true);
                last = Some(health);
                if ready {
                    return Outcome::ok(
                        json!({"name": name, "ready": true, "attempts": attempts,
                               "health": last}),
                        format!("{name} ready (health ok, exit {code})"),
                    );
                }
            }
            Err(o) => {
                // Terminal conditions do not heal by waiting.
                if matches!(o.code, exit::NOT_FOUND | exit::UNSUPPORTED
                    | exit::NO_VIRTUALIZATION_ENTITLEMENT | exit::VALIDATION) {
                    return o;
                }
                if !opts.quiet {
                    eprintln!("{}", json!({"event":"wait-ready","name":name,
                        "attempt":attempts,"error":exit_name(o.code)}));
                }
            }
        }
        if Instant::now() >= deadline {
            return Outcome::err_data(
                exit::TIMEOUT,
                format!("'{name}' not ready within {}s", opts.timeout),
                json!({"name": name, "ready": false, "attempts": attempts, "health": last}),
            );
        }
        std::thread::sleep(Duration::from_secs(opts.interval.max(1))
            .min(deadline.saturating_duration_since(Instant::now())));
    }
}

// ---------------------------------------------------------------------------
// NIN-782 ephemeral verbs: clone-vm / pull / destroy.
//
// Clone semantics (owner v2, 2026-12-20): restore the whole instance under
// a new name. Storage, OpenCode context and gh/linear tokens travel with
// the clone; there is NO identity reset and NO secret scrubbing. The only
// divergence is Tailscale, via the one-shot first-boot --reauth narrow
// gate (clone-source marker + nine_clone_reauth param, NeedsLogin/Stopped
// only, logout before any new key, funnel/serve stay reset).
// ---------------------------------------------------------------------------

fn shared_home() -> PathBuf {
    std::env::var_os("LIMA_CLI_SHARED_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join("lima-shared"))
}

fn clone_source_marker(name: &str) -> PathBuf {
    lima_home().join(name).join("nine-lima-clone-source")
}

fn shared_clone_marker(name: &str) -> PathBuf {
    shared_home().join(".instances").join(format!("{name}.clone-source"))
}

fn base_marker(name: &str) -> PathBuf {
    lima_home().join(name).join("nine-lima-base")
}

fn epoch_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// Run limactl argv; map timeout/entitlement/non-zero to an Outcome error.
/// `redact` (the reauth key) is scrubbed from any surfaced stderr.
fn limactl_run(
    _opts: &Opts,
    args: &[&str],
    timeout_secs: u64,
    stdin_data: Option<&[u8]>,
    redact: Option<&str>,
) -> Result<RunOut, Outcome> {
    let limactl = find_limactl().ok_or_else(|| {
        Outcome::err(exit::PRECONDITION, "limactl not found; run lima-cli setup")
    })?;
    let out = run_timeout_stdin(
        &limactl,
        args,
        Duration::from_secs(timeout_secs.max(1)),
        stdin_data,
    )
    .map_err(|e| Outcome::err(exit::OUTCOME_UNKNOWN, format!("limactl {} failed: {e}", args[0])))?;
    if out.timed_out {
        return Err(Outcome::err(
            exit::TIMEOUT,
            format!("limactl {} timed out after {timeout_secs}s", args[0]),
        ));
    }
    if out.code != Some(0) {
        if entitlement_error(&out.stderr) {
            return Err(Outcome::err(
                exit::NO_VIRTUALIZATION_ENTITLEMENT,
                "no virtualization entitlement (VZErrorDomain); run from Terminal/host runner",
            ));
        }
        let mut detail = out.stderr.trim().to_string();
        if let Some(secret) = redact {
            if !secret.is_empty() {
                detail = detail.replace(secret, "<redacted>");
            }
        }
        detail.truncate(500);
        return Err(Outcome::err(
            exit::OUTCOME_UNKNOWN,
            format!("limactl {} exited {:?}: {}", args[0], out.code, detail),
        ));
    }
    Ok(out)
}

/// Confirmation gate: --yes/--force/--confirm-name bypass; otherwise an
/// interactive TTY prompt; non-interactive without a bypass is refused.
fn confirm(opts: &Opts, name: &str, action: &str) -> Result<(), Outcome> {
    if opts.yes || opts.force || opts.confirm_name.as_deref() == Some(name) {
        return Ok(());
    }
    if let Some(given) = &opts.confirm_name {
        return Err(Outcome::err(
            exit::VALIDATION,
            format!("--confirm-name '{given}' does not match '{name}'; refusing to {action}"),
        ));
    }
    if std::io::stdin().is_terminal() && !opts.json {
        eprint!("{action} '{name}'? type the VM name to confirm: ");
        let mut line = String::new();
        let _ = std::io::stdin().read_line(&mut line);
        if line.trim() == name {
            return Ok(());
        }
        return Err(Outcome::err(exit::PRECONDITION, format!("confirmation did not match '{name}'; aborted")));
    }
    Err(Outcome::err(
        exit::PRECONDITION,
        format!("refusing to {action} '{name}' non-interactively; pass --confirm-name {name} (or --yes)"),
    ))
}

fn read_reauth_key(opts: &Opts) -> Result<Option<String>, Outcome> {
    if opts.tailscale_key_file.is_some() && opts.tailscale_key_stdin {
        return Err(Outcome::err(
            exit::USAGE,
            "--tailscale-auth-key-file and --tailscale-auth-key-stdin are mutually exclusive",
        ));
    }
    let raw = if let Some(path) = &opts.tailscale_key_file {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if let Ok(meta) = std::fs::metadata(path) {
                if meta.permissions().mode() & 0o077 != 0 {
                    return Err(Outcome::err(
                        exit::SECURITY_REFUSED,
                        format!("tailscale key file '{path}' is group/other accessible; chmod 600 it first"),
                    ));
                }
            }
        }
        Some(std::fs::read_to_string(path).map_err(|e| {
            Outcome::err(exit::NOT_FOUND, format!("cannot read tailscale key file '{path}': {e}"))
        })?)
    } else if opts.tailscale_key_stdin {
        let mut buf = String::new();
        std::io::stdin().read_to_string(&mut buf).map_err(|e| {
            Outcome::err(exit::OUTCOME_UNKNOWN, format!("reading tailscale key from stdin failed: {e}"))
        })?;
        Some(buf)
    } else {
        None
    };
    match raw {
        None => Ok(None),
        Some(text) => {
            let key = text.trim().to_string();
            if key.is_empty()
                || key.len() > 4096
                || !key.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
            {
                return Err(Outcome::err(
                    exit::VALIDATION,
                    "tailscale auth key is empty or has invalid characters (key redacted)",
                ));
            }
            Ok(Some(key))
        }
    }
}

fn cmd_clone_vm(opts: &Opts) -> Outcome {
    let (src, dst) = match (opts.positional.first(), opts.positional.get(1)) {
        (Some(s), Some(d)) if opts.positional.len() == 2 => (s.clone(), d.clone()),
        _ => return Outcome::err(exit::USAGE, "clone-vm requires SRC DST"),
    };
    if src.is_empty() || dst.is_empty() {
        return Outcome::err(exit::VALIDATION, "warning: empty VM name; clone-vm SRC DST needs two non-empty names");
    }
    if src == dst {
        return Outcome::err(
            exit::VALIDATION,
            format!("warning: SRC and DST are both '{src}'; refusing to clone a VM onto itself, pick a new DST name"),
        );
    }
    for name in [&src, &dst] {
        if !valid_vm_name(name) {
            return Outcome::err(exit::VALIDATION, format!("invalid VM name '{name}' (letters/digits/-/_ , max 64)"));
        }
    }
    if (opts.tailscale_key_file.is_some() || opts.tailscale_key_stdin) && !opts.reauth {
        return Outcome::err(exit::USAGE, "a tailscale key requires --reauth (clone first-boot narrow gate)");
    }
    let key = match read_reauth_key(opts) {
        Ok(k) => k,
        Err(o) => return o,
    };
    // Single preflight list; no automatic collision hunting (owner v2).
    let instances = match list_instances(opts) {
        Ok(v) => v,
        Err(o) => return o,
    };
    let source = match instances.iter().find(|i| i.name == src) {
        Some(i) => i.clone(),
        None => {
            return Outcome::err(
                exit::NOT_FOUND,
                format!("source VM '{src}' not found; run lima-cli list and pick an existing SRC"),
            )
        }
    };
    if instances.iter().any(|i| i.name == dst) {
        return Outcome::err(
            exit::PRECONDITION,
            format!("destination '{dst}' already exists; refusing to overwrite, pick another DST name (lima-cli list)"),
        );
    }
    let start = opts.start || opts.reauth;
    let mut planned = vec![format!("limactl clone {src} {dst}")];
    if source.status == "Running" {
        if !opts.stop_source {
            return Outcome::err(
                exit::PRECONDITION,
                format!("source '{src}' is Running; Lima cannot clone a running VM. Stop it first or pass --stop-source"),
            );
        }
        planned.insert(0, format!("limactl stop {src}"));
    }
    if start {
        planned.push(if opts.reauth {
            format!("limactl start {dst} --set .param.nine_clone_reauth=true")
        } else {
            format!("limactl start {dst}")
        });
    }
    if opts.dry_run {
        return Outcome::ok(
            json!({"source": src, "destination": dst, "dry_run": true, "planned": planned}),
            format!("dry-run clone-vm {src} -> {dst}: {}", planned.join("; ")),
        );
    }
    let mut stopped_source = false;
    if source.status == "Running" {
        if let Err(o) = confirm(opts, &src, "stop source VM for cloning") {
            return o;
        }
        if let Err(o) = limactl_run(opts, &["stop", &src], opts.timeout.max(60), None, None) {
            return o;
        }
        stopped_source = true;
    }
    if let Err(o) = limactl_run(opts, &["clone", &src, &dst, "--tty=false"], opts.timeout.max(120), None, None) {
        return o;
    }
    // One-shot reauth markers: canonical host marker in the instance dir
    // (owner-approved path) plus a guest-visible twin on the read-only
    // lima-shared mount (the guest cannot see ~/.lima/<name>). The guest
    // root provision requires BOTH the param and the shared marker, and
    // records consumption guest-side so a leftover marker cannot replay.
    let marker_body = format!("source={src}\ndestination={dst}\ncloned_at_epoch={}\n", epoch_secs());
    let marker = clone_source_marker(&dst);
    let shared_marker = shared_clone_marker(&dst);
    for path in [&marker, &shared_marker] {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        if let Err(e) = std::fs::write(path, &marker_body) {
            return Outcome::err_data(
                exit::OUTCOME_UNKNOWN,
                format!("clone created but writing clone-source marker {} failed: {e}", path.display()),
                json!({"source": src, "destination": dst, "cloned": true, "started": false}),
            );
        }
    }
    let mut started = false;
    let mut reauth_state = if opts.reauth { "pending-start" } else { "not-requested" };
    if start {
        let boot_timeout = if opts.timeout_set { opts.timeout } else { 1800 };
        let start_args: Vec<&str> = if opts.reauth {
            vec!["start", &dst, "--tty=false", "--set", ".param.nine_clone_reauth=true"]
        } else {
            vec!["start", &dst, "--tty=false"]
        };
        if let Err(o) = limactl_run(opts, &start_args, boot_timeout, None, key.as_deref()) {
            let mut o = o;
            o.data = json!({"source": src, "destination": dst, "cloned": true, "started": false,
                            "reauth": {"requested": opts.reauth, "state": "start-failed"}});
            return o;
        }
        started = true;
        if opts.reauth {
            match &key {
                None => reauth_state = "pending-key",
                Some(key) => {
                    // Key on stdin only; argv carries no secret. The guest
                    // helper re-checks pending+marker+BackendState itself.
                    let handoff = limactl_run(
                        opts,
                        &["shell", &dst, "--", "sudo", "-n",
                          "/usr/local/sbin/nine-lima-tailscale-auth", "--reauth"],
                        opts.timeout.max(90),
                        Some(key.as_bytes()),
                        Some(key),
                    );
                    match handoff {
                        Ok(_) => {
                            reauth_state = "done";
                            let _ = std::fs::remove_file(&marker);
                            let _ = std::fs::remove_file(&shared_marker);
                        }
                        Err(o) => {
                            let mut o = o;
                            o.data = json!({"source": src, "destination": dst, "cloned": true,
                                            "started": true,
                                            "reauth": {"requested": true, "state": "key-handoff-failed",
                                                       "note": "markers retained; guest may be NeedsLogin after logout"}});
                            return o;
                        }
                    }
                }
            }
        }
    }
    let data = json!({
        "source": src, "destination": dst, "source_status": source.status,
        "stopped_source": stopped_source, "cloned": true, "started": started,
        "clone_source_marker": marker.display().to_string(),
        "reauth": {"requested": opts.reauth, "state": reauth_state},
        "identity": "restored-as-is (storage/OpenCode/gh/linear kept; no identity reset)",
    });
    let human = format!(
        "cloned {src} -> {dst}{} (reauth: {reauth_state}); storage and logins kept, Tailscale is the only divergence",
        if started { ", started" } else { "" }
    );
    Outcome::ok(data, human)
}

fn valid_guest_path(path: &str) -> bool {
    !path.is_empty()
        && (path.starts_with('/') || path.starts_with("~/"))
        && !path.contains('\n')
        && !path.split('/').any(|part| part == "..")
}

fn pull_one(opts: &Opts, name: &str, guest: &str, host: &str) -> Result<Value, Outcome> {
    if !valid_guest_path(guest) {
        return Err(Outcome::err(
            exit::VALIDATION,
            format!("invalid guest path '{guest}' (absolute or ~/..., no ..)"),
        ));
    }
    let host_path = Path::new(host);
    if host_path.exists() && !opts.force {
        return Err(Outcome::err(
            exit::PRECONDITION,
            format!("host path '{host}' already exists; refusing to overwrite (pass --force to replace)"),
        ));
    }
    if let Some(parent) = host_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent).map_err(|e| {
                Outcome::err(exit::OUTCOME_UNKNOWN, format!("cannot create host dir {}: {e}", parent.display()))
            })?;
        }
    }
    let source = format!("{name}:{guest}");
    limactl_run(opts, &["copy", "-r", &source, host], opts.timeout.max(300), None, None)?;
    Ok(json!({"guest": guest, "host": host}))
}

fn cmd_pull(opts: &Opts) -> Outcome {
    let name = match need_name(opts, "pull") { Ok(n) => n, Err(o) => return o };
    let (guest, host) = match (opts.positional.get(1), opts.positional.get(2)) {
        (Some(g), Some(h)) if opts.positional.len() == 3 => (g.clone(), h.clone()),
        _ => return Outcome::err(exit::USAGE, "pull requires NAME GUEST_PATH HOST_PATH"),
    };
    match list_instances(opts) {
        Ok(instances) => {
            match instances.iter().find(|i| i.name == name) {
                None => return Outcome::err(exit::NOT_FOUND, format!("VM '{name}' not found; see lima-cli list")),
                Some(inst) if inst.status != "Running" => {
                    return Outcome::err(
                        exit::PRECONDITION,
                        format!("VM '{name}' is {}; pull needs Running (limactl copy goes over SSH)", inst.status),
                    )
                }
                _ => {}
            }
        }
        Err(o) => return o,
    }
    if opts.dry_run {
        return Outcome::ok(
            json!({"name": name, "dry_run": true, "planned": [format!("limactl copy -r {name}:{guest} {host}")]}),
            format!("dry-run pull {name}:{guest} -> {host}"),
        );
    }
    match pull_one(opts, &name, &guest, &host) {
        Ok(pulled) => Outcome::ok(
            json!({"name": name, "pulled": [pulled]}),
            format!("pulled {name}:{guest} -> {host}"),
        ),
        Err(o) => o,
    }
}

fn cmd_destroy(opts: &Opts) -> Outcome {
    let name = match need_name(opts, "destroy") { Ok(n) => n, Err(o) => return o };
    if opts.positional.len() != 1 {
        return Outcome::err(exit::USAGE, "destroy requires exactly one NAME");
    }
    if opts.no_pull && !opts.pull_specs.is_empty() {
        return Outcome::err(exit::USAGE, "--no-pull and --pull/--keep are mutually exclusive");
    }
    if !opts.no_pull && opts.pull_specs.is_empty() {
        return Outcome::err(
            exit::PRECONDITION,
            "destroy would discard everything in the VM; pass --pull GUEST_PATH=HOST_PATH (repeatable) to keep results, or --no-pull to confirm discarding",
        );
    }
    let instances = match list_instances(opts) {
        Ok(v) => v,
        Err(o) => return o,
    };
    let inst = match instances.iter().find(|i| i.name == name) {
        Some(i) => i.clone(),
        None => return Outcome::err(exit::NOT_FOUND, format!("VM '{name}' not found; see lima-cli list")),
    };
    if base_marker(&name).exists() && !opts.allow_base {
        return Outcome::err(
            exit::SECURITY_REFUSED,
            format!("'{name}' carries the nine-lima-base marker (ephemeral mother); refusing to destroy without --allow-base"),
        );
    }
    if inst.status != "Running" && !opts.keep_tailscale {
        return Outcome::err(
            exit::PRECONDITION,
            format!("VM '{name}' is {}; tailscale logout needs a running guest. Start it first, or pass --keep-tailscale to accept a possible dead tailnet node", inst.status),
        );
    }
    let mut pulls: Vec<(String, String)> = Vec::new();
    for spec in &opts.pull_specs {
        match spec.split_once('=') {
            Some((g, h)) if valid_guest_path(g) && !h.is_empty() => pulls.push((g.to_string(), h.to_string())),
            _ => {
                return Outcome::err(
                    exit::VALIDATION,
                    format!("invalid --pull '{spec}' (want GUEST_PATH=HOST_PATH, guest absolute or ~/...)"),
                )
            }
        }
    }
    if opts.dry_run {
        let mut planned: Vec<String> = pulls.iter().map(|(g, h)| format!("limactl copy -r {name}:{g} {h}")).collect();
        if !opts.keep_tailscale {
            planned.push(format!("limactl shell {name} -- tailscale logout"));
        }
        planned.push(format!("limactl delete {name}"));
        return Outcome::ok(
            json!({"name": name, "dry_run": true, "planned": planned}),
            format!("dry-run destroy {name}: {}", planned.join("; ")),
        );
    }
    if let Err(o) = confirm(opts, &name, "destroy VM") {
        return o;
    }
    // 1) Pull results out before anything destructive.
    let mut pulled = Vec::new();
    for (guest, host) in &pulls {
        match pull_one(opts, &name, guest, host) {
            Ok(v) => pulled.push(v),
            Err(o) => return o,
        }
    }
    // 2) Tailscale logout so no dead node stays on the tailnet.
    let mut tailscale = "kept";
    if !opts.keep_tailscale {
        match limactl_run(opts, &["shell", &name, "--", "tailscale", "logout"], opts.timeout.max(60), None, None) {
            Ok(_) => tailscale = "logged-out",
            Err(o) => {
                let msg = o.error.as_ref()
                    .and_then(|e| e.get("message"))
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_lowercase();
                if msg.contains("not logged in") || msg.contains("needslogin") {
                    tailscale = "already-logged-out";
                } else {
                    let mut o = o;
                    o.data = json!({"name": name, "destroyed": false, "pulled": pulled,
                                    "tailscale": "logout-failed",
                                    "note": "destroy aborted; fix logout or pass --keep-tailscale"});
                    return o;
                }
            }
        }
    }
    // 3) Stop (if needed) and delete.
    if inst.status == "Running" {
        if let Err(o) = limactl_run(opts, &["stop", &name], opts.timeout.max(60), None, None) {
            return o;
        }
    }
    if let Err(o) = limactl_run(opts, &["delete", "--tty=false", &name], opts.timeout.max(120), None, None) {
        return o;
    }
    let _ = std::fs::remove_file(shared_clone_marker(&name));
    Outcome::ok(
        json!({"name": name, "destroyed": true, "pulled": pulled, "tailscale": tailscale,
               "base_marker": base_marker(&name).exists()}),
        format!("destroyed {name} (pulled {} path(s), tailscale: {tailscale})", pulled.len()),
    )
}


fn parse_args(args: &[String]) -> Result<(String, Opts), Outcome> {
    // Secret / security-field guardrail first, before any dispatch.
    for a in args {
        if a == "--tailscale-auth-key" || a.starts_with("--tailscale-auth-key=") {
            return Err(Outcome::err(
                exit::SECURITY_REFUSED,
                "argv secrets are refused; use --tailscale-auth-key-file or --tailscale-auth-key-stdin",
            ));
        }
        if a == "--set" || a.starts_with("--set=") || a.starts_with("--mount")
            || a == "--network" || a.starts_with("--network=")
        {
            return Err(Outcome::err(
                exit::SECURITY_REFUSED,
                format!("security-field override refused: {}", a.split('=').next().unwrap_or(a)),
            ));
        }
    }
    let mut opts = Opts { timeout: 30, lock_timeout: 30, lines: 100, interval: 5, ..Default::default() };
    let mut verb: Option<String> = None;
    let mut i = 0;
    let mut timeout_set = false;
    while i < args.len() {
        let a = &args[i];
        let (flag, inline_val) = match a.split_once('=') {
            Some((f, v)) if f.starts_with("--") => (f.to_string(), Some(v.to_string())),
            _ => (a.clone(), None),
        };
        let mut take_val = |opts: &Opts, i: &mut usize| -> Result<String, Outcome> {
            let _ = opts;
            if let Some(v) = &inline_val {
                return Ok(v.clone());
            }
            *i += 1;
            args.get(*i).cloned().ok_or_else(|| {
                Outcome::err(exit::USAGE, format!("{flag} requires a value"))
            })
        };
        match flag.as_str() {
            "--json" => opts.json = true,
            "--quiet" => opts.quiet = true,
            "--dry-run" => opts.dry_run = true,
            "--yes" => opts.yes = true,
            "--health" => opts.health = true,
            "--version" | "-v" => {
                if verb.is_none() {
                    verb = Some("version".into());
                } else {
                    return Err(Outcome::err(exit::USAGE, "--version takes no verb"));
                }
            }
            "--timeout" => {
                let v = take_val(&opts, &mut i)?;
                opts.timeout = v.parse().map_err(|_| {
                    Outcome::err(exit::USAGE, "--timeout requires SECONDS (integer)")
                })?;
                timeout_set = true;
                opts.timeout_set = true;
            }
            "--lock-timeout" => {
                let v = take_val(&opts, &mut i)?;
                opts.lock_timeout = v.parse().map_err(|_| {
                    Outcome::err(exit::USAGE, "--lock-timeout requires SECONDS (integer)")
                })?;
            }
            "--interval" => {
                let v = take_val(&opts, &mut i)?;
                opts.interval = v.parse().map_err(|_| {
                    Outcome::err(exit::USAGE, "--interval requires SECONDS (integer)")
                })?;
            }
            "--lines" => {
                let v = take_val(&opts, &mut i)?;
                opts.lines = v.parse().map_err(|_| {
                    Outcome::err(exit::USAGE, "--lines requires an integer")
                })?;
            }
            "--stage" => opts.stage = Some(take_val(&opts, &mut i)?),
            "--stop-source" => opts.stop_source = true,
            "--start" => opts.start = true,
            "--reauth" => opts.reauth = true,
            "--tailscale-auth-key-file" => opts.tailscale_key_file = Some(take_val(&opts, &mut i)?),
            "--tailscale-auth-key-stdin" => opts.tailscale_key_stdin = true,
            "--force" => opts.force = true,
            "--allow-base" => opts.allow_base = true,
            "--keep-tailscale" => opts.keep_tailscale = true,
            "--no-pull" => opts.no_pull = true,
            "--confirm-name" => opts.confirm_name = Some(take_val(&opts, &mut i)?),
            "--pull" | "--keep" => {
                let v = take_val(&opts, &mut i)?;
                opts.pull_specs.push(v);
            }
            "--help" | "-h" => {
                if verb.is_none() {
                    verb = Some("help".into());
                }
            }
            _ if flag.starts_with('-') => {
                return Err(Outcome::err(exit::USAGE, format!("unknown flag: {flag}")));
            }
            _ => {
                if verb.is_none() {
                    verb = Some(a.clone());
                } else {
                    opts.positional.push(a.clone());
                }
            }
        }
        i += 1;
    }
    let verb = verb.unwrap_or_else(|| "help".into());
    if verb == "wait-ready" && !timeout_set {
        opts.timeout = 300;
    }
    Ok((verb, opts))
}

const HELP: &str = "\
lima-cli v2 (Rust orchestration layer)
usage: lima-cli [--json] <verb> [args]
  doctor                     host checks (limactl/ruby/ssh)
  schema                     print lima-cli/1 machine contract
  list [--health]            list VMs (--health opt-in, slower)
  status NAME [--health]     one VM
  logs NAME [--stage S] [--lines N]
  health NAME                guest nine-lima-health (2-5s, read-only)
  wait-ready NAME [--timeout S] [--interval S]
  clone-vm SRC DST [--stop-source] [--start] [--reauth
           [--tailscale-auth-key-file F | --tailscale-auth-key-stdin]]
  pull NAME GUEST_PATH HOST_PATH [--force]
  destroy NAME (--pull GUEST=HOST ... | --no-pull)
           [--confirm-name NAME | --yes] [--allow-base] [--keep-tailscale]
global: --json --quiet --timeout S --lock-timeout S --dry-run --yes --version
exit: 0 OK 2 USAGE 3 PRECONDITION 4 NOT_FOUND 5 VALIDATION 6 LOCKED
      7 TIMEOUT 8 OUTCOME_UNKNOWN 9 UNSUPPORTED 10 NETWORK
      11 NO_VIRTUALIZATION_ENTITLEMENT 12 SECURITY_REFUSED
      13 HEALTH_WARN 14 HEALTH_FAIL";

fn main() {
    let started = Instant::now();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let json_requested = args.iter().any(|a| a == "--json");
    let (verb, outcome, opts_json, opts_quiet) = match parse_args(&args) {
        Ok((verb, opts)) => {
            let outcome = match verb.as_str() {
                "doctor" => cmd_doctor(&opts),
                "schema" => cmd_schema(&opts),
                "list" => cmd_list(&opts),
                "status" => cmd_status(&opts),
                "logs" => cmd_logs(&opts),
                "health" => cmd_health(&opts),
                "wait-ready" => cmd_wait_ready(&opts),
                "clone-vm" => cmd_clone_vm(&opts),
                "pull" => cmd_pull(&opts),
                "destroy" => cmd_destroy(&opts),
                "version" => Outcome::ok(
                    json!({"version": VERSION}),
                    format!("lima-cli {VERSION} (rust orchestration, batch 1)"),
                ),
                "help" => Outcome::ok(json!({"help": HELP}), HELP.to_string()),
                other => Outcome::err(
                    exit::USAGE,
                    format!("unknown or not-yet-implemented verb '{other}' (doctor/schema/list/status/logs/health/wait-ready/clone-vm/pull/destroy)"),
                ),
            };
            let (j, q) = (opts.json, opts.quiet);
            (verb, outcome, j, q)
        }
        Err(o) => ("unknown".to_string(), o, json_requested, false),
    };
    let duration_ms = started.elapsed().as_millis() as u64;
    if opts_json {
        let envelope = json!({
            "schema": "lima-cli/1",
            "ok": outcome.ok,
            "command": verb,
            "exit_code": outcome.code,
            "data": outcome.data,
            "error": outcome.error,
            "duration_ms": duration_ms,
            "timing": {"duration_ms": duration_ms},
        });
        println!("{}", serde_json::to_string(&envelope).unwrap());
    } else if !opts_quiet || !outcome.ok {
        if outcome.ok || outcome.code == exit::HEALTH_WARN {
            if !outcome.human.is_empty() {
                println!("{}", outcome.human);
            }
        } else {
            eprintln!("{}", outcome.human);
        }
    }
    std::process::exit(outcome.code);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vm_name_validation() {
        assert!(valid_vm_name("my-vm_1"));
        assert!(!valid_vm_name("../etc"));
        assert!(!valid_vm_name("-rf"));
        assert!(!valid_vm_name("a b"));
        assert!(!valid_vm_name(""));
    }

    #[test]
    fn secret_argv_refused() {
        let args = vec!["health".into(), "x".into(), "--tailscale-auth-key".into(), "k".into()];
        assert_eq!(parse_args(&args).unwrap_err().code, exit::SECURITY_REFUSED);
        let args = vec!["list".into(), "--mount=/tmp:/tmp".into()];
        assert_eq!(parse_args(&args).unwrap_err().code, exit::SECURITY_REFUSED);
    }

    #[test]
    fn contract_exit_codes_match() {
        let contract: Value = serde_json::from_str(CONTRACT_JSON).unwrap();
        for entry in contract["exit_codes"].as_array().unwrap() {
            let code = entry["code"].as_i64().unwrap() as i32;
            assert_eq!(exit_name(code), entry["name"].as_str().unwrap());
        }
        assert_eq!(contract["schema"], "lima-cli/1");
    }

    #[test]
    fn unknown_flag_is_usage() {
        let args = vec!["list".into(), "--bogus".into()];
        assert_eq!(parse_args(&args).unwrap_err().code, exit::USAGE);
    }
}
