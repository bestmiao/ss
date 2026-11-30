#!/usr/bin/env bash
set -euo pipefail

die()  { printf '错误：%s\n' "$*" >&2; exit 1; }
warn() { printf '警告：%s\n' "$*" >&2; }
info() { printf '[*] %s\n' "$*"; }

TMPDIR_WORK="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_WORK"' EXIT

is_port() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }

is_ss_pass() {
  local v="$1"
  [ -n "$v" ] || return 1
  case "$v" in
    *[[:space:]]*) return 1 ;;
  esac
  return 0
}

detect_init() {
  if command -v systemctl >/dev/null 2>&1; then echo "systemd"; return 0; fi
  if command -v rc-service >/dev/null 2>&1; then echo "openrc"; return 0; fi
  echo "systemd"
}
INIT_SYS="${SS_INIT_SYS:-$(detect_init)}"

detect_pkg() {
  if command -v apt-get >/dev/null 2>&1; then echo "apt"; return 0; fi
  if command -v apk >/dev/null 2>&1; then echo "apk"; return 0; fi
  if command -v dnf >/dev/null 2>&1; then echo "dnf"; return 0; fi
  if command -v yum >/dev/null 2>&1; then echo "yum"; return 0; fi
  echo ""
}
PKG_MGR="${SS_PKG_MGR:-$(detect_pkg)}"

pkg_install() {
  case "$PKG_MGR" in
    apt) export DEBIAN_FRONTEND=noninteractive; apt-get update -y && apt-get install -y "$@" ;;
    apk) apk add --no-cache "$@" ;;
    dnf) dnf install -y "$@" ;;
    yum) yum install -y "$@" ;;
    *) return 1 ;;
  esac
}

svc_reload() { if [ "$INIT_SYS" = "openrc" ]; then return 0; fi; systemctl daemon-reload 2>/dev/null; }
svc_restart() { if [ "$INIT_SYS" = "openrc" ]; then rc-service "$1" restart 2>/dev/null; else systemctl restart "$1" 2>/dev/null; fi; }
svc_start() { if [ "$INIT_SYS" = "openrc" ]; then rc-service "$1" start 2>/dev/null; else systemctl start "$1" 2>/dev/null; fi; }
svc_stop() { if [ "$INIT_SYS" = "openrc" ]; then rc-service "$1" stop 2>/dev/null; else systemctl stop "$1" 2>/dev/null; fi; }
svc_is_active() { if [ "$INIT_SYS" = "openrc" ]; then rc-service "$1" status >/dev/null 2>&1; else systemctl is-active --quiet "$1" 2>/dev/null; fi; }
svc_enable() { if [ "$INIT_SYS" = "openrc" ]; then rc-update add "$1" default 2>/dev/null; else systemctl enable "$1" >/dev/null 2>&1; fi; }
svc_disable() { if [ "$INIT_SYS" = "openrc" ]; then rc-update del "$1" default 2>/dev/null; else systemctl disable "$1" >/dev/null 2>&1; fi; }
svc_status() { if [ "$INIT_SYS" = "openrc" ]; then rc-service "$1" status 2>&1 | head -20 || true; else systemctl status "$1" --no-pager -l 2>&1 | head -20 || true; fi; }

parse_bytes() {
  local s mult=1
  s="$(printf '%s' "$1" | tr -d ' \t\r\n')"
  [ -z "$s" ] && { echo 0; return 0; }
  case "$s" in
    *K|*k) mult=1024; s="${s%?}" ;;
    *M|*m) mult=1048576; s="${s%?}" ;;
    *G|*g) mult=1073741824; s="${s%?}" ;;
    *T|*t) mult=1099511627776; s="${s%?}" ;;
  esac
  [[ "$s" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  awk -v n="$s" -v m="$mult" 'BEGIN { printf "%.0f", n * m }'
}

parse_quota() {
  local s
  s="$(printf '%s' "$1" | tr -d ' \t\r\n')"
  [ -z "$s" ] && { echo 0; return 0; }
  case "$s" in
    *K|*k|*M|*m|*G|*g|*T|*t) parse_bytes "$s" ;;
    *) parse_bytes "${s}G" ;;
  esac
}

fmt_bytes() {
  local b=$1
  if [ "$b" -lt 1024 ]; then printf '%s B' "$b"; return 0; fi
  awk -v b="$b" 'BEGIN {
    if (b < 1048576) printf "%.2f KB", b/1024;
    else if (b < 1073741824) printf "%.2f MB", b/1048576;
    else if (b < 1099511627776) printf "%.2f GB", b/1073741824;
    else printf "%.2f TB", b/1099511627776;
  }'
}

norm_tq_mode() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    out|outbound|出站) echo out ;;
    in|inbound|入站) echo in ;;
    total|总计|"") echo total ;;
    max|最大值) echo max ;;
    *) return 1 ;;
  esac
}

norm_tq_period() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    monthly|month|月|"") echo monthly ;;
    quarterly|quarter|季) echo quarterly ;;
    yearly|year|年) echo yearly ;;
    *) return 1 ;;
  esac
}

norm_tq_limit() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    block|阻断|"") echo block ;;
    throttle|tc|限速|tc限速) echo throttle ;;
    *) return 1 ;;
  esac
}

tq_mode_label() {
  case "$1" in out) echo 出站;; in) echo 入站;; max) echo 最大值;; *) echo 总计;; esac
}

tq_period_label() {
  case "$1" in quarterly) echo 季;; yearly) echo 年;; *) echo 月;; esac
}

tq_limit_label() {
  case "$1" in throttle) echo 限速;; *) echo 阻断;; esac
}

ask() {
  local prompt="$1" default="$2" ans=""
  read -rp "$prompt" ans || true
  printf '%s' "${ans:-$default}"
}

gen_ss_pass() {
  if [ -r /dev/urandom ]; then
    local _h
    _h="$(head -c 8 /dev/urandom 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n' || true)"
    if [ -n "$_h" ]; then printf '%s' "$_h"; return 0; fi
  fi
  printf '%s' "$(openssl rand -hex 8)"
}

build_ss_link() {
  local password="$1" addr="$2" port="$3" _b64
  _b64="$(printf 'aes-128-gcm:%s' "$password" | openssl base64 -A | tr '+/' '-_' | tr -d '=' | tr -d '\n')"
  printf 'ss://%s@%s:%s' "$_b64" "$addr" "$port"
}

