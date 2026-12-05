#!/usr/bin/env bash
# ====================================================================
# nine-lima — one-line macOS installer (no Admin / no sudo required)
#
# Usage:
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/nine-ai-2046-1/nine-lima/main/install.sh)"
#
# Environment overrides (optional):
#   NINE_LIMA_HOME      Source checkout directory (default: ~/.local/share/nine-lima-src)
#   NINE_LIMA_REPO_URL  Git repository URL (default: https://github.com/nine-ai-2046-1/nine-lima.git)
#   NINE_LIMA_BRANCH    Git branch to track (default: main)
# ====================================================================
set -euo pipefail

CALLER_PATH="${PATH:-}"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: nine-lima supports macOS (Darwin) only; detected $(uname -s)" >&2
  exit 1
fi

ARCH="$(uname -m)"
case "$ARCH" in
  arm64|x86_64) ;;
  *)
    echo "ERROR: unsupported macOS architecture '${ARCH}' (expected arm64 or x86_64)" >&2
    exit 1
    ;;
esac

if [ "$(id -u)" -eq 0 ]; then
  echo "ERROR: do not run install.sh with sudo/root — nine-lima installs into ~/.local without Admin privileges" >&2
  exit 1
fi

if ! command -v git >/dev/null 2>&1; then
  echo "ERROR: git is required (run: xcode-select --install)" >&2
  exit 1
fi

REPO_SLUG="nine-ai-2046-1/nine-lima"
DEFAULT_REPO_URL="https://github.com/${REPO_SLUG}.git"
REPO_URL="${NINE_LIMA_REPO_URL:-$DEFAULT_REPO_URL}"
REPO_BRANCH="${NINE_LIMA_BRANCH:-main}"

resolve_local_checkout() {
  local src="${BASH_SOURCE[0]:-}"
  [ -n "$src" ] && [ -f "$src" ] || return 1
  local dir
  dir="$(cd "$(dirname "$src")" 2>/dev/null && pwd -P)" || return 1
  if [ -f "$dir/bin/lima-cli" ] && [ -f "$dir/templates/hardened.yaml" ] && [ -f "$dir/scripts/build-and-deploy.sh" ]; then
    printf '%s\n' "$dir"
    return 0
  fi
  return 1
}

clone_or_update_repo() {
  local target_dir="$1"
  mkdir -p "$(dirname "$target_dir")"

  if [ -d "$target_dir/.git" ]; then
    echo "==> Updating nine-lima checkout at $target_dir (branch: $REPO_BRANCH)"
    if GIT_TERMINAL_PROMPT=0 git -C "$target_dir" fetch origin "$REPO_BRANCH" >/dev/null 2>&1; then
      git -C "$target_dir" checkout -q "$REPO_BRANCH" 2>/dev/null || true
      GIT_TERMINAL_PROMPT=0 git -C "$target_dir" pull --ff-only origin "$REPO_BRANCH"
      return 0
    fi
    if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
      git -c credential.helper='!gh auth git-credential' -C "$target_dir" fetch origin "$REPO_BRANCH"
      git -C "$target_dir" checkout -q "$REPO_BRANCH" 2>/dev/null || true
      git -c credential.helper='!gh auth git-credential' -C "$target_dir" pull --ff-only origin "$REPO_BRANCH"
      return 0
    fi
    echo "ERROR: failed to update existing checkout at $target_dir" >&2
    echo "  Authenticate GitHub CLI ('gh auth login') or configure git credentials for $REPO_URL" >&2
    exit 1
  fi

  if [ -e "$target_dir" ]; then
    echo "ERROR: $target_dir already exists and is not a git checkout; remove it or set NINE_LIMA_HOME" >&2
    exit 1
  fi

  echo "==> Cloning nine-lima ($REPO_BRANCH) into $target_dir"
  if GIT_TERMINAL_PROMPT=0 git clone --branch "$REPO_BRANCH" "$REPO_URL" "$target_dir" 2>/dev/null; then
    return 0
  fi
  rm -rf "$target_dir"

  if [ "$REPO_URL" = "$DEFAULT_REPO_URL" ] && command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    echo "==> HTTPS clone required authentication; falling back to authenticated 'gh repo clone'"
    gh repo clone "$REPO_SLUG" "$target_dir" -- --branch "$REPO_BRANCH"
    return 0
  fi

  echo "ERROR: unable to clone $REPO_URL (branch: $REPO_BRANCH)" >&2
  echo "  If nine-ai-2046-1/nine-lima is private, authenticate first with:" >&2
  echo "    gh auth login" >&2
  echo "  or configure HTTPS/SSH git credentials and re-run install.sh." >&2
  exit 1
}

CHECKOUT_DIR=""
if [ -n "${NINE_LIMA_HOME:-}" ]; then
  CHECKOUT_DIR="$NINE_LIMA_HOME"
  clone_or_update_repo "$CHECKOUT_DIR"
elif CHECKOUT_DIR="$(resolve_local_checkout)"; then
  echo "==> Using existing local checkout: $CHECKOUT_DIR"
else
  CHECKOUT_DIR="$HOME/.local/share/nine-lima-src"
  clone_or_update_repo "$CHECKOUT_DIR"
fi

echo "==> Running lima-cli setup"
bash "$CHECKOUT_DIR/bin/lima-cli" setup

echo
case ":${CALLER_PATH}:" in
  *":$HOME/.local/bin:"*)
    echo "✅ PATH check: $HOME/.local/bin is already on PATH"
    ;;
  *)
    echo "⚠️  Add ~/.local/bin to your shell PATH before running lima-cli:"
    echo "   echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc && source ~/.zshrc"
    ;;
esac

cat <<'EOF'

Next steps:
  cd <your-project>
  lima-cli create-vm          # create & finalize a hardened VM (add --proxy PORT if using a host proxy)
  lima-cli start-vm           # nine-lima start (marker → ensure → converge → sync-env)
  lima-cli start|stop|shell|list   # thin limactl front door; start is NOT start-vm
  lima-cli verify-vm          # verify runtime privilege lockdown, freshness, network & mounts

lima-cli start only runs limactl start. Policy start remains lima-cli start-vm.
Official lima is unchanged: lima stop still does not stop a VM.
EOF
