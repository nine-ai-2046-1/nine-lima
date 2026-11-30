# ====================================================================
# lib-ct.sh — hardened-ct / create-vm-ct 共用驗證（bash 3.2 相容）
# 被 source。唔好喺呢度 set -e，亦唔好 print 任何 secret 內容。
# ====================================================================

ct_die() {
  echo "$*" >&2
  exit 1
}

ct_file_mode() {
  local f="$1" mode
  if mode="$(stat -c '%a' "$f" 2>/dev/null)"; then
    printf '%s' "$mode"
    return 0
  fi
  if mode="$(stat -f '%OLp' "$f" 2>/dev/null)"; then
    printf '%s' "$mode"
    return 0
  fi
  return 1
}

ct_lower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

ct_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

ct_default_vm_name() {
  local base
  base="$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_-]+/-/g; s/^-+//; s/-+$//')"
  [ -n "$base" ] || base="default"
  printf '%s' "$base"
}

# 文件示意值。dry-run 可以警告；真正建立必須拒絕。
ct_identity_is_example() {
  local kind value
  kind="$1"
  value="$(ct_lower "$2")"
  case "$kind" in
    domain|hostname)
      case "$value" in
        example.com|*.example.com|example.org|*.example.org|example.net|*.example.net|localhost|*.localhost)
          return 0
          ;;
      esac
      ;;
    email)
      case "$value" in
        *@example.com|*@*.example.com|*@example.org|*@*.example.org|*@example.net|*@*.example.net|*@localhost|*@*.localhost)
          return 0
          ;;
      esac
      ;;
    account|zone)
      [ "$value" = "00000000000000000000000000000000" ] && return 0
      ;;
    tunnel)
      case "$value" in
        00000000-0000-0000-0000-000000000000|00000000-0000-4000-8000-000000000000)
          return 0
          ;;
      esac
      ;;
    client-id)
      case "$value" in
        00000000000000000000000000000000.access|example.access)
          return 0
          ;;
      esac
      ;;
  esac
  return 1
}

ct_reject_angle_or_blank() {
  local label="$1" value="$2"
  if [ -z "$value" ]; then
    echo "❌ ${label} 係空" >&2
    return 1
  fi
  case "$value" in
    *\<*|*\>*|*REPLACE_WITH*|*replace_with*|*CHANGEME*|*changeme*)
      echo "❌ ${label} 仍然係示意字串，換成你自己嘅值" >&2
      return 1
      ;;
  esac
  case "$value" in
    *"'"*)
      echo "❌ ${label} 唔可以包含單引號" >&2
      return 1
      ;;
  esac
  return 0
}

ct_validate_vm_name() {
  local name="$1"
  case "$name" in
    ""|-*|*[!A-Za-z0-9_-]*)
      echo "❌ VM 名稱只可以係字母、數字、-、_，而且唔可以 - 開頭: ${name}" >&2
      return 1
      ;;
  esac
  return 0
}

ct_validate_port() {
  local p="$1"
  case "$p" in
    ''|*[!0-9]*)
      echo "❌ --service-port 必須係整數（預設 4096，範圍 1024-32767）" >&2
      return 1
      ;;
  esac
  if [ "$p" -lt 1024 ] || [ "$p" -gt 32767 ]; then
    echo "❌ --service-port ${p} 超出 1024-32767。要避開 ephemeral（唔好用 49374）。" >&2
    return 1
  fi
  return 0
}

ct_normalize_hostname() {
  local raw
  raw="$(ct_lower "$(ct_trim "$1")")"
  raw="${raw#https://}"
  raw="${raw#http://}"
  raw="${raw%%/*}"
  raw="${raw%%\?*}"
  raw="${raw%%:*}"
  case "$raw" in
    *@*)
      echo "❌ hostname 唔可以帶 userinfo" >&2
      return 1
      ;;
  esac
  printf '%s' "$raw"
}

ct_validate_hostname() {
  local h="$1" label="$2"
  ct_reject_angle_or_blank "$label" "$h" || return 1
  if ! printf '%s' "$h" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$'; then
    echo "❌ ${label} 唔係合法 hostname: ${h}" >&2
    return 1
  fi
  return 0
}

ct_hostname_under_domain() {
  local host="$1" domain="$2"
  if [ "$host" = "$domain" ]; then
    return 0
  fi
  case "$host" in
    *."$domain") return 0 ;;
  esac
  echo "❌ hostname ${host} 唔屬於 zone ${domain}" >&2
  return 1
}

ct_validate_hex32() {
  local label="$1" value="$2"
  ct_reject_angle_or_blank "$label" "$value" || return 1
  if ! printf '%s' "$value" | grep -Eq '^[0-9a-fA-F]{32}$'; then
    echo "❌ ${label} 必須係 32 位 hex（Cloudflare account / zone id）" >&2
    return 1
  fi
  return 0
}

ct_validate_uuid() {
  local label="$1" value="$2"
  ct_reject_angle_or_blank "$label" "$value" || return 1
  if ! printf '%s' "$value" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'; then
    echo "❌ ${label} 必須係 UUID" >&2
    return 1
  fi
  return 0
}

ct_validate_tunnel_name() {
  local value="$1"
  ct_reject_angle_or_blank "--tunnel-name" "$value" || return 1
  if ! printf '%s' "$value" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$'; then
    echo "❌ --tunnel-name 只可以係字母數字、-、_ : ${value}" >&2
    return 1
  fi
  return 0
}