_port_is_own_singbox() {
  local port="$1" _cur=""
  [ -f /usr/local/etc/sing-box/config.json ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  _cur="$(jq -r '.inbounds[0].listen_port // empty' /usr/local/etc/sing-box/config.json 2>/dev/null || true)"
  [ "$_cur" = "$port" ]
}

check_port_free() {
  local port="$1" what="$2" hexport f _checked=0 _busy=0 listeners="" _rc=0
  hexport="$(printf '%04X' "$port")"
  for f in /proc/net/tcp /proc/net/tcp6; do
    [ -r "$f" ] || continue
    _checked=1
    if awk -v p=":$hexport" 'substr($2, length($2)-4) == p && $4 == "0A" {found=1} END {exit !found}' "$f"; then
      _busy=1
    fi
  done
  if [ "$_checked" = "1" ]; then
    if [ "$_busy" = "0" ]; then return 0; fi
    _port_is_own_singbox "$port" && return 0
    die "端口 $port 已被占用"
  fi
  if command -v ss >/dev/null 2>&1; then
    if command -v timeout >/dev/null 2>&1; then
      listeners="$(timeout 5 ss -ltn "sport = :$port" 2>/dev/null)"; _rc=$?
    else
      listeners="$(ss -ltn "sport = :$port" 2>/dev/null)"; _rc=$?
    fi
    if [ "$_rc" = "124" ]; then
      warn "端口检查超时（ss 无响应），跳过冲突检查"
      return 0
    fi
    if [ -n "$listeners" ]; then
      _port_is_own_singbox "$port" && return 0
      die "端口 $port 已被占用"
    fi
    return 0
  fi
  warn "未找到 ss 且无法读取 /proc/net/tcp，端口 $port 冲突检查已跳过"
  return 0
}

enable_bbr() {
  info "BBR..."
  if ! grep -q bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    modprobe tcp_bbr 2>/dev/null || true
  fi
  if ! grep -q bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    warn "内核不支持 BBR，跳过。"
    return 0
  fi
  cat > /etc/sysctl.d/99-bbr.conf <<'SYSCTL'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
SYSCTL
  sysctl -p /etc/sysctl.d/99-bbr.conf || warn "sysctl 加载失败"
  if [ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" = "bbr" ]; then
    info "BBR 已开启"
  else
    warn "BBR 未生效"
  fi
}

INFO_FILE="/root/ss-info.txt"
TQ_CONF="/usr/local/etc/sing-box/traffic.conf"
TQ_STATE="/usr/local/etc/sing-box/traffic.json"
TQ_WATCH="/usr/local/bin/traffic-watch"
GEOSITE_DIR="/usr/local/share/sing-box"
GEOSITE_SRS="$GEOSITE_DIR/geosite-google.srs"
GEOSITE_URL="https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-google.srs"
GEOIP_SRS="$GEOSITE_DIR/geoip-google.srs"
GEOIP_JSON_URL="https://www.gstatic.com/ipranges/goog.json"

write_tq_conf() {
  TQ_MODE="${TQ_MODE:-total}"; TQ_PERIOD="${TQ_PERIOD:-monthly}"; TQ_START="${TQ_START:-1}"
  TQ_LIMIT="${TQ_LIMIT:-block}"; TQ_QUOTA="${TQ_QUOTA:-0}"; TQ_RATE="${TQ_RATE:-128000}"
  TQ_PORT="${TQ_PORT:-443}"; TQ_IFACE="${TQ_IFACE:-}"; GOOGLE_WHITELIST="${GOOGLE_WHITELIST:-0}"
  mkdir -p "$(dirname "$TQ_CONF")"
  {
    echo "TQ_MODE=$TQ_MODE"
    echo "TQ_PERIOD=$TQ_PERIOD"
    echo "TQ_START=$TQ_START"
    echo "TQ_LIMIT=$TQ_LIMIT"
    echo "TQ_QUOTA=$TQ_QUOTA"
    echo "TQ_RATE=$TQ_RATE"
    echo "TQ_PORT=$TQ_PORT"
    echo "TQ_IFACE=${TQ_IFACE:-}"
    echo "GOOGLE_WHITELIST=$GOOGLE_WHITELIST"
  } > "$TQ_CONF.tmp"
  mv "$TQ_CONF.tmp" "$TQ_CONF"
  chmod 600 "$TQ_CONF"
}

traffic_status() {
  if [ -x "$TQ_WATCH" ]; then
    "$TQ_WATCH" status
  else
    echo "流量：无数据"
  fi
}

write_ss_outputs() {
  local ss_addr="$1" ss_port="$2" ss_pass="$3" ss_link="$4"
  local c_mode c_period c_start c_limit c_quota c_rate c_gw
  c_mode=total; c_period=monthly; c_start=1; c_limit=block; c_quota=0; c_rate=128000; c_gw=0
  if [ -f "$TQ_CONF" ]; then
    TQ_MODE=""; TQ_PERIOD=""; TQ_START=""; TQ_LIMIT=""; TQ_QUOTA=""; TQ_RATE=""; TQ_IFACE=""; GOOGLE_WHITELIST=""
    . "$TQ_CONF"
    c_mode="${TQ_MODE:-total}"; c_period="${TQ_PERIOD:-monthly}"; c_start="${TQ_START:-1}"
    c_limit="${TQ_LIMIT:-block}"; c_quota="${TQ_QUOTA:-0}"; c_rate="${TQ_RATE:-128000}"
    c_gw="${GOOGLE_WHITELIST:-0}"
  fi
  {
    echo "协议：ss"
    echo "地址：$ss_addr"
    echo "端口：$ss_port"
    echo "加密：aes-128-gcm"
    echo "密码：$ss_pass"
    echo "谷歌服务：$([ "$c_gw" = "1" ] && echo 开 || echo 关)"
    echo "统计：$(tq_mode_label "$c_mode")"
    echo "范围：整机"
    echo "周期：$(tq_period_label "$c_period")"
    echo "起始日：$c_start"
    echo "限制：$(tq_limit_label "$c_limit")"
    if [ "$c_quota" = "0" ]; then echo "限额：不限"; else echo "限额：$(fmt_bytes "$c_quota")"; fi
    if [ "$c_rate" = "0" ]; then echo "限速：不限速"; else echo "限速：$(fmt_bytes "$c_rate")/s"; fi
    echo "流量文件：$TQ_STATE"
    echo "链接："
    echo "$ss_link"
  } > "$INFO_FILE"
  chmod 600 "$INFO_FILE"
}

refresh_ss_info_if_present() {
  local config_file="/usr/local/etc/sing-box/config.json"
  [ -f "$config_file" ] || return 0
  [ -f "$INFO_FILE" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  local ss_port ss_pass ss_addr ss_link
  ss_port="$(jq -r '.inbounds[0].listen_port // empty' "$config_file" 2>/dev/null || true)"
  [ -n "$ss_port" ] || return 0
  ss_pass="$(jq -r '.inbounds[0].password // empty' "$config_file" 2>/dev/null || true)"
  [ -n "$ss_pass" ] || return 0
  ss_addr="$(grep '^地址：' "$INFO_FILE" 2>/dev/null | awk -F'：' '{print $NF}' | tr -d ' \r\n' || true)"
  [ -z "$ss_addr" ] && ss_addr="${PUBLIC_IP:-}"
  if [ -z "$ss_addr" ]; then
    ss_addr="$(fetch_url https://api.ipify.org || echo "")"
    ss_addr="$(printf '%s' "$ss_addr" | tr -d ' \r\n')"
  fi
  [ -n "$ss_addr" ] || return 0
  ss_link="$(build_ss_link "$ss_pass" "$ss_addr" "$ss_port")"
  write_ss_outputs "$ss_addr" "$ss_port" "$ss_pass" "$ss_link"
}

list_nodes() {
  local config_file="/usr/local/etc/sing-box/config.json"
  local shown=0 line
  echo "节点："
  if [ -f "$INFO_FILE" ]; then
    echo "  节点 1："
    while IFS= read -r line; do
      case "$line" in
        协议：*|地址：*|端口：*|加密：*|谷歌服务：*|限额：*|限制：*|限速：*)
          echo "    $line"; shown=1 ;;
      esac
    done < "$INFO_FILE"
  fi
  if [ "$shown" = "0" ] && [ -f "$config_file" ]; then
    local proto port method
    proto="$(jq -r '.inbounds[0].type // empty' "$config_file" 2>/dev/null || true)"
    port="$(jq -r '.inbounds[0].listen_port // empty' "$config_file" 2>/dev/null || true)"
    method="$(jq -r '.inbounds[0].method // empty' "$config_file" 2>/dev/null || true)"
    echo "  节点 1："
    [ "$proto" = "shadowsocks" ] && echo "    协议：ss"
    [ -n "$port" ] && echo "    端口：$port"
    [ -n "$method" ] && echo "    加密：$method"
  fi
}

show_info() {
  [ -f "$INFO_FILE" ] || die "没有找到信息文件"
  cat "$INFO_FILE"
  echo ""
  traffic_status
}

remove_traffic_timer() {
  if [ "$INIT_SYS" = "openrc" ]; then
    if [ -f /etc/crontabs/root ]; then
      grep -v "traffic-watch run" /etc/crontabs/root > /etc/crontabs/root.tmp 2>/dev/null || true
      mv /etc/crontabs/root.tmp /etc/crontabs/root 2>/dev/null || true
    fi
  else
    systemctl disable --now traffic-watch.timer 2>/dev/null || true
  fi
}

delete_node() {
  local config_file="/usr/local/etc/sing-box/config.json"
  [ -f "$config_file" ] || die "没有节点"
  list_nodes
  echo "删除节点会停用 sing-box，删除配置和流量数据，sing-box 和 BBR 保留。"
  local ans
  ans="$(ask "确认删除？[y/N]: " "N")"
  case "$ans" in
    [Yy]|[Yy][Ee][Ss]) ;;
    *) echo "已取消"; return 0 ;;
  esac
  [ -x "$TQ_WATCH" ] && "$TQ_WATCH" clear 2>/dev/null || true
  cleanup_xray
  local _port=""
  _port="$(jq -r '.inbounds[0].listen_port // empty' "$config_file" 2>/dev/null || true)"
  if [ -n "$_port" ] && command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw --force delete allow "$_port/tcp" 2>/dev/null || true
    ufw --force delete allow "$_port/udp" 2>/dev/null || true
  fi
  svc_stop sing-box || true
  svc_disable sing-box || true
  remove_traffic_timer
  local deleted="" f
  for f in "$config_file" "$TQ_CONF" "$TQ_STATE" "$TQ_WATCH" "$GEOSITE_SRS" "$GEOIP_SRS" \
    /etc/systemd/system/traffic-watch.service /etc/systemd/system/traffic-watch.timer \
    /etc/systemd/system/sing-box.service /etc/init.d/sing-box \
    "$INFO_FILE"; do
    if [ -e "$f" ]; then rm -f "$f"; deleted="$deleted
$f"; fi
  done
  for f in "$config_file".bak.*; do
    [ -e "$f" ] && rm -f "$f" && deleted="$deleted
$f"
  done
  svc_reload
  echo "已删除：$deleted"
  echo "sing-box 和 BBR 保留。"
}

