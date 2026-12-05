#!/usr/bin/env bash
# NIN-392 host-sensitive path check.
#
# The 2026-12-05 vm-1 replay failed HOST_PATH_CHECK whenever host $PWD
# existed in the guest, including the virtiofs mount parent, the allowlisted
# share, and /tmp. .ssh/.config under the mount parent were absent.
# This test keeps a copy of that existence check so the harness still
# reproduces the false positive, then runs the verify-vm.sh functions.
# No Lima VM, no network, no credentials.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/scripts/verify-vm.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }

[ -f "$SRC" ] || fail "missing $SRC"

extracted="$(awk '
  /^# NIN392-HOST-PATH-BEGIN$/ { collecting = 1; next }
  /^# NIN392-HOST-PATH-END$/ { collecting = 0; next }
  collecting { print }
' "$SRC")"
[ -n "$extracted" ] || fail "host-sensitive path functions were not found in verify-vm.sh"
# shellcheck disable=SC1090
eval "$extracted"
declare -F host_sensitive_paths_absent >/dev/null \
  || fail "failed to load host_sensitive_paths_absent"
declare -F host_pwd_exposes_unlisted_host_data >/dev/null \
  || fail "failed to load host_pwd_exposes_unlisted_host_data"
declare -F host_sensitive_probe_script >/dev/null \
  || fail "failed to load host_sensitive_probe_script"

# Guest tree shaped like the vm-1 virtiofs layout. Paths are real directories
# under $WORK so [ -e ] is the guest's view, not the operator's home.
TREE="$WORK/guest"
PARENT="$TREE/Users/magicfuture"
SHARE="$PARENT/lima-shared"
mkdir -p "$SHARE" "$TREE/tmp" "$TREE/my project"
: > "$TREE/tmp/guest-file"

BIN="$WORK/bin"
mkdir -p "$BIN"
MOUNT_TABLE="$WORK/mounts"
VIRTIO_TARGETS="$WORK/virtio-targets"
cat > "$BIN/findmnt" << 'EOF'
#!/usr/bin/env bash
# Longest-prefix mount table. Lines are: <mount-point>\t<fstype>
set -euo pipefail
args=" $* "
if [[ "$args" == *" -rn "* ]]; then
  if [ -f "${NIN392_VIRTIO_TARGETS:?}" ]; then
    cat "$NIN392_VIRTIO_TARGETS"
  fi
  exit 0
fi
path=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-T" ]; then path="$a"; fi
  prev="$a"