ct_validate_email() {
  local value="$1"
  ct_reject_angle_or_blank "--access-email" "$value" || return 1
  if ! printf '%s' "$value" | grep -Eq '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'; then
    echo "❌ --access-email 唔係電郵: ${value}" >&2
    return 1
  fi
  return 0
}

ct_validate_idp() {
  local value lower
  value="$(ct_trim "$1")"
  ct_reject_angle_or_blank "--access-idp" "$value" || return 1
  lower="$(ct_lower "$value")"
  case "$lower" in
    bypass|bypass.*|*bypass*|allow-all|allowall|none|public|'*'|anyone|anonymous)
      echo "❌ --access-idp 唔可以係 Bypass / public / none（${value}）。Human app 用 Allow + email + MFA；API app 用 Service Auth。" >&2
      return 1
      ;;
  esac
  return 0
}

ct_validate_client_id() {
  local value="$1"
  ct_reject_angle_or_blank "--access-client-id" "$value" || return 1
  if ! printf '%s' "$value" | grep -Eq '^[A-Za-z0-9._=-]{8,200}$'; then
    echo "❌ --access-client-id 格式唔啱" >&2
    return 1
  fi
  case "$value" in
    *.access) ;;
    *)
      echo "⚠️  --access-client-id 通常以 .access 結尾。照樣收，請核對係咪 Service Token client id。" >&2
      ;;
  esac
  return 0
}

# 讀單行 secret 檔。失敗只講原因，唔 echo 內容。
# 用法: ct_validate_secret_file PATH MIN_LEN LABEL
ct_validate_secret_file() {
  local path="$1" min="$2" label="$3" line n
  if [ ! -f "$path" ]; then
    echo "❌ ${label} 檔唔存在: ${path}" >&2
    return 1
  fi
  if [ ! -r "$path" ]; then
    echo "❌ ${label} 檔讀唔到: ${path}" >&2
    return 1
  fi
  n="$(wc -l < "$path" | tr -d '[:space:]')"
  # wc -l 對冇結尾換行嘅單行檔可能係 0。允許 0 或 1。
  if [ "$n" -gt 1 ]; then
    echo "❌ ${label} 必須係單行檔: ${path}" >&2
    return 1
  fi
  line="$(tr -d '\r\n' < "$path")"
  if [ -z "$line" ]; then
    echo "❌ ${label} 係空檔: ${path}" >&2
    return 1
  fi
  case "$line" in
    *[[:space:]]*)
      echo "❌ ${label} 唔可以包含空白: ${path}" >&2
      return 1
      ;;
    *\"*|*\'*|*\`*)
      echo "❌ ${label} 唔可以包含引號: ${path}" >&2
      return 1
      ;;
    *\<*|*\>*|*REPLACE*|*replace_with*|*CHANGEME*|*your-token*|*YOUR_TOKEN*|*example-token*)
      echo "❌ ${label} 仍然係示意字，換成真憑證檔: ${path}" >&2
      return 1
      ;;
  esac
  if [ "${#line}" -lt "$min" ]; then
    echo "❌ ${label} 太短（至少 ${min} 字元）: ${path}" >&2
    return 1
  fi
  return 0
}

ct_validate_password_file() {
  ct_validate_secret_file "$1" 32 "service password"
}

ct_render_qemu_yaml() {
  local src="$1" dst="$2"
  if [ ! -f "$src" ]; then
    echo "❌ 唔見模板: ${src}" >&2
    return 1
  fi
  awk '
    $0 == "# ct-network-begin" {
      print "# ct-network-begin"
      print "# qemu: 唔寫 networkOpts.hostLoopback。Lima 2.3 喺 qemu 設 false 會拒絕啟動。"
      print "# 隔離靠 host 上 scripts/qemu-host-isolate.sh（nft + cgroup），唔靠呢條 key。"
      print "# ct-network-end"
      skip = 1
      next
    }
    $0 == "# ct-network-end" { skip = 0; next }
    skip { next }
    /^vmType:/ { print "vmType: qemu"; next }
    { print }
  ' "$src" > "$dst"
  if grep -E -q '^[[:space:]]*hostLoopback:' "$dst"; then
    echo "❌ qemu 渲染仍然含有 hostLoopback（Lima 會拒絕 false，true 會打開隔離洞）" >&2
    rm -f "$dst"
    return 1
  fi
  if ! grep -q '^vmType: qemu$' "$dst"; then
    echo "❌ qemu 渲染冇 vmType: qemu" >&2
    rm -f "$dst"
    return 1
  fi
  if ! grep -q 'guestIPMustBeZero: false' "$dst"; then
    echo "❌ qemu 渲染冇 port ignore 規則" >&2
    rm -f "$dst"
    return 1
  fi
  return 0
}

ct_state_get() {
  local key="$1" file="$2" line val
  [ -f "$file" ] || return 1
  line="$(grep -E "^${key}=" "$file" | head -n 1 || true)"
  [ -n "$line" ] || return 1
  val="${line#*=}"
  case "$val" in
    \'*\')
      val="${val#\'}"
      val="${val%\'}"
      ;;
  esac
  printf '%s' "$val"
}