edit_node() {
  local config_file="/usr/local/etc/sing-box/config.json"
  [ -f "$config_file" ] || die "没有找到配置 $config_file"
  command -v jq >/dev/null 2>&1 || die "需要 jq"
  local cur_port cur_pass
  cur_port="$(jq -r '.inbounds[0].listen_port' "$config_file")"
  cur_pass="$(jq -r '.inbounds[0].password // empty' "$config_file")"
  echo ""
  echo "端口：$cur_port"
  echo "加密：aes-128-gcm"
  echo "空输入=保持原值"
  echo ""
  local new_port new_pass
  new_port="${SS_PORT:-}"
  if [ -z "$new_port" ]; then
    new_port="$(ask "新端口 [$cur_port]: " "$cur_port")"
  fi
  is_port "$new_port" || die "端口无效：$new_port"
  if [ "$new_port" != "$cur_port" ]; then check_port_free "$new_port" "sing-box"; fi
  new_pass="${SS_PASS:-}"
  if [ -z "$new_pass" ]; then
    new_pass="$(ask "新密码 [回车保持原密码]: " "")"
    [ -z "$new_pass" ] && new_pass="$cur_pass"
  fi
  is_ss_pass "$new_pass" || die "SS 密码无效"
  cp "$config_file" "$config_file.bak.$(date +%Y%m%d%H%M%S)"
  jq --argjson port "$new_port" --arg pass "$new_pass" \
    '.inbounds[0].listen_port = $port | .inbounds[0].method = "aes-128-gcm" | .inbounds[0].password = $pass' \
    "$config_file" > "$config_file.tmp"
  jq -e . "$config_file.tmp" >/dev/null || die "修改后的配置不是合法 JSON"
  mv "$config_file.tmp" "$config_file"
  if [ "$new_port" != "$cur_port" ]; then
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
      ufw --force delete allow "$cur_port/tcp" 2>/dev/null || true
      ufw --force delete allow "$cur_port/udp" 2>/dev/null || true
      ufw allow "$new_port/tcp" || warn "放行 $new_port/tcp 失败"
      ufw allow "$new_port/udp" || warn "放行 $new_port/udp 失败"
    fi
    if [ -f "$TQ_CONF" ]; then
      TQ_MODE=""; TQ_PERIOD=""; TQ_START=""; TQ_LIMIT=""; TQ_QUOTA=""; TQ_RATE=""; TQ_IFACE=""; GOOGLE_WHITELIST=""
      . "$TQ_CONF"
      TQ_MODE="${TQ_MODE:-total}"; TQ_PERIOD="${TQ_PERIOD:-monthly}"; TQ_START="${TQ_START:-1}"
      TQ_LIMIT="${TQ_LIMIT:-block}"; TQ_QUOTA="${TQ_QUOTA:-0}"; TQ_RATE="${TQ_RATE:-128000}"
      TQ_PORT="$new_port"
      write_tq_conf
    fi
  fi
  sing-box check -c "$config_file" || die "配置校验失败"
  svc_restart sing-box
  sleep 2
  refresh_ss_info_if_present
  [ -x "$TQ_WATCH" ] && "$TQ_WATCH" run 2>/dev/null || true
  echo ""
  if [ -f "$INFO_FILE" ]; then cat "$INFO_FILE"; fi
}

edit_traffic() {
  local cur_mode cur_period cur_start cur_limit cur_quota cur_rate
  cur_mode=total; cur_period=monthly; cur_start=1; cur_limit=block; cur_quota=0; cur_rate=128000
  if [ -f "$TQ_CONF" ]; then
    TQ_MODE=""; TQ_PERIOD=""; TQ_START=""; TQ_LIMIT=""; TQ_QUOTA=""; TQ_RATE=""; TQ_IFACE=""; GOOGLE_WHITELIST=""
    . "$TQ_CONF"
    cur_mode="${TQ_MODE:-total}"; cur_period="${TQ_PERIOD:-monthly}"; cur_start="${TQ_START:-1}"
    cur_limit="${TQ_LIMIT:-block}"; cur_quota="${TQ_QUOTA:-0}"; cur_rate="${TQ_RATE:-128000}"
  fi
  echo ""
  echo "统计：$(tq_mode_label "$cur_mode")"
  echo "周期：$(tq_period_label "$cur_period")"
  echo "起始日：$cur_start"
  echo "限制：$(tq_limit_label "$cur_limit")"
  if [ "$cur_quota" = "0" ]; then echo "限额：不限"; else echo "限额：$(fmt_bytes "$cur_quota")"; fi
  if [ "$cur_rate" = "0" ]; then echo "限速：不限速"; else echo "限速：$(fmt_bytes "$cur_rate")/s"; fi
  echo "空输入=保持原值"
  echo ""
  local new_mode new_period new_start new_limit new_quota new_rate _ans _qdef _rdef
  _ans="$(ask "统计 [total/in/out/max，默认 $cur_mode]: " "$cur_mode")"
  new_mode="$(norm_tq_mode "$_ans")" || die "统计模式无效：$_ans"
  _ans="$(ask "周期 [monthly/quarterly/yearly，默认 $cur_period]: " "$cur_period")"
  new_period="$(norm_tq_period "$_ans")" || die "统计周期无效：$_ans"
  _ans="$(ask "起始日 [1-28，默认 $cur_start]: " "$cur_start")"
  [[ "$_ans" =~ ^[0-9]+$ ]] && [ "$_ans" -ge 1 ] && [ "$_ans" -le 28 ] || die "起始日无效：$_ans，应为 1-28"
  new_start="$_ans"
  _ans="$(ask "限制 [block/throttle，默认 $cur_limit]: " "$cur_limit")"
  new_limit="$(norm_tq_limit "$_ans")" || die "限制模式无效：$_ans"
  if [ "$cur_quota" = "0" ]; then _qdef="0"; else _qdef="$(fmt_bytes "$cur_quota" | tr -d ' ')"; fi
  _ans="$(ask "限额 [如 180G，0=不限，默认 $_qdef]: " "$_qdef")"
  new_quota="$(parse_quota "$_ans")" || die "限额无效：$_ans"
  if [ "$cur_rate" = "0" ]; then _rdef="0"; else _rdef="$((cur_rate / 1024))K"; fi
  _ans="$(ask "限速 [如 125K，0=不限速，默认 $_rdef]: " "$_rdef")"
  new_rate="$(parse_bytes "$_ans")" || die "限速值无效：$_ans"
  if [ "$new_limit" = "throttle" ] && [ "$new_rate" -le 0 ]; then die "限速模式下限速值必须大于 0"; fi
  local old_sig new_sig
  old_sig="$cur_mode|$cur_period|$cur_start"
  new_sig="$new_mode|$new_period|$new_start"
  TQ_MODE="$new_mode"; TQ_PERIOD="$new_period"; TQ_START="$new_start"
  TQ_LIMIT="$new_limit"; TQ_QUOTA="$new_quota"; TQ_RATE="$new_rate"
  TQ_PORT="$(jq -r '.inbounds[0].listen_port' /usr/local/etc/sing-box/config.json 2>/dev/null || echo 443)"
  TQ_IFACE="${TQ_IFACE:-}"
  write_tq_conf
  if [ "$old_sig" != "$new_sig" ]; then
    if [ -f "$TQ_STATE" ]; then
      local tq_enf
      tq_enf="$(jq -r '.enforced // ""' "$TQ_STATE" 2>/dev/null || echo "")"
      [ "$tq_enf" = "block" ] && svc_start sing-box || true
      if [ "$tq_enf" = "throttle" ]; then [ -x "$TQ_WATCH" ] && "$TQ_WATCH" clear 2>/dev/null || true; fi
      rm -f "$TQ_STATE"
    fi
  fi
  [ -x "$TQ_WATCH" ] && "$TQ_WATCH" run 2>/dev/null || true
  echo "流量设置已更新。"
}

