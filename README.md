# nine-lima

Hardened, admin-free Ubuntu VMs on macOS — with a contract that stops coding agents from
inventing their own Lima configuration.

[中文（廣東話）說明在下面](#廣東話)

## Quick start

```bash
git clone https://github.com/nine-ai-2046-1/nine-lima.git
cd nine-lima

./scripts/install-lima.sh          # once; admin-free, digest-pinned
./scripts/create-vm.sh my-vm       # template + VM + toolchain + verify, one command
export PATH="$HOME/.local/bin:$PATH"
limactl shell my-vm
```

What you get: Ubuntu with Node/npm/npx, Python 3 + pip, git, opencode, edge-tts, one
read-only window onto `~/lima-shared`, outbound-only networking, no host loopback.

## Documentation

| English | 廣東話 |
|---|---|
| [Functional](docs/en/functional.md) | [功能說明](docs/zh-hk/functional.md) |
| [User guide](docs/en/user-guide.md) | [用家指南](docs/zh-hk/user-guide.md) |
| [Developer guide](docs/en/developer-guide.md) | [開發者指南](docs/zh-hk/developer-guide.md) |
| [Server / guest setup](docs/en/server-setup.md) | [伺服器設定](docs/zh-hk/server-setup.md) |

## Agent skill

`skills/nine-lima/` is the contract. It tells an agent to run `scripts/create-vm.sh`,
forbid hand-authored YAML, and refuse to claim success without `verify-vm.sh` reporting
`0 failed`.

```bash
./scripts/install-skill.sh --link          # install into existing agent skill dirs
./scripts/install-skill.sh --list          # show target paths
./scripts/install-skill.sh --target opencode
```

Targets: opencode (`~/.config/opencode/skills`), Claude (`~/.claude/skills`), Cursor
(`~/.cursor/skills`), plus repo-local variants.

## Verify it yourself

```bash
./tests/self-verify.sh          # static guards: template, docs parity, PII, secrets
./scripts/verify-vm.sh my-vm    # runtime: posture, isolation, network, toolchain
```

`verify-vm.sh` prints one line per check ID and ends with
`RESULT: N passed, M failed, K warned`. Any FAIL means the VM is not ready.

## Security

- Default deny: `vz` driver, no bridged network, `hostLoopback: false`, one read-only mount,
  SSH bound to `127.0.0.1`.
- Pinned artefacts: Lima tarball per architecture, free-tts skill by commit + SHA256.
- Tamper-evident: a provenance marker plus live-config assertions catch post-creation edits.
- Audit: [English](security/2026-11-29-audit.en.md) · [廣東話](security/2026-11-29-audit.zh-hk.md)

Report vulnerabilities privately — see [SECURITY.md](SECURITY.md).

## Spec flow

OpenSpec change under `openspec/changes/nin-233-agent-skill/` (proposal, design, tasks, delta
specs for `agent-skill`, `documentation`, `security`). pstack gates: explore → spec → build →
verify → review, with raw evidence required at the verify gate.

## Unlocks

Writable output folder, host loopback, extra read-only mounts, rootless containers and more
resources are documented, explicitly approved unlocks — see
[User guide § Widening the boundary](docs/en/user-guide.md#widening-the-boundary-unlocks).
Never acceptable: writable home mount, bridged network, rootful containerd, `vmType: qemu`.

## License

MIT — see [LICENSE](LICENSE).

---

## 廣東話

喺 macOS 免 admin 開加固 Ubuntu VM，並且有一份合約唔准 coding agent 自創 Lima 設定。

```bash
git clone https://github.com/nine-ai-2046-1/nine-lima.git
cd nine-lima
./scripts/install-lima.sh        # 首次；免 admin，digest pin 住
./scripts/create-vm.sh my-vm     # 模板 + VM + 工具鏈 + 驗證，一條命令
export PATH="$HOME/.local/bin:$PATH"
limactl shell my-vm
```

- 文檔： [功能](docs/zh-hk/functional.md) · [用家](docs/zh-hk/user-guide.md) ·
  [開發者](docs/zh-hk/developer-guide.md) · [伺服器設定](docs/zh-hk/server-setup.md)
- Agent skill：`skills/nine-lima/`，用 `./scripts/install-skill.sh --link` 安裝。
- 驗證：`./tests/self-verify.sh`（靜態）＋ `./scripts/verify-vm.sh <vm>`（執行期，要 0 failed）。
- 安全：預設全封鎖（`vz`、無網橋、hostLoopback 關、單一唯讀掛載、SSH 只綁 127.0.0.1）。
- 審計：[English](security/2026-11-29-audit.en.md) · [廣東話](security/2026-11-29-audit.zh-hk.md)

預設唔准：writable home mount、bridged 網絡、rootful containerd、`vmType: qemu`。