done
[ -n "$path" ] || exit 1
best_len=-1
best_fs=""
best_tgt=""
while IFS=$'\t' read -r mnt fs; do
  [ -n "${mnt:-}" ] || continue
  if [ "$path" = "$mnt" ] || [ "${path#"$mnt"/}" != "$path" ]; then
    len=${#mnt}
    if [ "$len" -gt "$best_len" ]; then
      best_len=$len
      best_fs=$fs
      best_tgt=$mnt
    fi
  fi
done < "${NIN392_MOUNT_TABLE:?}"
if [ "$best_len" -lt 0 ]; then
  best_fs="${NIN392_DEFAULT_FSTYPE-ext4}"
  best_tgt="${NIN392_DEFAULT_TARGET-/}"
fi
if [[ "$args" == *"FSTYPE"* ]]; then
  printf '%s\n' "$best_fs"
elif [[ "$args" == *"TARGET"* ]]; then
  printf '%s\n' "$best_tgt"
else
  exit 1
fi
EOF
chmod +x "$BIN/findmnt"

export PATH="$BIN:/usr/bin:/bin"
export NIN392_MOUNT_TABLE="$MOUNT_TABLE"
export NIN392_VIRTIO_TARGETS="$VIRTIO_TARGETS"
export NIN392_DEFAULT_FSTYPE=ext4
export NIN392_DEFAULT_TARGET=/

# Default layout: only ~/lima-shared is virtiofs. The mount parent and /tmp
# are ordinary guest filesystems (the 14:18 false positives).
use_allowlist_only() {
  printf '%s\t%s\n' "$SHARE" virtiofs > "$MOUNT_TABLE"
  printf '%s\n' "$SHARE" > "$VIRTIO_TARGETS"
  export NIN392_DEFAULT_FSTYPE=ext4
}

# Old HOST_PATH_CHECK: .ssh, .config, AND $PWD fail when the string exists.
buggy_host_sensitive_paths_absent() {
  local ssh_path="$1" config_path="$2" pwd_path="$3"
  [ ! -e "$ssh_path" ] && [ ! -L "$ssh_path" ] \
    && [ ! -e "$config_path" ] && [ ! -L "$config_path" ] \
    && [ ! -e "$pwd_path" ] && [ ! -L "$pwd_path" ]
}

assert_buggy_fails() {
  if buggy_host_sensitive_paths_absent "$1" "$2" "$3"; then
    fail "$4: old existence check unexpectedly passed (harness no longer reproduces the false positive)"
  fi
}

assert_production_pass() {
  local label="$1" ssh_path="$2" config_path="$3" pwd_path="$4" script out
  if ! host_sensitive_paths_absent "$ssh_path" "$config_path" "$pwd_path"; then
    fail "$label: production function rejected a conforming path"
  fi
  script="$(host_sensitive_probe_script "$ssh_path" "$config_path" "$pwd_path")"
  # The guest payload is one bash -lc argument (base64), same as verify-vm.
  [[ "$script" != *$'\n'* ]] || fail "$label: probe script contains a newline"
  out="$(bash -c "$script")" || fail "$label: guest probe exited non-zero: $out"
  [ "$out" = "host-sensitive-paths-absent" ] || fail "$label: probe output '$out'"
}

assert_production_fail() {
  local label="$1" ssh_path="$2" config_path="$3" pwd_path="$4" script
  if host_sensitive_paths_absent "$ssh_path" "$config_path" "$pwd_path"; then
    fail "$label: production function accepted a real host-data leak"
  fi
  script="$(host_sensitive_probe_script "$ssh_path" "$config_path" "$pwd_path")"
  if bash -c "$script" >/dev/null 2>&1; then
    fail "$label: guest probe passed a real host-data leak"
  fi
}

SSH="$PARENT/.ssh"
CONFIG="$PARENT/.config"
use_allowlist_only

# Harness: the old check still false-fails the three replay CWDs.
assert_buggy_fails "$SSH" "$CONFIG" "$PARENT" "mount parent"
assert_buggy_fails "$SSH" "$CONFIG" "$SHARE" "share"
assert_buggy_fails "$SSH" "$CONFIG" "$TREE/tmp" "/tmp"
pass "fixture: old \$PWD existence check false-fails mount parent, share, and /tmp"

# Replay CWD under the start-script directory does not exist in the guest.
MISSING="$PARENT/Documents/dev-2046/test-2046/vm-1"
if ! buggy_host_sensitive_paths_absent "$SSH" "$CONFIG" "$MISSING"; then
  fail "fixture: a missing project CWD should have passed the old check"
fi
assert_production_pass "missing project CWD" "$SSH" "$CONFIG" "$MISSING"
pass "CWD under the start-script directory stays absent and passes"

assert_production_pass "virtiofs mount parent" "$SSH" "$CONFIG" "$PARENT"
pass "mount parent \$PWD is not host data when .ssh/.config are absent"

mkdir -p "$SHARE/notes"
assert_production_pass "allowlisted share" "$SSH" "$CONFIG" "$SHARE"
assert_production_pass "path inside allowlisted share" "$SSH" "$CONFIG" "$SHARE/notes"
pass "allowlisted ~/lima-shared \$PWD passes"

assert_production_pass "guest /tmp" "$SSH" "$CONFIG" "$TREE/tmp"
assert_production_pass "guest file" "$SSH" "$CONFIG" "$TREE/tmp/guest-file"
assert_production_pass "guest path with a space" "$SSH" "$CONFIG" "$TREE/my project"
pass "ordinary guest paths that merely share the host CWD string pass"

# Real leaks stay failures for both the old check and the production check.
mkdir -p "$SSH"
assert_buggy_fails "$SSH" "$CONFIG" "$PARENT" "ssh directory"
assert_production_fail "host .ssh directory" "$SSH" "$CONFIG" "$PARENT"
rmdir "$SSH"
ln -s "$TREE/tmp" "$SSH"
assert_production_fail "host .ssh symlink" "$SSH" "$CONFIG" "$PARENT"
rm -f "$SSH"
: > "$CONFIG"
assert_production_fail "host .config present" "$SSH" "$CONFIG" "$PARENT"
rm -f "$CONFIG"
pass "host .ssh and .config still fail when the guest can see them"

# Extra host filesystem outside the allowlist.
LEAK="$TREE/host-leak"
mkdir -p "$LEAK/project"
printf '%s\t%s\n%s\t%s\n' "$SHARE" virtiofs "$LEAK" virtiofs > "$MOUNT_TABLE"
printf '%s\n%s\n' "$SHARE" "$LEAK" > "$VIRTIO_TARGETS"
assert_buggy_fails "$SSH" "$CONFIG" "$LEAK" "extra virtiofs"
assert_production_fail "extra virtiofs mount" "$SSH" "$CONFIG" "$LEAK"
assert_production_fail "file on extra virtiofs mount" "$SSH" "$CONFIG" "$LEAK/project"
printf '%s\t%s\n' "$LEAK" 9p > "$MOUNT_TABLE"
printf '%s\n' "$LEAK" > "$VIRTIO_TARGETS"
assert_production_fail "9p project mount" "$SSH" "$CONFIG" "$LEAK/project"
pass "host filesystem outside ~/lima-shared still fails"

# Whole home mounted as virtiofs (not the lima-shared allowlist). The share
# directory is then host home data, not the single allowlisted mount.
use_allowlist_only
printf '%s\t%s\n' "$PARENT" virtiofs > "$MOUNT_TABLE"
printf '%s\n' "$PARENT" > "$VIRTIO_TARGETS"
assert_production_fail "virtiofs of the mount parent" "$SSH" "$CONFIG" "$PARENT"
assert_production_fail "share path inside a home-wide virtiofs" "$SSH" "$CONFIG" "$SHARE"
pass "a virtiofs of the mount parent is still a leak"

# Empty fstype fails closed (cannot prove the path is guest-local).
use_allowlist_only
export NIN392_DEFAULT_FSTYPE=
assert_production_fail "unclassified existing path" "$SSH" "$CONFIG" "$TREE/tmp"
export NIN392_DEFAULT_FSTYPE=ext4
pass "unclassified filesystem fails closed"

# Decode the same one-line payload verify-vm sends to the guest.
probe="$(host_sensitive_probe_script "$SSH" "$CONFIG" "$PARENT")"
decoded="$(bash -c "${probe% | bash}")" || fail "could not decode the guest payload"
printf '%s\n' "$decoded" | grep -q 'host_pwd_exposes_unlisted_host_data' \
  || fail "guest payload dropped the PWD classifier"
printf '%s\n' "$decoded" | grep -q 'host_sensitive_paths_absent' \
  || fail "guest payload dropped the sensitive-path check"
pass "guest payload carries the classifier, not a bare \$PWD existence check"

printf 'all host-sensitive path checks passed\n'