install_traffic_watch() {
  mkdir -p /usr/local/bin /etc/systemd/system
  if command -v iptables >/dev/null 2>&1 && [ -n "${TQ_PORT:-}" ]; then
    iptables -D INPUT -p tcp --dport "$TQ_PORT" 2>/dev/null || true
    iptables -D OUTPUT -p tcp --sport "$TQ_PORT" 2>/dev/null || true
  fi
  cat > "$TQ_WATCH" <<'WATCHEOF'
#!/usr/bin/env bash
TQ_CONF="${TQ_CONF:-/usr/local/etc/sing-box/traffic.conf}"
TQ_STATE="${TQ_STATE:-/usr/local/etc/sing-box/traffic.json}"
TQ_SYSFS_ROOT="${TQ_SYSFS_ROOT:-/sys/class/net}"
TQ_MODE=total
TQ_PERIOD=monthly
TQ_START=1
TQ_LIMIT=block
TQ_QUOTA=0
TQ_RATE=128000
TQ_PORT=443
TQ_IFACE="${TQ_IFACE:-}"
IN=0
OUT=0
LAST_IN=0
LAST_OUT=0
P_START=0
P_END=0
S_MODE=""
S_PERIOD=""
S_START=0
S_PORT=0
S_SCOPE=""
ENFORCED=""
CUR_IN=0
CUR_OUT=0
COUNTED=0
NOW=0
IFACE=""
READ_OK=0
w_svc_start() { if command -v systemctl >/dev/null 2>&1; then systemctl start sing-box 2>/dev/null; elif command -v rc-service >/dev/null 2>&1; then rc-service sing-box start 2>/dev/null; fi; }
w_svc_stop() { if command -v systemctl >/dev/null 2>&1; then systemctl stop sing-box 2>/dev/null; elif command -v rc-service >/dev/null 2>&1; then rc-service sing-box stop 2>/dev/null; fi; }
w_svc_is_active() { if command -v systemctl >/dev/null 2>&1; then systemctl is-active --quiet sing-box 2>/dev/null; elif command -v rc-service >/dev/null 2>&1; then rc-service sing-box status >/dev/null 2>&1; else return 1; fi; }
fmt_bytes() {
  local b=$1
  if [ "$b" -lt 1024 ]; then printf '%s B' "$b"; return 0; fi
  awk -v b="$b" 'BEGIN {
    if (b < 1048576) printf "%.2f KB", b/1024;
    else if (b < 1073741824) printf "%.2f MB", b/1048576;
    else if (b < 1099511627776) printf "%.2f GB", b/1073741824;
    else printf "%.2f TB", b/1099511627776;
  }'
}
dim() {
  date -d "$1-$2-01 +1 month -1 day" +%d
}
anchor_epoch() {
  local y=$1 m=$2 d=$3 last
  last=$(dim "$y" "$m")
  [ "$d" -gt "$last" ] && d=$last
  date -d "$y-$m-01 +$((d - 1)) days" +%s
}
add_months() {
  local total=$(( $1 * 12 + $2 - 1 + $3 ))
  printf '%s %s' "$(( total / 12 ))" "$(( total % 12 + 1 ))"
}
period_bounds() {
  local now=$1 period=$2 d=$3 y m s e qm
  y=$(date -d "@$now" +%Y)
  m=$(date -d "@$now" +%m); m=$((10#$m))
  case "$period" in
    quarterly)
      qm=$(( (m - 1) / 3 * 3 + 1 ))
      s=$(anchor_epoch "$y" "$qm" "$d")
      if [ "$s" -gt "$now" ]; then
        read -r y qm <<< "$(add_months "$y" "$qm" -3)"
        s=$(anchor_epoch "$y" "$qm" "$d")
      fi
      read -r y qm <<< "$(add_months "$y" "$qm" 3)"
      e=$(anchor_epoch "$y" "$qm" "$d")
      ;;
    yearly)
      s=$(anchor_epoch "$y" 1 "$d")
      if [ "$s" -gt "$now" ]; then s=$(anchor_epoch "$((y - 1))" 1 "$d"); fi
      e=$(anchor_epoch "$(( $(date -d "@$s" +%Y) + 1 ))" 1 "$d")
      ;;
    *)
      s=$(anchor_epoch "$y" "$m" "$d")
      if [ "$s" -gt "$now" ]; then
        read -r y m <<< "$(add_months "$y" "$m" -1)"
        s=$(anchor_epoch "$y" "$m" "$d")
      fi
      read -r y m <<< "$(add_months "$y" "$m" 1)"
      e=$(anchor_epoch "$y" "$m" "$d")
      ;;
  esac
  printf '%s %s' "$s" "$e"
}
load_conf() {
  local env_iface="${TQ_IFACE:-}"
  TQ_MODE=total; TQ_PERIOD=monthly; TQ_START=1; TQ_LIMIT=block; TQ_QUOTA=0; TQ_RATE=128000; TQ_PORT=443; TQ_IFACE=""
  if [ -f "$TQ_CONF" ]; then
    . "$TQ_CONF"
  fi
  [ -n "$TQ_IFACE" ] || TQ_IFACE="$env_iface"
  case "$TQ_MODE" in out|in|total|max) ;; *) TQ_MODE=total ;; esac
  case "$TQ_PERIOD" in monthly|quarterly|yearly) ;; *) TQ_PERIOD=monthly ;; esac
  case "$TQ_LIMIT" in block|throttle) ;; *) TQ_LIMIT=block ;; esac
  [[ "$TQ_START" =~ ^[0-9]+$ ]] && [ "$TQ_START" -ge 1 ] && [ "$TQ_START" -le 28 ] || TQ_START=1
  [[ "$TQ_QUOTA" =~ ^[0-9]+$ ]] || TQ_QUOTA=0
  [[ "$TQ_RATE" =~ ^[0-9]+$ ]] || TQ_RATE=128000
  [[ "$TQ_PORT" =~ ^[0-9]+$ ]] || TQ_PORT=443
}
load_state() {
  IN=0; OUT=0; LAST_IN=0; LAST_OUT=0; P_START=0; P_END=0
  S_MODE=""; S_PERIOD=""; S_START=0; S_PORT=0; S_SCOPE=""; ENFORCED=""
  [ -f "$TQ_STATE" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  IN=$(jq -r '.in // 0' "$TQ_STATE" 2>/dev/null || echo 0)
  OUT=$(jq -r '.out // 0' "$TQ_STATE" 2>/dev/null || echo 0)
  LAST_IN=$(jq -r '.last_in // 0' "$TQ_STATE" 2>/dev/null || echo 0)
  LAST_OUT=$(jq -r '.last_out // 0' "$TQ_STATE" 2>/dev/null || echo 0)
  P_START=$(jq -r '.period_start // 0' "$TQ_STATE" 2>/dev/null || echo 0)
  P_END=$(jq -r '.period_end // 0' "$TQ_STATE" 2>/dev/null || echo 0)
  S_MODE=$(jq -r '.mode // ""' "$TQ_STATE" 2>/dev/null || echo "")
  S_PERIOD=$(jq -r '.period // ""' "$TQ_STATE" 2>/dev/null || echo "")
  S_START=$(jq -r '.start_day // 0' "$TQ_STATE" 2>/dev/null || echo "")
  S_PORT=$(jq -r '.port // 0' "$TQ_STATE" 2>/dev/null || echo 0)
  S_SCOPE=$(jq -r '.scope // ""' "$TQ_STATE" 2>/dev/null || echo "")
  ENFORCED=$(jq -r '.enforced // ""' "$TQ_STATE" 2>/dev/null || echo "")
  [[ "$IN" =~ ^[0-9]+$ ]] || IN=0
  [[ "$OUT" =~ ^[0-9]+$ ]] || OUT=0
  [[ "$LAST_IN" =~ ^[0-9]+$ ]] || LAST_IN=0
  [[ "$LAST_OUT" =~ ^[0-9]+$ ]] || LAST_OUT=0
  [[ "$P_START" =~ ^[0-9]+$ ]] || P_START=0
  [[ "$P_END" =~ ^[0-9]+$ ]] || P_END=0
}
save_state() {
  command -v jq >/dev/null 2>&1 || return 0
  mkdir -p "$(dirname "$TQ_STATE")" 2>/dev/null || true
  jq -n \
    --argjson in "$IN" --argjson out "$OUT" \
    --argjson last_in "$LAST_IN" --argjson last_out "$LAST_OUT" \
    --argjson period_start "$P_START" --argjson period_end "$P_END" \
    --arg mode "$TQ_MODE" --arg period "$TQ_PERIOD" --argjson start_day "$TQ_START" \
    --argjson port "$TQ_PORT" --arg enforced "$ENFORCED" --arg scope "${S_SCOPE:-host}" \
    '{in: $in, out: $out, last_in: $last_in, last_out: $last_out,
      period_start: $period_start, period_end: $period_end,
      mode: $mode, period: $period, start_day: $start_day,
      port: $port, enforced: $enforced, scope: $scope}' > "$TQ_STATE.tmp" 2>/dev/null || return 0
  mv "$TQ_STATE.tmp" "$TQ_STATE" 2>/dev/null || true
  chmod 600 "$TQ_STATE" 2>/dev/null || true
}
cleanup_old_rules() {
  local p
  command -v iptables >/dev/null 2>&1 || return 0
  for p in "$TQ_PORT" "$S_PORT"; do
    case "$p" in ''|0) continue ;; esac
    iptables -D INPUT -p tcp --dport "$p" 2>/dev/null || true
    iptables -D OUTPUT -p tcp --sport "$p" 2>/dev/null || true
  done
}
read_counters() {
  local rx tx
  CUR_IN=0; CUR_OUT=0; READ_OK=0
  detect_if
  [ -n "$IFACE" ] || return 0
  rx=$(cat "$TQ_SYSFS_ROOT/$IFACE/statistics/rx_bytes" 2>/dev/null || echo "")
  tx=$(cat "$TQ_SYSFS_ROOT/$IFACE/statistics/tx_bytes" 2>/dev/null || echo "")
  [[ "$rx" =~ ^[0-9]+$ ]] && [[ "$tx" =~ ^[0-9]+$ ]] || return 0
  CUR_IN=$rx; CUR_OUT=$tx; READ_OK=1
}
detect_if() {
  if [ -n "$TQ_IFACE" ] && [ -d "$TQ_SYSFS_ROOT/$TQ_IFACE/statistics" ]; then IFACE="$TQ_IFACE"; return 0; fi
  IFACE=$(ip -o route get 1.1.1.1 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i == "dev") {print $(i+1); exit}}')
  [ -z "$IFACE" ] && IFACE=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
  [ -z "$IFACE" ] && IFACE="eth0"
}
tc_present() {
  detect_if
  command -v tc >/dev/null 2>&1 || return 1
  tc qdisc show dev "$IFACE" 2>/dev/null | grep -q "htb 1:"
}
tc_apply() {
  command -v tc >/dev/null 2>&1 || return 0
  detect_if
  local kbit=$(( TQ_RATE * 8 / 1024 ))
  [ "$kbit" -lt 8 ] && kbit=8
  tc qdisc replace dev "$IFACE" root handle 1: htb default 30 2>/dev/null || return 0
  tc class replace dev "$IFACE" parent 1: classid 1:1 htb rate 10000mbit 2>/dev/null || true
  tc class replace dev "$IFACE" parent 1:1 classid 1:10 htb rate "${kbit}kbit" ceil "${kbit}kbit" 2>/dev/null || true
  tc class replace dev "$IFACE" parent 1:1 classid 1:30 htb rate 10000mbit ceil 10000mbit 2>/dev/null || true
  tc qdisc replace dev "$IFACE" parent 1:10 handle 10: fq 2>/dev/null || true
  tc qdisc replace dev "$IFACE" parent 1:30 handle 30: fq 2>/dev/null || true
  tc filter replace dev "$IFACE" parent 1: protocol ip prio 1 u32 match ip sport "$TQ_PORT" 0xffff flowid 1:10 2>/dev/null || true
  tc qdisc replace dev "$IFACE" handle ffff: ingress 2>/dev/null || true
  tc filter replace dev "$IFACE" parent ffff: protocol ip prio 1 u32 match ip dport "$TQ_PORT" 0xffff police rate "${kbit}kbit" burst 64kbit drop 2>/dev/null || true
}
tc_clear() {
  command -v tc >/dev/null 2>&1 || return 0
  detect_if
  tc qdisc del dev "$IFACE" root 2>/dev/null || true
  tc qdisc del dev "$IFACE" handle ffff: ingress 2>/dev/null || true
}
counted_now() {
  case "$TQ_MODE" in
    out) COUNTED=$OUT ;;
    in) COUNTED=$IN ;;
    max) [ "$IN" -gt "$OUT" ] && COUNTED=$IN || COUNTED=$OUT ;;
    *) COUNTED=$(( IN + OUT )) ;;
  esac
}
run_watch() {
  load_conf
  NOW=$(date +%s)
  load_state
  read_counters
  if [ "$READ_OK" != "1" ]; then
    return 0
  fi
  if [ "$S_MODE|$S_PERIOD|$S_START" != "$TQ_MODE|$TQ_PERIOD|$TQ_START" ] || [ "$P_END" -le "$NOW" ] || [ "$P_START" -eq 0 ] || [ "$S_SCOPE" != "host" ]; then
    if [ "$ENFORCED" = "block" ]; then w_svc_start || true; fi
    if [ "$ENFORCED" = "throttle" ]; then tc_clear; fi
    if [ "$S_SCOPE" != "host" ]; then cleanup_old_rules; fi
    IN=0; OUT=0; ENFORCED=""
    read -r P_START P_END <<< "$(period_bounds "$NOW" "$TQ_PERIOD" "$TQ_START")"
    LAST_IN=$CUR_IN; LAST_OUT=$CUR_OUT; S_PORT=$TQ_PORT
  fi
  if [ "$CUR_IN" -ge "$LAST_IN" ]; then IN=$(( IN + CUR_IN - LAST_IN )); fi
  if [ "$CUR_OUT" -ge "$LAST_OUT" ]; then OUT=$(( OUT + CUR_OUT - LAST_OUT )); fi
  LAST_IN=$CUR_IN; LAST_OUT=$CUR_OUT
  S_MODE=$TQ_MODE; S_PERIOD=$TQ_PERIOD; S_START=$TQ_START; S_SCOPE="host"
  counted_now
  if [ "$TQ_QUOTA" -gt 0 ] && [ "$COUNTED" -ge "$TQ_QUOTA" ]; then
    if [ "$TQ_LIMIT" = "throttle" ]; then
      if [ "$ENFORCED" != "throttle" ] || ! tc_present; then tc_apply; fi
      ENFORCED="throttle"
    else
      if w_svc_is_active; then w_svc_stop || true; fi
      ENFORCED="block"
    fi
  else
    if [ "$ENFORCED" = "block" ]; then w_svc_start || true; fi
    if [ "$ENFORCED" = "throttle" ]; then tc_clear; fi
    ENFORCED=""
  fi
  save_state
}
mode_label() {
  case "$1" in out) echo 出站;; in) echo 入站;; max) echo 最大值;; *) echo 总计;; esac
}
period_label() {
  case "$1" in quarterly) echo 季;; yearly) echo 年;; *) echo 月;; esac
}
period_desc() {
  case "$1" in
    quarterly) printf '1/4/7/10 月 %s 日起' "$2" ;;
    yearly) printf '每年 1 月 %s 日起' "$2" ;;
    *) printf '每月 %s 日起' "$2" ;;
  esac
}
limit_label() {
  case "$1" in throttle) echo 限速;; *) echo 阻断;; esac
}
show_status() {
  load_conf
  NOW=$(date +%s)
  load_state
  local din dout dcounted dstart dend rem
  if [ "$P_END" -le "$NOW" ] || [ "$P_START" -eq 0 ] || [ "$S_MODE|$S_PERIOD|$S_START" != "$TQ_MODE|$TQ_PERIOD|$TQ_START" ]; then
    din=0; dout=0; dcounted=0
    read -r dstart dend <<< "$(period_bounds "$NOW" "$TQ_PERIOD" "$TQ_START")"
  else
    din=$IN; dout=$OUT
    case "$TQ_MODE" in
      out) dcounted=$OUT ;;
      in) dcounted=$IN ;;
      max) [ "$IN" -gt "$OUT" ] && dcounted=$IN || dcounted=$OUT ;;
      *) dcounted=$(( IN + OUT )) ;;
    esac
    dstart=$P_START; dend=$P_END
  fi
  echo "统计：$(mode_label "$TQ_MODE")"
  echo "范围：整机"
  echo "周期：$(period_label "$TQ_PERIOD")（$(period_desc "$TQ_PERIOD" "$TQ_START")）"
  echo "本周期：$(date -d "@$dstart" +%Y-%m-%d) 至 $(date -d "@$dend" +%Y-%m-%d)"
  echo "已用：$(fmt_bytes "$dcounted")（入站 $(fmt_bytes "$din") / 出站 $(fmt_bytes "$dout")）"
  if [ "$TQ_QUOTA" -gt 0 ]; then
    echo "限额：$(fmt_bytes "$TQ_QUOTA")"
    rem=$(( TQ_QUOTA - dcounted ))
    [ "$rem" -lt 0 ] && rem=0
    echo "剩余：$(fmt_bytes "$rem")"
  else
    echo "限额：不限"
    echo "剩余：不限"
  fi
  if [ "$TQ_LIMIT" = "throttle" ]; then
    echo "限制：限速（超限后降到 $(fmt_bytes "$TQ_RATE")/s）"
  else
    echo "限制：阻断"
  fi
  if [ "$TQ_QUOTA" -gt 0 ] && [ "$dcounted" -ge "$TQ_QUOTA" ]; then
    if [ "$TQ_LIMIT" = "throttle" ]; then
      echo "状态：已超限（限速 $(fmt_bytes "$TQ_RATE")/s）"
    else
      echo "状态：已超限（阻断）"
    fi
  else
    echo "状态：正常"
  fi
}
if [ "$0" = "${BASH_SOURCE[0]}" ]; then
  case "${1:-run}" in
    run) run_watch ;;
    status) show_status ;;
    clear) tc_clear ;;
    *) run_watch ;;
  esac
