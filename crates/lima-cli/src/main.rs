//! lima-cli v2 — Rust orchestration layer only (NIN-783, batch 1).
//!
//! Arg parsing, JSON envelope (`lima-cli/1`), exit codes and shell-outs
//! live here. Hardened lifecycle logic stays in scripts/*.sh
//! (create-vm.sh / start-vm.sh / verify-vm.sh / proxy.sh are called,
//! never rewritten — owner decision 2026-12-20). Batch 1 implements the
//! read-only verbs: doctor, schema, list, status, logs, health,
//! wait-ready. Write/destructive verbs are batch 2 (see contract.json,
//! `implemented: false`).

use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::Read;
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
    let mut child = Command::new(bin)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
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
lima-cli v2 (Rust orchestration layer, batch 1 read-only verbs)
usage: lima-cli [--json] <verb> [args]
  doctor                     host checks (limactl/ruby/ssh)
  schema                     print lima-cli/1 machine contract
  list [--health]            list VMs (--health opt-in, slower)
  status NAME [--health]     one VM
  logs NAME [--stage S] [--lines N]
  health NAME                guest nine-lima-health (2-5s, read-only)
  wait-ready NAME [--timeout S] [--interval S]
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
                "version" => Outcome::ok(
                    json!({"version": VERSION}),
                    format!("lima-cli {VERSION} (rust orchestration, batch 1)"),
                ),
                "help" => Outcome::ok(json!({"help": HELP}), HELP.to_string()),
                other => Outcome::err(
                    exit::USAGE,
                    format!("unknown or not-yet-implemented verb '{other}' (batch 1: doctor/schema/list/status/logs/health/wait-ready)"),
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