fi
WATCHEOF
  chmod 700 "$TQ_WATCH"
  if [ "$INIT_SYS" = "openrc" ]; then
    mkdir -p /etc/crontabs
    if ! grep -q "traffic-watch run" /etc/crontabs/root 2>/dev/null; then
      echo "* * * * * /usr/local/bin/traffic-watch run" >> /etc/crontabs/root
    fi
    if command -v rc-service >/dev/null 2>&1; then
      rc-service crond status >/dev/null 2>&1 || rc-service crond start 2>/dev/null || warn "crond 未运行，流量看守定时任务不会执行"
      rc-update add crond default 2>/dev/null || true
    fi
    return 0
  fi
  cat > /etc/systemd/system/traffic-watch.service <<'SVCEOF'
[Unit]
Description=流量看守
After=network.target
[Service]
Type=oneshot
ExecStart=/usr/local/bin/traffic-watch
[Install]
WantedBy=multi-user.target
SVCEOF
  cat > /etc/systemd/system/traffic-watch.timer <<'TMREOF'
[Unit]
Description=流量看守定时器
[Timer]
OnBootSec=60
OnUnitActiveSec=60
Persistent=true
[Install]
WantedBy=timers.target
TMREOF
  svc_reload
  systemctl enable --now traffic-watch.timer 2>/dev/null || true
}

cleanup_xray() {
  svc_stop xray || true
  svc_disable xray || true
  rm -f /usr/local/bin/xray /etc/systemd/system/xray.service /etc/systemd/system/xray@.service /etc/init.d/xray 2>/dev/null || true
  rm -rf /usr/local/etc/xray /usr/local/share/xray 2>/dev/null || true
  svc_reload
}

install_singbox_service() {
  if [ "$INIT_SYS" = "openrc" ]; then
    mkdir -p /etc/init.d
    cat > /etc/init.d/sing-box <<'SVCEOF'
#!/sbin/openrc-run
name="sing-box"
description="sing-box"
command="/usr/local/bin/sing-box"
command_args="run -c /usr/local/etc/sing-box/config.json"
command_background=true
pidfile="/run/sing-box.pid"
depend() {
  need net
  after firewall
}
SVCEOF
    chmod +x /etc/init.d/sing-box
    return 0
  fi
  cat > /etc/systemd/system/sing-box.service <<'SVCEOF'
[Unit]
Description=sing-box
After=network.target
[Service]
ExecStart=/usr/local/bin/sing-box run -c /usr/local/etc/sing-box/config.json
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
SVCEOF
  svc_reload
}

ensure_geosite() {
  mkdir -p "$GEOSITE_DIR"
  if [ -s "$GEOSITE_SRS" ]; then return 0; fi
  info "下载谷歌服务名单数据..."
  curl -fsSL -o "$GEOSITE_SRS.tmp" "$GEOSITE_URL" || die "下载 geosite-google.srs 失败"
  [ -s "$GEOSITE_SRS.tmp" ] || die "下载的 geosite-google.srs 为空"
  mv "$GEOSITE_SRS.tmp" "$GEOSITE_SRS"
}

ensure_geoip() {
  mkdir -p "$GEOSITE_DIR"
  if [ -s "$GEOIP_SRS" ]; then return 0; fi
  if ! command -v sing-box >/dev/null 2>&1; then
    warn "sing-box 未安装，谷歌 IP 名单将在添加节点时生成"
    return 0
  fi
  info "下载谷歌 IP 名单数据..."
  local _gj="$GEOSITE_DIR/goog.json.tmp" _src="$GEOSITE_DIR/geoip-google.json.tmp" _n
  download_file "$GEOIP_JSON_URL" "$_gj" || die "下载谷歌 IP 名单失败（goog.json 拉不到，检查网络后重试）"
  [ -s "$_gj" ] || die "下载的谷歌 IP 名单为空"
  jq -e '.prefixes | type == "array" and length > 0' "$_gj" >/dev/null 2>&1 || die "下载的谷歌 IP 名单格式不对（不是有效的 goog.json）"
  jq '{version: 3, rules: [{ip_cidr: [.prefixes[] | (.ipv4Prefix // .ipv6Prefix) // empty]}]}' "$_gj" > "$_src" \
    || die "生成谷歌 IP 规则失败"
  _n="$(jq -r '.rules[0].ip_cidr | length' "$_src" 2>/dev/null || echo 0)"
  [ "$_n" -ge 1 ] 2>/dev/null || die "谷歌 IP 名单里没有可用网段"
  sing-box rule-set compile --output "$GEOIP_SRS.tmp" "$_src" 2>/dev/null \
    || die "编译谷歌 IP 名单失败（sing-box rule-set compile 未通过）"
  [ -s "$GEOIP_SRS.tmp" ] || die "编译出的谷歌 IP 名单为空"
  [ "$(head -c 3 "$GEOIP_SRS.tmp")" = "SRS" ] || die "编译出的谷歌 IP 名单格式不对"
  mv "$GEOIP_SRS.tmp" "$GEOIP_SRS"
  rm -f "$_gj" "$_src"
}

apply_whitelist() {
  local cfg="$1" on="$2"
  if [ "$on" = "1" ]; then
    jq --arg geosite "$GEOSITE_SRS" --arg geoip "$GEOIP_SRS" \
      '.route = {rule_set: [{tag: "geosite-google", type: "local", format: "binary", path: $geosite}, {tag: "geoip-google", type: "local", format: "binary", path: $geoip}], rules: [{rule_set: "geosite-google", outbound: "direct"}, {rule_set: "geoip-google", outbound: "direct"}, {outbound: "blocked"}]}' \
      "$cfg" > "$cfg.tmp" || die "写入白名单规则失败"
  else
    jq 'del(.route)' "$cfg" > "$cfg.tmp" || die "移除白名单规则失败"
  fi
  mv "$cfg.tmp" "$cfg"
}

google_whitelist_state() {
  local v=""
  if [ -f "$TQ_CONF" ]; then
    v="$(grep '^GOOGLE_WHITELIST=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"
  fi
  [ "$v" = "1" ] && echo "1" || echo "0"
}

toggle_google() {
  local cur new_state config_file="/usr/local/etc/sing-box/config.json"
  cur="$(google_whitelist_state)"
  if [ "$cur" = "1" ]; then new_state="0"; else new_state="1"; fi
  if [ "$new_state" = "1" ]; then
    ensure_geosite
    ensure_geoip
  fi
  if [ -f "$TQ_CONF" ]; then
    TQ_MODE=""; TQ_PERIOD=""; TQ_START=""; TQ_LIMIT=""; TQ_QUOTA=""; TQ_RATE=""; TQ_IFACE=""; GOOGLE_WHITELIST=""
    . "$TQ_CONF"
  fi
  GOOGLE_WHITELIST="$new_state"
  write_tq_conf
  if [ -f "$config_file" ]; then
    apply_whitelist "$config_file" "$new_state"
    sing-box check -c "$config_file" || die "配置校验失败"
    svc_restart sing-box
    refresh_ss_info_if_present
  fi
  if [ "$new_state" = "1" ]; then
    echo "谷歌服务：已开启（仅放行谷歌服务，其它挡掉）"
  else
    echo "谷歌服务：已关闭（不限制）"
  fi
}

do_add() {
  local ss_port ss_pass ss_addr ss_link config_file
  local _raw_quota _raw_rate
  if [ "${NO_SS:-0}" = "1" ]; then
    die "已指定 --no-ss，不添加 SS 节点"
  fi
  TQ_MODE="$(norm_tq_mode "${TQ_MODE:-total}")" || die "统计模式无效：$TQ_MODE"
  TQ_PERIOD="$(norm_tq_period "${TQ_PERIOD:-monthly}")" || die "统计周期无效：$TQ_PERIOD"
  TQ_START="${TQ_START:-1}"
  [[ "$TQ_START" =~ ^[0-9]+$ ]] && [ "$TQ_START" -ge 1 ] && [ "$TQ_START" -le 28 ] || die "起始日无效：$TQ_START，应为 1-28"
  TQ_LIMIT="$(norm_tq_limit "${TQ_LIMIT:-block}")" || die "限制模式无效：$TQ_LIMIT"
  _raw_quota="${TQ_QUOTA:-0}"
  TQ_QUOTA="$(parse_quota "$_raw_quota")" || die "限额无效：$_raw_quota"
  _raw_rate="${TQ_RATE:-125K}"
  TQ_RATE="$(parse_bytes "$_raw_rate")" || die "限速值无效：$_raw_rate"
  if [ "$TQ_LIMIT" = "throttle" ] && [ "$TQ_RATE" -le 0 ]; then die "限速模式下限速值必须大于 0"; fi
  TQ_IFACE="${TQ_IFACE:-}"
  if [ -f "$TQ_CONF" ]; then
    local _gw
    _gw="$(grep '^GOOGLE_WHITELIST=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_gw" ] && GOOGLE_WHITELIST="$_gw"
  fi
  if [ -f "$TQ_CONF" ] && [ -f /usr/local/etc/sing-box/config.json ]; then
    local _v
    _v="$(grep '^TQ_MODE=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_v" ] && TQ_MODE="$_v"
    _v="$(grep '^TQ_PERIOD=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_v" ] && TQ_PERIOD="$_v"
    _v="$(grep '^TQ_START=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_v" ] && TQ_START="$_v"
    _v="$(grep '^TQ_LIMIT=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_v" ] && TQ_LIMIT="$_v"
    _v="$(grep '^TQ_QUOTA=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_v" ] && TQ_QUOTA="$_v"
    _v="$(grep '^TQ_RATE=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_v" ] && TQ_RATE="$_v"
    _v="$(grep '^GOOGLE_WHITELIST=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; [ -n "$_v" ] && GOOGLE_WHITELIST="$_v"
    _v="$(grep '^TQ_IFACE=' "$TQ_CONF" 2>/dev/null | cut -d= -f2 || true)"; TQ_IFACE="$_v"
  fi

  if [ -f /usr/local/etc/sing-box/config.json ] && [ "$INTERACTIVE" = 1 ]; then
    local _ow
    _ow="$(ask "已有 SS 节点，添加会覆盖它，继续？[y/N]: " "N")"
    case "$_ow" in
      [Yy]|[Yy][Ee][Ss]) ;;
      *) echo "已取消"; return 0 ;;
    esac
  fi

  ss_port="${SS_PORT:-${PORT:-}}"
  if [ -n "$ss_port" ]; then
    is_port "$ss_port" || die "端口无效：$ss_port"
  else
    while [ -z "$ss_port" ] || ! is_port "$ss_port"; do
      [ -n "$ss_port" ] && warn "端口无效：$ss_port"
      ss_port="$(ask "端口 [默认 443]: " "443")"
    done
  fi
  check_port_free "$ss_port" "sing-box"

  ss_pass="${SS_PASS:-}"
  if [ -z "$ss_pass" ]; then
    ss_pass="$(gen_ss_pass)"
  fi
  is_ss_pass "$ss_pass" || die "SS 密码无效"

  ss_addr="${PUBLIC_IP:-}"
  if [ -z "$ss_addr" ]; then
    info "正在获取公网 IP…"
    ss_addr="$(fetch_url https://api.ipify.org \
      || fetch_url https://ifconfig.me \
      || fetch_url https://icanhazip.com \
      || echo "")"
    ss_addr="$(printf '%s' "$ss_addr" | tr -d ' \r\n')"
  fi
  if [ -z "$ss_addr" ]; then
    warn "无法自动获取公网 IP（三个查询地址都失败），可手动输入，留空就继续（链接里地址为空，节点本身不受影响）"
    if [ -t 0 ]; then
      read -rp "公网 IP（回车跳过）: " ss_addr || ss_addr=""
      ss_addr="$(printf '%s' "$ss_addr" | tr -d ' \r\n')"
    fi
  fi
  if [ -z "$ss_addr" ]; then
    warn "公网 IP 为空：链接里的地址为空，节点已照常安装；想补地址可用 PUBLIC_IP=你的IP 再跑一次添加，或直接改 $INFO_FILE 里的地址"
  fi

  ENABLE_BBR="${ENABLE_BBR:-1}"
  case "$ENABLE_BBR" in
    1|[Yy]*|[Yy][Ee][Ss]) ENABLE_BBR=1 ;;
    *) ENABLE_BBR=0 ;;
  esac

  echo ""
  echo "协议：ss"
  echo "端口：$ss_port"
  echo "加密：aes-128-gcm"
  if [ "$TQ_QUOTA" = "0" ]; then echo "限额：不限"; else echo "限额：$(fmt_bytes "$TQ_QUOTA") / 限制：$(tq_limit_label "$TQ_LIMIT")"; fi
  echo "BBR：$([ "$ENABLE_BBR" = "1" ] && echo 开启 || echo 不开启)"
  echo ""

  if [ "$ENABLE_BBR" = "1" ]; then
    enable_bbr
  else
    info "跳过。"
  fi

  local _deps="curl wget socat unzip jq ca-certificates gnupg openssl iproute2 iptables"
  [ "$PKG_MGR" = "apk" ] && _deps="$_deps coreutils"
  pkg_install $_deps || die "安装依赖失败：请先手动安装依赖再重试（Debian/Ubuntu：apt-get update && apt-get install -y $_deps；Alpine：apk add --no-cache $_deps）"

  cleanup_xray

  if ! command -v sing-box >/dev/null 2>&1; then
    info "安装 sing-box..."
    local _sb_ver="${SINGBOX_VERSION:-1.14.6}" _sb_arch _sb_tar _sb_url
    case "$(uname -m)" in
      x86_64|amd64) _sb_arch="amd64" ;;
      aarch64|arm64) _sb_arch="arm64" ;;
      *) die "不支持的架构：$(uname -m)" ;;
    esac
    _sb_tar="sing-box-${_sb_ver}-linux-${_sb_arch}.tar.gz"
    _sb_url="https://github.com/SagerNet/sing-box/releases/download/v${_sb_ver}/${_sb_tar}"
    curl -fsSL -o "$TMPDIR_WORK/$_sb_tar" "$_sb_url" || die "下载 sing-box 失败"
    tar -xzf "$TMPDIR_WORK/$_sb_tar" -C "$TMPDIR_WORK" || die "解压 sing-box 失败"
    install -m 755 "$TMPDIR_WORK/sing-box-${_sb_ver}-linux-${_sb_arch}/sing-box" /usr/local/bin/sing-box || die "安装 sing-box 失败"
    command -v sing-box >/dev/null 2>&1 || die "安装失败，未找到 sing-box"
  else
    info "已安装：$(sing-box version 2>/dev/null | head -n 1 || echo 未知版本)"
  fi

  config_file="/usr/local/etc/sing-box/config.json"
  mkdir -p /usr/local/etc/sing-box
  if [ -f "$config_file" ]; then
    cp "$config_file" "$config_file.bak.$(date +%Y%m%d%H%M%S)"
    info "旧配置已备份"
  fi
  jq -n --argjson port "$ss_port" --arg pass "$ss_pass" \
    '{
      log: {level: "warn"},
      inbounds: [{
        type: "shadowsocks",
        listen: "0.0.0.0",
        listen_port: $port,
        method: "aes-128-gcm",
        password: $pass
      }],
      outbounds: [
        {type: "direct", tag: "direct"},
        {type: "block", tag: "blocked"}
      ]
    }' > "$config_file.tmp"
  jq -e . "$config_file.tmp" >/dev/null || die "配置不是合法 JSON"
  mv "$config_file.tmp" "$config_file"
  chmod 640 "$config_file" 2>/dev/null || true

  if [ "${GOOGLE_WHITELIST:-0}" = "1" ]; then
    ensure_geosite
    ensure_geoip
    apply_whitelist "$config_file" 1
  fi

  info "校验中..."
  sing-box check -c "$config_file"

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "$ss_port/tcp" || warn "放行 $ss_port/tcp 失败"
    ufw allow "$ss_port/udp" || warn "放行 $ss_port/udp 失败"
  fi

  install_singbox_service
  svc_enable sing-box
  svc_restart sing-box
  sleep 2
  svc_status sing-box || true

  TQ_PORT="$ss_port"
  write_tq_conf
  install_traffic_watch

  ss_link="$(build_ss_link "$ss_pass" "$ss_addr" "$ss_port")"
  write_ss_outputs "$ss_addr" "$ss_port" "$ss_pass" "$ss_link"
  "$TQ_WATCH" run 2>/dev/null || true

  echo ""
  cat "$INFO_FILE"
  echo "配置：$config_file"
  echo "日志：journalctl -u sing-box -f"
  echo "保存到：$INFO_FILE"
}

install_ss_shortcut() {
  rm -f /usr/local/bin/vx /usr/local/bin/vx-install.sh /usr/local/bin/s5 /usr/local/bin/s5-install.sh 2>/dev/null || true
  if ! cat > "$SS_BIN" <<EOF
#!/usr/bin/env bash
SS_URL="$SS_URL"
SS_BACKUP="$SS_BACKUP"
tmp="\$(mktemp)"
if curl -fsSL "\$SS_URL" -o "\$tmp" 2>/dev/null; then
  cp "\$tmp" "\$SS_BACKUP" 2>/dev/null || true
  bash "\$tmp" "\$@"
  rc=\$?
  rm -f "\$tmp"
  exit \$rc
elif [ -f "\$SS_BACKUP" ]; then
  echo "拉取最新脚本失败，使用本地备份"
  bash "\$SS_BACKUP" "\$@"
else
  echo "拉取最新脚本失败，且没有本地备份" >&2
  exit 1
fi
EOF
  then
    warn "写入 $SS_BIN 失败"
  fi
  chmod +x "$SS_BIN" 2>/dev/null || true
  if [ "${1:-}" = "nodownload" ]; then
    return 0
  fi
  local _ss_tmp
  _ss_tmp="$(mktemp)"
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    warn "保存 ss 备份失败（curl 和 wget 都没装），ss 离线时无法用备份打开菜单"
  elif ! download_file "$SS_URL" "$_ss_tmp"; then
    warn "保存 ss 备份失败（GitHub 连不上），ss 离线时无法用备份打开菜单"
  elif ! bash -n "$_ss_tmp" 2>/dev/null; then
    warn "保存 ss 备份失败（下载的脚本校验未通过），ss 离线时无法用备份打开菜单"
  else
    cp "$_ss_tmp" "$SS_BACKUP" 2>/dev/null || warn "保存 ss 备份失败（写入备份文件失败）"
  fi
  rm -f "$_ss_tmp"
}

update_script() {
  local _upd_tmp
  _upd_tmp="$(mktemp)"
  if ! curl -fsSL "$SS_URL" -o "$_upd_tmp" 2>/dev/null; then
    rm -f "$_upd_tmp"
    die "更新失败：下载最新脚本失败"
  fi
  if ! bash -n "$_upd_tmp" 2>/dev/null; then
    rm -f "$_upd_tmp"
    die "更新失败：下载的脚本校验未通过，已保留旧脚本"
  fi
  if cmp -s "$_upd_tmp" "$SS_BACKUP" 2>/dev/null; then
    rm -f "$_upd_tmp"
    info "脚本已是最新，无需更新"
    return 0
  fi
  cp "$_upd_tmp" "$SS_BACKUP" || die "更新失败：写入 $SS_BACKUP 失败"
  chmod +x "$SS_BACKUP" 2>/dev/null || true
  rm -f "$_upd_tmp"
  install_ss_shortcut nodownload
  info "脚本已更新到最新，节点配置未变"
}

fetch_url() {
  local url="$1" out=""
  if command -v curl >/dev/null 2>&1; then
    out="$(curl -4s --max-time 5 "$url" 2>/dev/null || true)"
    [ -n "$out" ] && { printf '%s' "$out"; return 0; }
  fi
  if command -v wget >/dev/null 2>&1; then
    out="$(wget -qO- --timeout=5 "$url" 2>/dev/null || true)"
    [ -n "$out" ] && { printf '%s' "$out"; return 0; }
  fi
  return 1
}

download_file() {
  local url="$1" out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$out" 2>/dev/null && return 0
  fi
  if command -v wget >/dev/null 2>&1; then
    wget -q "$url" -O "$out" 2>/dev/null && return 0
  fi
  return 1
}

ensure_deps() {
  local missing="" c
  for c in curl wget jq openssl; do
    command -v "$c" >/dev/null 2>&1 || missing="${missing:+$missing }$c"
  done
  [ -z "$missing" ] && return 0
  info "安装缺失依赖：$missing"
  if [ -z "$PKG_MGR" ]; then
    die "安装依赖失败：没找到包管理器（apt-get/apk/dnf/yum），请先手动安装 $missing 再重试"
  fi
  pkg_install $missing || die "安装依赖失败：包管理器安装未通过（缺：$missing），请先手动安装 $missing 再重试"
  for c in $missing; do
    command -v "$c" >/dev/null 2>&1 || die "安装依赖失败：$c 仍未安装，请先手动安装 $c 再重试"
  done
}

if [ "$(id -u)" -ne 0 ]; then
  die "需要 root"
fi
NO_SS="${NO_SS:-0}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --ss-port=*) SS_PORT="${1#*=}"; shift ;;
    --ss-port) [ "$#" -ge 2 ] || die "--ss-port 需要一个值"; SS_PORT="$2"; shift 2 ;;
    --ss-pass=*) SS_PASS="${1#*=}"; shift ;;
    --ss-pass) [ "$#" -ge 2 ] || die "--ss-pass 需要一个值"; SS_PASS="$2"; shift 2 ;;
    --no-ss) NO_SS=1; shift ;;
    --) shift; break ;;
    *) break ;;
  esac
done
if [ "$#" -gt 0 ] && { [ "$1" = "-h" ] || [ "$1" = "--help" ]; }; then
  echo "用法：./install.sh"
  echo "SS 一键安装：Shadowsocks 代理 + 整机流量统计"
  echo "动作：add view edit delete traffic-settings google update"
  echo "环境变量：PORT ENABLE_BBR ACTION PUBLIC_IP TQ_MODE TQ_PERIOD TQ_START TQ_LIMIT TQ_QUOTA TQ_RATE TQ_IFACE SS_PORT SS_PASS NO_SS"
  echo "参数：--ss-port 端口（默认 443） --ss-pass 密码（默认随机） --no-ss 跳过 SS"
  exit 0
fi
if [ "$#" -gt 0 ] && [ "$1" = "--show-traffic" ]; then traffic_status; exit 0; fi
if [ "$#" -gt 0 ] && [ "$1" = "update" ] && [ -z "${ACTION:-}" ]; then ACTION="update"; fi

if [ -f /etc/os-release ]; then
  . /etc/os-release
  _os_id="${SS_OS_ID:-${ID:-}}"
  case "$_os_id" in
    debian|ubuntu|alpine) ;;
    *) die "仅支持 Debian/Ubuntu/Alpine，当前：${_os_id:-未知}" ;;
  esac
else
  die "无法识别系统"
fi
ensure_deps

SS_URL="${SS_URL:-https://raw.githubusercontent.com/bestmiao/ss/main/install.sh}"
SS_BIN="${SS_BIN:-/usr/local/bin/ss}"
SS_BACKUP="${SS_BACKUP:-/usr/local/bin/ss-install.sh}"
if [ "${ACTION:-}" = "update" ]; then
  install_ss_shortcut nodownload
else
  install_ss_shortcut
fi

ACTION="${ACTION:-}"
INTERACTIVE=0
[ -z "$ACTION" ] && INTERACTIVE=1
while :; do
  if [ "$INTERACTIVE" = 1 ]; then
    echo ""
    echo "== Shadowsocks 服务端管理（输入 ss 呼出） =="
    echo "  1) 添加节点"
    echo "  2) 查看节点"
    echo "  3) 编辑节点"
    echo "  4) 删除节点"
    echo "  5) 流量设置"
    if [ "$(google_whitelist_state)" = "1" ]; then
      echo "  6) 谷歌服务（当前：开）"
    else
      echo "  6) 谷歌服务（当前：关）"
    fi
    echo "  7) 更新脚本"
    echo "  8) 退出脚本"
    menu_ans=""
    if ! read -rp "请选择 [1-8，默认 2]: " menu_ans; then
      echo ""
      exit 0
    fi
    ACTION="${menu_ans:-2}"
    case "$ACTION" in
      1|add|install) ACTION="add" ;;
      2|view|show) ACTION="view" ;;
      3|edit|modify) ACTION="edit" ;;
      4|delete) ACTION="delete" ;;
      5|traffic-settings|tq) ACTION="traffic-settings" ;;
      6|google) ACTION="google" ;;
      7|update) ACTION="update" ;;
      8|exit|quit) exit 0 ;;
      *) ACTION="view" ;;
    esac
  fi
  case "$ACTION" in
    add|install)
      info "添加节点"
      do_add
      ;;
    view|show|edit|modify|delete)
      if [ ! -f /usr/local/etc/sing-box/config.json ]; then
        echo "没有节点，请先选 1 添加节点"
        if [ "$INTERACTIVE" = 1 ]; then
          continue
        else
          exit 1
        fi
      fi
      case "$ACTION" in
        view|show) show_info ;;
        edit|modify) edit_node ;;
        delete) delete_node ;;
      esac
      ;;
    traffic-settings) edit_traffic ;;
    google) toggle_google ;;
    update) update_script ;;
    traffic) traffic_status ;;
    *) die "ACTION 无效：$ACTION" ;;
  esac
  [ "$INTERACTIVE" = 0 ] && exit 0
done
