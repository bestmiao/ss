#!/usr/bin/env bash
T=/tmp/vx-traffic-test
export TZ=UTC
export TQ_TEST_ROOT="$T/run"
export TQ_SYSFS_ROOT="$T/run/sysfs"
export TQ_IFACE=eth0
export PATH="$T/bin:$PATH"
export HOME="$T/home"
export LC_ALL=C
export SS_BIN="$T/ssbin/ss"
export SS_BACKUP="$T/ssbin/ss-install.sh"
mkdir -p "$T/ssbin"
mkdir -p "$T/bin"
cp -f /home/hatch/workspace/vx/tests/bin/* "$T/bin/"
chmod +x "$T/bin/"* 2>/dev/null || true
SYSFS="$T/run/sysfs"
nic_set() {
  mkdir -p "$SYSFS/eth0/statistics"
  printf '%s' "$1" > "$SYSFS/eth0/statistics/rx_bytes"
  printf '%s' "$2" > "$SYSFS/eth0/statistics/tx_bytes"
}

PASS=0
FAIL=0
SCRIPT=/home/hatch/workspace/vx/install.sh
WATCH=/usr/local/bin/traffic-watch
CONF=/usr/local/etc/sing-box/traffic.conf
STATE=/usr/local/etc/sing-box/traffic.json
SCONF=/usr/local/etc/sing-box/config.json
INFO=/root/ss-info.txt
GEOSITE=/usr/local/share/sing-box/geosite-google.srs
GEOIP=/usr/local/share/sing-box/geoip-google.srs

check() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "PASS: $name"; else FAIL=$((FAIL+1)); echo "FAIL: $name"; fi
}
check_out() {
  local name="$1" file="$2" pat="$3"
  if grep -qF "$pat" "$file" 2>/dev/null; then PASS=$((PASS+1)); echo "PASS: $name"; else FAIL=$((FAIL+1)); echo "FAIL: $name"; fi
}
check_no_out() {
  local name="$1" file="$2" pat="$3"
  if grep -qF "$pat" "$file" 2>/dev/null; then FAIL=$((FAIL+1)); echo "FAIL: $name"; else PASS=$((PASS+1)); echo "PASS: $name"; fi
}
check_eq() {
  local name="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then PASS=$((PASS+1)); echo "PASS: $name"; else FAIL=$((FAIL+1)); echo "FAIL: $name (got=$got want=$want)"; fi
}
check_nofile() {
  local name="$1" file="$2"
  if [ ! -e "$file" ]; then PASS=$((PASS+1)); echo "PASS: $name"; else FAIL=$((FAIL+1)); echo "FAIL: $name ($file exists)"; fi
}
ss_link_ok() {
  local file="$1" want_pass="$2" want_ap="$3" link b64 dec pad
  link="$(grep -o 'ss://[^ ]*' "$file" | head -1)"
  [ -n "$link" ] || return 1
  b64="${link#ss://}"
  b64="${b64%%@*}"
  pad=$(( (4 - ${#b64} % 4) % 4 ))
  case "$pad" in
    1) b64="${b64}===" ;;
    2) b64="${b64}==" ;;
    3) b64="${b64}=" ;;
  esac
  dec="$(printf '%s' "$b64" | tr -- '-_' '+/' | openssl base64 -d -A 2>/dev/null)"
  [ "$dec" = "aes-128-gcm:$want_pass" ] || return 1
  case "$link" in
    *"@$want_ap") return 0 ;;
    *) return 1 ;;
  esac
}
no_comments() { [ -z "$(grep '^#' "$SCRIPT" | grep -v '^#!')" ]; }
no_relay() { ! grep -qi "中转\|RELAY\|relay" "$SCRIPT"; }
no_vless() { ! grep -qi "vless\|vmess\|trojan\|ss2022\|xhttp\|reality" "$SCRIPT"; }
no_preset() { ! grep -qi "preset\|套餐\|GCP\|CDT" "$SCRIPT"; }
no_xray_outside_cleanup() {
  [ -z "$(awk '/^cleanup_xray\(\) \{/{f=1} f&&/^\}/{f=0;next} !f' "$SCRIPT" | grep -i xray | grep -v cleanup_xray)" ]
}
no_socks5() { ! grep -qi "socks5\|SOCKS5" "$SCRIPT"; }
no_socks_type() { ! grep -q '"socks"' "$SCRIPT" && ! grep -q "type: \"socks\"" "$SCRIPT"; }
no_vx_refs() {
  local n
  n="$(grep -c "vx" "$SCRIPT" || true)"
  [ "$n" = "1" ] && grep -q "rm -f /usr/local/bin/vx" "$SCRIPT"
}
no_s5_refs() {
  local n
  n="$(grep -c "s5" "$SCRIPT" || true)"
  [ "$n" = "1" ] && grep -q "/usr/local/bin/s5" "$SCRIPT"
}
ss_name_ok() { grep -q "Shadowsocks 服务端管理" "$SCRIPT" && grep -q "bestmiao/ss/main/install.sh" "$SCRIPT"; }

setup_run() {
  rm -rf "$T/run" "$T/home/.acme.sh"
  mkdir -p "$T/run" "$T/home"
  echo 1 > "$T/run/sing-box.active"
  echo 0 > "$T/run/tc.root"
  echo 0 > "$T/run/tc.ingress"
  : > "$T/run/log"
  : > "$T/run/ipt.rules"
  : > "$T/run/ipt.counters"
  mkdir -p "$T/run/sysfs/eth0/statistics"
  echo 0 > "$T/run/sysfs/eth0/statistics/rx_bytes"
  echo 0 > "$T/run/sysfs/eth0/statistics/tx_bytes"
}

clean_sys() {
  rm -rf /usr/local/etc/sing-box /usr/local/share/sing-box /usr/local/etc/xray /usr/local/share/xray
  rm -f /root/ss-info.txt /root/install-info.txt /root/split-a.json /root/split-b.json
  rm -f /usr/local/bin/traffic-watch /usr/local/bin/sing-box /usr/local/bin/xray
  rm -f /usr/local/bin/ss /usr/local/bin/ss-install.sh /usr/local/bin/s5 /usr/local/bin/s5-install.sh /usr/local/bin/vx /usr/local/bin/vx-install.sh
  rm -f /etc/systemd/system/sing-box.service /etc/systemd/system/xray.service /etc/systemd/system/xray@.service
  rm -f /etc/systemd/system/traffic-watch.service /etc/systemd/system/traffic-watch.timer
  rm -f /etc/init.d/sing-box /etc/init.d/xray
  if [ -f /etc/crontabs/root ]; then
    grep -v "traffic-watch run" /etc/crontabs/root > /etc/crontabs/root.tmp 2>/dev/null || true
    mv /etc/crontabs/root.tmp /etc/crontabs/root 2>/dev/null || true
  fi
}

write_conf() {
  mkdir -p "$(dirname "$CONF")"
  cat > "$CONF" <<EOF
TQ_MODE=$1
TQ_PERIOD=$2
TQ_START=$3
TQ_LIMIT=$4
TQ_QUOTA=$5
TQ_RATE=$6
TQ_PORT=$7
TQ_IFACE=
GOOGLE_WHITELIST=${8:-0}
EOF
}

write_sconf() {
  mkdir -p "$(dirname "$SCONF")"
  local port="$1" pass="$2" gw="${3:-0}"
  if [ "$gw" = "1" ]; then
    jq -n --argjson port "$port" --arg pass "$pass" --arg geosite "$GEOSITE" --arg geoip "$GEOIP" \
      '{log:{level:"warn"},inbounds:[{type:"shadowsocks",listen:"0.0.0.0",listen_port:$port,method:"aes-128-gcm",password:$pass}],outbounds:[{type:"direct",tag:"direct"},{type:"block",tag:"blocked"}],route:{rule_set:[{tag:"geosite-google",type:"local",format:"binary",path:$geosite},{tag:"geoip-google",type:"local",format:"binary",path:$geoip}],rules:[{rule_set:"geosite-google",outbound:"direct"},{rule_set:"geoip-google",outbound:"direct"},{outbound:"blocked"}]}}' > "$SCONF"
  else
    jq -n --argjson port "$port" --arg pass "$pass" \
      '{log:{level:"warn"},inbounds:[{type:"shadowsocks",listen:"0.0.0.0",listen_port:$port,method:"aes-128-gcm",password:$pass}],outbounds:[{type:"direct",tag:"direct"},{type:"block",tag:"blocked"}]}' > "$SCONF"
  fi
}

watch() { "$WATCH" "$@"; }
state_get() { jq -r "$1 // empty" "$STATE" 2>/dev/null || true; }
geosite_on() { mkdir -p /usr/local/share/sing-box; printf 'SRS\x01FAKE-GEOSITE-GOOGLE' > "$GEOSITE"; }
geoip_on() { mkdir -p /usr/local/share/sing-box; printf 'SRS\x02FAKE-GEOIP-GOOGLE' > "$GEOIP"; }
add_node() {
  env ACTION=add SS_PORT="${1:-443}" SS_PASS="${2:-testpass123}" \
    PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
    bash "$SCRIPT" < /dev/null > "$T/run/add.out" 2>&1
}

echo "=== T0: script hygiene ==="
check "T0a no descriptive comments" no_comments
check "T0b no relay references" no_relay
check "T0c README exists + ss one-click" grep -q "bestmiao/ss/main/install.sh" /home/hatch/workspace/vx/README.md
check "T0d no vless/vmess/trojan/xhttp/reality" no_vless
check "T0e no preset/gcp/cdt" no_preset
check "T0f no xray outside cleanup_xray" no_xray_outside_cleanup
check "T0g no vx refs except old-shortcut rm" no_vx_refs
check "T0h SS name + ss repo" ss_name_ok
check "T0i no s5 refs except old-shortcut rm" no_s5_refs

echo "=== T1: basic add (explicit creds) ==="
setup_run; clean_sys
mkdir -p /usr/local/etc/xray /usr/local/share/xray
touch /usr/local/bin/xray /usr/local/etc/xray/config.json /etc/systemd/system/xray.service
touch /usr/local/bin/vx /usr/local/bin/vx-install.sh
add_node 8388 testpass123
check_eq "T1a add exit 0" "$?" "0"
check "T1b config valid json" jq -e . "$SCONF"
check_eq "T1c config type shadowsocks" "$(jq -r '.inbounds[0].type' "$SCONF")" "shadowsocks"
check_eq "T1d config port 8388" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "8388"
check_eq "T1e config method aes-128-gcm" "$(jq -r '.inbounds[0].method' "$SCONF")" "aes-128-gcm"
check_eq "T1f config pass" "$(jq -r '.inbounds[0].password' "$SCONF")" "testpass123"
if jq -e '.route' "$SCONF" >/dev/null 2>&1; then FAIL=$((FAIL+1)); echo "FAIL: T1g no route when whitelist off"; else PASS=$((PASS+1)); echo "PASS: T1g no route when whitelist off"; fi
check "T1h info exists" test -f "$INFO"
check_out "T1i info proto ss" "$INFO" "协议：ss"
check_out "T1j info addr" "$INFO" "地址：198.51.100.20"
check_out "T1k info port" "$INFO" "端口：8388"
check_out "T1l info method" "$INFO" "加密：aes-128-gcm"
check_out "T1m info pass" "$INFO" "密码：testpass123"
check_out "T1n info google off" "$INFO" "谷歌服务：关"
check_out "T1o info link" "$INFO" "ss://YWVzLTEyOC1nY206dGVzdHBhc3MxMjM@198.51.100.20:8388"
check "T1p traffic.conf exists" test -f "$CONF"
check_eq "T1q conf TQ_PORT 8388" "$(grep '^TQ_PORT=' "$CONF" | cut -d= -f2)" "8388"
check_eq "T1r conf TQ_QUOTA 0" "$(grep '^TQ_QUOTA=' "$CONF" | cut -d= -f2)" "0"
check_eq "T1s conf TQ_MODE total" "$(grep '^TQ_MODE=' "$CONF" | cut -d= -f2)" "total"
check_eq "T1t conf TQ_PERIOD monthly" "$(grep '^TQ_PERIOD=' "$CONF" | cut -d= -f2)" "monthly"
check_eq "T1u conf TQ_LIMIT block" "$(grep '^TQ_LIMIT=' "$CONF" | cut -d= -f2)" "block"
check_eq "T1v conf TQ_RATE 128000" "$(grep '^TQ_RATE=' "$CONF" | cut -d= -f2)" "128000"
check_eq "T1w conf GOOGLE_WHITELIST 0" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "0"
if grep -q "^TQ_PRESET=" "$CONF" 2>/dev/null; then FAIL=$((FAIL+1)); echo "FAIL: T1x conf no TQ_PRESET"; else PASS=$((PASS+1)); echo "PASS: T1x conf no TQ_PRESET"; fi
check "T1y ss shortcut exists" test -x "$SS_BIN"
check_out "T1z ss shortcut has ss url" "$SS_BIN" "bestmiao/ss/main/install.sh"
check_nofile "T1aa old vx shortcut removed" /usr/local/bin/vx
check_nofile "T1ab old vx-install removed" /usr/local/bin/vx-install.sh
check "T1ac sing-box service exists" test -f /etc/systemd/system/sing-box.service
check_out "T1ad ufw allow 8388/tcp" "$T/run/ufw.log" "allow 8388/tcp"
check_out "T1ae ufw allow 8388/udp" "$T/run/ufw.log" "allow 8388/udp"
check_nofile "T1af xray binary cleaned" /usr/local/bin/xray
check_nofile "T1ag xray config cleaned" /usr/local/etc/xray/config.json
check_nofile "T1ah xray service cleaned" /etc/systemd/system/xray.service
check_eq "T1ai sing-box active" "$(cat "$T/run/sing-box.active")" "1"
check "T1aj watcher installed" test -x "$WATCH"

echo "=== T2: add with random creds (defaults) ==="
setup_run; clean_sys
env ACTION=add PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add2.out" 2>&1
check_eq "T2a add exit 0" "$?" "0"
check_eq "T2b config port default 443" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "443"
_p="$(jq -r '.inbounds[0].password' "$SCONF")"
if jq -e '.inbounds[0].users' "$SCONF" >/dev/null 2>&1; then FAIL=$((FAIL+1)); echo "FAIL: T2c no users field"; else PASS=$((PASS+1)); echo "PASS: T2c no users field"; fi
if [[ "$_p" =~ ^[0-9a-f]{16}$ ]]; then PASS=$((PASS+1)); echo "PASS: T2d random pass 16 hex"; else FAIL=$((FAIL+1)); echo "FAIL: T2d random pass 16 hex (got=$_p)"; fi
check "T2e link decodes random pass" ss_link_ok "$INFO" "$_p" "198.51.100.20:443"

echo "=== T3: CLI flags ==="
setup_run; clean_sys
env ACTION=add PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" --ss-port 2080 --ss-pass secret1 \
  < /dev/null > "$T/run/add3.out" 2>&1
check_eq "T3a flags exit 0" "$?" "0"
check_eq "T3b flags port 2080" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "2080"
check_eq "T3c flags method aes-128-gcm" "$(jq -r '.inbounds[0].method' "$SCONF")" "aes-128-gcm"
check_eq "T3d flags pass secret1" "$(jq -r '.inbounds[0].password' "$SCONF")" "secret1"
check_out "T3e flags link" "$INFO" "ss://YWVzLTEyOC1nY206c2VjcmV0MQ@198.51.100.20:2080"
setup_run; clean_sys
env ACTION=add PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" --ss-port=2081 --ss-pass=pw123456 \
  < /dev/null > "$T/run/add3b.out" 2>&1
check_eq "T3f equals-form exit 0" "$?" "0"
check_eq "T3g equals-form port 2081" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "2081"
check_eq "T3h equals-form pass pw123456" "$(jq -r '.inbounds[0].password' "$SCONF")" "pw123456"
check_out "T3i equals-form link" "$INFO" "ss://YWVzLTEyOC1nY206cHcxMjM0NTY@198.51.100.20:2081"

echo "=== T4: --no-ss ==="
setup_run; clean_sys
env ACTION=add PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" --no-ss < /dev/null > "$T/run/add4.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T4a --no-ss must fail"; else PASS=$((PASS+1)); echo "PASS: T4a --no-ss must fail"; fi
check_nofile "T4b --no-ss no config" "$SCONF"

echo "=== T5: invalid inputs ==="
setup_run; clean_sys
env ACTION=add SS_PASS="a b" PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add5a.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T5a pass with space must fail"; else PASS=$((PASS+1)); echo "PASS: T5a pass with space must fail"; fi
env ACTION=add SS_PASS="a:b" PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add5b.out" 2>&1
if [ "$?" = "0" ]; then PASS=$((PASS+1)); echo "PASS: T5b pass with colon allowed"; else FAIL=$((FAIL+1)); echo "FAIL: T5b pass with colon allowed"; fi
env ACTION=add SS_PASS="a@b" PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add5c.out" 2>&1
if [ "$?" = "0" ]; then PASS=$((PASS+1)); echo "PASS: T5c pass with @ allowed"; else FAIL=$((FAIL+1)); echo "FAIL: T5c pass with @ allowed"; fi
env ACTION=add SS_PORT=0 PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add5d.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T5d port 0 must fail"; else PASS=$((PASS+1)); echo "PASS: T5d port 0 must fail"; fi
env ACTION=add SS_PORT=70000 PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add5e.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T5e port 70000 must fail"; else PASS=$((PASS+1)); echo "PASS: T5e port 70000 must fail"; fi
env ACTION=add SS_PORT=abc PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add5f.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T5f port abc must fail"; else PASS=$((PASS+1)); echo "PASS: T5f port abc must fail"; fi

echo "=== T6: view ==="
setup_run; clean_sys
add_node 8388 testpass123
env ACTION=view bash "$SCRIPT" < /dev/null > "$T/run/view6.out" 2>&1
check_eq "T6a view exit 0" "$?" "0"
check_out "T6b view proto" "$T/run/view6.out" "协议：ss"
check_out "T6c view port" "$T/run/view6.out" "端口：8388"
check_out "T6d view google off" "$T/run/view6.out" "谷歌服务：关"
check_out "T6e view link" "$T/run/view6.out" "ss://YWVzLTEyOC1nY206dGVzdHBhc3MxMjM@198.51.100.20:8388"

echo "=== T7: edit ==="
setup_run; clean_sys
add_node 8388 testpass123
: > "$T/run/ufw.log"
printf '8443\n\n' | env ACTION=edit bash "$SCRIPT" > "$T/run/edit7a.out" 2>&1
check_eq "T7a1 edit port exit 0" "$?" "0"
check_eq "T7a2 config port 8443" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "8443"
check_eq "T7a3 conf TQ_PORT 8443" "$(grep '^TQ_PORT=' "$CONF" | cut -d= -f2)" "8443"
check_out "T7a4 info port 8443" "$INFO" "端口：8443"
check_out "T7a5 ufw delete old 8388/tcp" "$T/run/ufw.log" "delete allow 8388/tcp"
check_out "T7a6 ufw allow 8443/tcp" "$T/run/ufw.log" "allow 8443/tcp"
check_eq "T7a7 pass kept" "$(jq -r '.inbounds[0].password' "$SCONF")" "testpass123"
printf '\nnewpass123\n' | env ACTION=edit bash "$SCRIPT" > "$T/run/edit7b.out" 2>&1
check_eq "T7b1 edit creds exit 0" "$?" "0"
check_eq "T7b3 config pass newpass123" "$(jq -r '.inbounds[0].password' "$SCONF")" "newpass123"
check_out "T7b4 info method" "$INFO" "加密：aes-128-gcm"
check_out "T7b5 info link new creds" "$INFO" "ss://YWVzLTEyOC1nY206bmV3cGFzczEyMw@198.51.100.20:8443"
setup_run; clean_sys
geosite_on
geoip_on
write_sconf 8388 testpass123 1
write_conf total monthly 1 block 0 128000 8388 1
printf '8444\n\n' | env ACTION=edit bash "$SCRIPT" > "$T/run/edit7c.out" 2>&1
check_eq "T7c1 edit with whitelist exit 0" "$?" "0"
check_eq "T7c2 edit keeps route" "$(jq -r '.route.rule_set[0].tag' "$SCONF")" "geosite-google"
check_eq "T7c5 edit keeps geoip route" "$(jq -r '.route.rule_set[1].tag' "$SCONF")" "geoip-google"
check_eq "T7c6 edit keeps geoip rule" "$(jq -r '.route.rules[1].rule_set' "$SCONF")" "geoip-google"
check_eq "T7c3 edit keeps google flag" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "1"
check_eq "T7c4 edit port 8444" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "8444"

echo "=== T8: delete ==="
setup_run; clean_sys
geosite_on
add_node 8388 testpass123
env ACTION=google bash "$SCRIPT" < /dev/null > "$T/run/goog8.out" 2>&1
check_eq "T8a0 whitelist on before delete" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "1"
: > "$T/run/ufw.log"
printf 'y\n' | env ACTION=delete bash "$SCRIPT" > "$T/run/del8.out" 2>&1
check_eq "T8a delete exit 0" "$?" "0"
check_nofile "T8b config gone" "$SCONF"
check_nofile "T8c traffic.conf gone" "$CONF"
check_nofile "T8d info gone" "$INFO"
check_nofile "T8e geosite gone" "$GEOSITE"
check_nofile "T8e2 geoip gone" "$GEOIP"
check_nofile "T8f sing-box service gone" /etc/systemd/system/sing-box.service
check_out "T8g ufw delete 8388/tcp" "$T/run/ufw.log" "delete allow 8388/tcp"
check_eq "T8h sing-box stopped" "$(cat "$T/run/sing-box.active")" "0"
setup_run; clean_sys
add_node 8388 testpass123
printf '\n' | env ACTION=delete bash "$SCRIPT" > "$T/run/del8b.out" 2>&1
check_eq "T8i cancel exit 0" "$?" "0"
check "T8j cancel keeps config" test -f "$SCONF"

echo "=== T9: traffic-settings ==="
setup_run; clean_sys
add_node 8388 testpass123
printf 'max\nquarterly\n15\nthrottle\n180G\n250K\n' | env ACTION=traffic-settings bash "$SCRIPT" > "$T/run/tq9.out" 2>&1
check_eq "T9a1 traffic-settings exit 0" "$?" "0"
check_eq "T9a2 mode max" "$(grep '^TQ_MODE=' "$CONF" | cut -d= -f2)" "max"
check_eq "T9a3 period quarterly" "$(grep '^TQ_PERIOD=' "$CONF" | cut -d= -f2)" "quarterly"
check_eq "T9a4 start 15" "$(grep '^TQ_START=' "$CONF" | cut -d= -f2)" "15"
check_eq "T9a5 limit throttle" "$(grep '^TQ_LIMIT=' "$CONF" | cut -d= -f2)" "throttle"
check_eq "T9a6 quota 180G" "$(grep '^TQ_QUOTA=' "$CONF" | cut -d= -f2)" "193273528320"
check_eq "T9a7 rate 250K" "$(grep '^TQ_RATE=' "$CONF" | cut -d= -f2)" "256000"
check_eq "T9a8 google flag kept 0" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "0"
setup_run; clean_sys
add_node 8388 testpass123
printf '\n\n\n\n\n\n' | env ACTION=traffic-settings bash "$SCRIPT" > "$T/run/tq9b.out" 2>&1
check_eq "T9b1 keep-all exit 0" "$?" "0"
check_eq "T9b2 mode kept total" "$(grep '^TQ_MODE=' "$CONF" | cut -d= -f2)" "total"
check_eq "T9b3 period kept monthly" "$(grep '^TQ_PERIOD=' "$CONF" | cut -d= -f2)" "monthly"
check_eq "T9b4 quota kept 0" "$(grep '^TQ_QUOTA=' "$CONF" | cut -d= -f2)" "0"

echo "=== T10: watcher enforcement ==="
setup_run
write_conf total monthly 1 block 1000000 128000 8388
rm -f "$STATE"
watch run
check_eq "T10a1 baseline in 0" "$(state_get '.in')" "0"
nic_set 600000 600000
watch run
check_eq "T10a2 counted in 600000" "$(state_get '.in')" "600000"
check_eq "T10a3 counted out 600000" "$(state_get '.out')" "600000"
check_eq "T10a4 over quota enforced block" "$(state_get '.enforced')" "block"
check_eq "T10a5 sing-box stopped" "$(cat "$T/run/sing-box.active")" "0"
write_conf total monthly 1 block 0 128000 8388
watch run
check_eq "T10a6 quota 0 recovers sing-box" "$(cat "$T/run/sing-box.active")" "1"
check_eq "T10a7 enforced cleared" "$(state_get '.enforced')" ""
check_eq "T10a8 counters kept in" "$(state_get '.in')" "600000"
setup_run
write_conf total monthly 1 throttle 1000000 125000 8388
rm -f "$STATE"
watch run
nic_set 600000 600000
watch run
check_eq "T10b1 throttle enforced" "$(state_get '.enforced')" "throttle"
check_eq "T10b2 tc root present" "$(cat "$T/run/tc.root")" "1"
write_conf total monthly 1 throttle 0 125000 8388
watch run
check_eq "T10b3 throttle cleared" "$(state_get '.enforced')" ""
check_eq "T10b4 tc root cleared" "$(cat "$T/run/tc.root")" "0"
setup_run
write_conf max monthly 1 block 1500000 128000 8388
rm -f "$STATE"
watch run
nic_set 1400000 100000
watch run
check_eq "T10c1 max 1400000 < quota, no block" "$(state_get '.enforced')" ""
check_eq "T10c2 sing-box still active" "$(cat "$T/run/sing-box.active")" "1"
nic_set 1400000 200000
watch run
check_eq "T10c3 max still 1400000 < quota" "$(state_get '.enforced')" ""
nic_set 1600000 200000
watch run
check_eq "T10c4 max 1600000 >= quota, block" "$(state_get '.enforced')" "block"
setup_run
write_conf total monthly 1 block 0 128000 8388
rm -f "$STATE"
watch run
nic_set 500000 500000
watch run
check_eq "T10d1 setup in 500000" "$(state_get '.in')" "500000"
write_conf out monthly 1 block 0 128000 8388
watch run
check_eq "T10d2 signature change resets in" "$(state_get '.in')" "0"
check_eq "T10d3 signature change resets out" "$(state_get '.out')" "0"

echo "=== T11: whole-VPS NIC counting ==="
setup_run
write_conf total monthly 1 block 0 128000 8388
rm -f "$STATE"
watch run
nic_set 1000000 2000000
watch run
check_eq "T11a1 in 1000000" "$(state_get '.in')" "1000000"
check_eq "T11a2 out 2000000" "$(state_get '.out')" "2000000"
check_eq "T11a3 scope host" "$(state_get '.scope')" "host"
nic_set 500000 1000000
watch run
check_eq "T11b1 reboot no negative in" "$(state_get '.in')" "1000000"
check_eq "T11b2 reboot no negative out" "$(state_get '.out')" "2000000"
check_eq "T11b3 re-baselined last_in" "$(state_get '.last_in')" "500000"
check_eq "T11b4 re-baselined last_out" "$(state_get '.last_out')" "1000000"
nic_set 600000 1200000
watch run
check_eq "T11b5 after reboot delta in" "$(state_get '.in')" "1100000"
check_eq "T11b6 after reboot delta out" "$(state_get '.out')" "2200000"
setup_run
iptables -A INPUT -p tcp --dport 8388
iptables -A OUTPUT -p tcp --sport 8388
jq -n '{in: 5000000, out: 6000000, last_in: 600000, last_out: 1200000, period_start: 1, period_end: 9999999999, mode: "total", period: "monthly", start_day: 1, port: 8388, enforced: ""}' > "$STATE"
watch run
check_eq "T11c1 scope switch resets in" "$(state_get '.in')" "0"
check_eq "T11c2 scope switch resets out" "$(state_get '.out')" "0"
check_eq "T11c3 scope now host" "$(state_get '.scope')" "host"
if grep -q "dport 8388" "$T/run/ipt.rules" 2>/dev/null; then FAIL=$((FAIL+1)); echo "FAIL: T11c4 old INPUT rule deleted"; else PASS=$((PASS+1)); echo "PASS: T11c4 old INPUT rule deleted"; fi
if grep -q "sport 8388" "$T/run/ipt.rules" 2>/dev/null; then FAIL=$((FAIL+1)); echo "FAIL: T11c5 old OUTPUT rule deleted"; else PASS=$((PASS+1)); echo "PASS: T11c5 old OUTPUT rule deleted"; fi
setup_run
write_conf total monthly 1 block 0 128000 8388
rm -f "$STATE"
watch run
rm -rf "$T/run/sysfs/eth0"
watch run
check_eq "T11d1 unreadable sysfs keeps in 0" "$(state_get '.in')" "0"

echo "=== T12: google whitelist ==="
setup_run; clean_sys
add_node 8388 testpass123
env ACTION=google bash "$SCRIPT" < /dev/null > "$T/run/goog12a.out" 2>&1
check_eq "T12a1 toggle on exit 0" "$?" "0"
check_eq "T12a2 flag 1" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "1"
check "T12a3 geosite downloaded" test -s "$GEOSITE"
check_eq "T12a4 route rule_set tag" "$(jq -r '.route.rule_set[0].tag' "$SCONF")" "geosite-google"
check_eq "T12a5 route rule_set type local" "$(jq -r '.route.rule_set[0].type' "$SCONF")" "local"
check_eq "T12a6 route rule_set format binary" "$(jq -r '.route.rule_set[0].format' "$SCONF")" "binary"
check_eq "T12a7 route rule_set path" "$(jq -r '.route.rule_set[0].path' "$SCONF")" "$GEOSITE"
check_eq "T12a8 rule google -> direct" "$(jq -r '.route.rules[0].outbound' "$SCONF")" "direct"
check_eq "T12a9 rule google match" "$(jq -r '.route.rules[0].rule_set' "$SCONF")" "geosite-google"
check_eq "T12a10 rule else -> blocked" "$(jq -r '.route.rules[2].outbound' "$SCONF")" "blocked"
check_eq "T12a14 geoip rule_set tag" "$(jq -r '.route.rule_set[1].tag' "$SCONF")" "geoip-google"
check_eq "T12a15 geoip rule_set type local" "$(jq -r '.route.rule_set[1].type' "$SCONF")" "local"
check_eq "T12a16 geoip rule_set format binary" "$(jq -r '.route.rule_set[1].format' "$SCONF")" "binary"
check_eq "T12a17 geoip rule_set path" "$(jq -r '.route.rule_set[1].path' "$SCONF")" "$GEOIP"
check_eq "T12a18 rule geoip -> direct" "$(jq -r '.route.rules[1].outbound' "$SCONF")" "direct"
check_eq "T12a19 rule geoip match" "$(jq -r '.route.rules[1].rule_set' "$SCONF")" "geoip-google"
check "T12a20 geoip downloaded" test -s "$GEOIP"
check_out "T12a11 toggle on message" "$T/run/goog12a.out" "谷歌服务：已开启"
check_out "T12a12 info google on" "$INFO" "谷歌服务：开"
check_eq "T12a13 sing-box still active" "$(cat "$T/run/sing-box.active")" "1"
env ACTION=google bash "$SCRIPT" < /dev/null > "$T/run/goog12b.out" 2>&1
check_eq "T12b1 toggle off exit 0" "$?" "0"
check_eq "T12b2 flag 0" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "0"
if jq -e '.route' "$SCONF" >/dev/null 2>&1; then FAIL=$((FAIL+1)); echo "FAIL: T12b3 route removed when off"; else PASS=$((PASS+1)); echo "PASS: T12b3 route removed when off"; fi
check_out "T12b4 toggle off message" "$T/run/goog12b.out" "谷歌服务：已关闭"
check_out "T12b5 info google off" "$INFO" "谷歌服务：关"
setup_run; clean_sys
env ACTION=add GOOGLE_WHITELIST=1 SS_PORT=8388 SS_PASS=testpass123 \
  PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add12c.out" 2>&1
check_eq "T12c1 add with whitelist env exit 0" "$?" "0"
check_eq "T12c2 add applies route" "$(jq -r '.route.rule_set[0].tag' "$SCONF")" "geosite-google"
check_eq "T12c4 add applies geoip route" "$(jq -r '.route.rule_set[1].tag' "$SCONF")" "geoip-google"
check_eq "T12c5 add geoip rule direct" "$(jq -r '.route.rules[1].rule_set' "$SCONF")" "geoip-google"
check "T12c6 add downloads geoip" test -s "$GEOIP"
check_eq "T12c3 add keeps flag 1" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "1"
setup_run; clean_sys
env ACTION=google bash "$SCRIPT" < /dev/null > "$T/run/goog12d.out" 2>&1
check_eq "T12d1 toggle with no node exit 0" "$?" "0"
check_eq "T12d2 flag set 1 with no node" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "1"
add_node 8388 testpass123
check_eq "T12d3 later add applies route" "$(jq -r '.route.rule_set[0].tag' "$SCONF")" "geosite-google"
check_eq "T12d4 later add applies geoip route" "$(jq -r '.route.rule_set[1].tag' "$SCONF")" "geoip-google"
check "T12d5 later add downloads geoip" test -s "$GEOIP"

if [ "${RUN_PTY_TESTS:-0}" = "1" ]; then
echo "=== T13: menu (pty) ==="
setup_run; clean_sys
python3 /home/hatch/workspace/vx/tests/pty-menu.py menu "$T/run/menu13.out"
check_out "T13a1 menu title SS" "$T/run/menu13.out" "Shadowsocks 服务端管理"
check_out "T13a2 menu item 1 add" "$T/run/menu13.out" "1) 添加节点"
check_out "T13a3 menu item 5 traffic" "$T/run/menu13.out" "5) 流量设置"
check_out "T13a4 menu item 6 google off" "$T/run/menu13.out" "6) 谷歌服务（当前：关）"
check_out "T13a5 menu item 8 exit" "$T/run/menu13.out" "8) 退出脚本"
check_no_out "T13a6 menu no preset" "$T/run/menu13.out" "载入预设"
check_no_out "T13a7 menu no vx" "$T/run/menu13.out" "vx"
check_out "T13a8 menu item 7 update" "$T/run/menu13.out" "7) 更新脚本"
python3 /home/hatch/workspace/vx/tests/pty-menu.py menu-loop "$T/run/menu13b.out"
check_out "T13b1 view no node hint" "$T/run/menu13b.out" "没有节点，请先选 1 添加节点"
setup_run; clean_sys
add_node 8388 testpass123
python3 /home/hatch/workspace/vx/tests/pty-menu.py google "$T/run/menu13c.out"
check_out "T13c1 menu google toggle on" "$T/run/menu13c.out" "谷歌服务：已开启"
check_out "T13c2 menu shows google on" "$T/run/menu13c.out" "6) 谷歌服务（当前：开）"
check_eq "T13c3 menu toggle flag 1" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "1"
check_eq "T13c4 menu toggle route" "$(jq -r '.route.rule_set[0].tag' "$SCONF")" "geosite-google"
python3 /home/hatch/workspace/vx/tests/pty-menu.py google "$T/run/menu13d.out"
check_out "T13d1 menu google toggle off" "$T/run/menu13d.out" "谷歌服务：已关闭"
check_eq "T13d2 menu toggle flag 0" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "0"
python3 /home/hatch/workspace/vx/tests/pty-menu.py traffic-settings "$T/run/menu13e.out"
check_out "T13e1 menu traffic-settings done" "$T/run/menu13e.out" "流量设置已更新"
check_eq "T13e2 menu traffic mode max" "$(grep '^TQ_MODE=' "$CONF" | cut -d= -f2)" "max"
check_eq "T13e3 menu traffic quota 180G" "$(grep '^TQ_QUOTA=' "$CONF" | cut -d= -f2)" "193273528320"
setup_run; clean_sys
python3 /home/hatch/workspace/vx/tests/pty-menu.py google-nonode "$T/run/menu13f.out"
check_out "T13f1 menu google no node still toggles" "$T/run/menu13f.out" "谷歌服务：已开启"
check_eq "T13f2 menu google no node flag 1" "$(grep '^GOOGLE_WHITELIST=' "$CONF" | cut -d= -f2)" "1"
else
echo "=== T13: menu (pty) SKIPPED (RUN_PTY_TESTS!=1) ==="
fi

echo "=== T14: update script ==="
setup_run; clean_sys
add_node 8388 testpass123
printf '%s\n' '#!/usr/bin/env bash' 'echo FAKE-NEW-SS-SCRIPT' > "$T/run/fake-install.sh"
cp "$SCONF" "$T/run/sconf.before"
cp "$CONF" "$T/run/conf.before"
cp "$INFO" "$T/run/info.before"
env ACTION=update bash "$SCRIPT" < /dev/null > "$T/run/upd14a.out" 2>&1
check_eq "T14a1 update exit 0" "$?" "0"
check_out "T14a2 backup replaced" "$SS_BACKUP" "FAKE-NEW-SS-SCRIPT"
check "T14a3 backup equals fake" cmp -s "$SS_BACKUP" "$T/run/fake-install.sh"
check "T14a4 sconf unchanged" cmp -s "$SCONF" "$T/run/sconf.before"
check "T14a5 conf unchanged" cmp -s "$CONF" "$T/run/conf.before"
check "T14a6 info unchanged" cmp -s "$INFO" "$T/run/info.before"
check_out "T14a7 updated message" "$T/run/upd14a.out" "脚本已更新到最新"
check_eq "T14a8 sing-box still active" "$(cat "$T/run/sing-box.active")" "1"
check "T14a9 ss shortcut still executable" test -x "$SS_BIN"
check_out "T14a10 ss shortcut has ss url" "$SS_BIN" "bestmiao/ss/main/install.sh"
cp "$T/run/fake-install.sh" "$SS_BACKUP"
env ACTION=update bash "$SCRIPT" < /dev/null > "$T/run/upd14b.out" 2>&1
check_eq "T14b1 already-latest exit 0" "$?" "0"
check_out "T14b2 already-latest message" "$T/run/upd14b.out" "脚本已是最新"
check "T14b3 backup still fake" cmp -s "$SS_BACKUP" "$T/run/fake-install.sh"
printf '%s\n' '#!/usr/bin/env bash' 'if [; then' > "$T/run/fake-install.sh"
printf '%s\n' 'OLD-SCRIPT-SENTINEL' > "$SS_BACKUP"
env ACTION=update bash "$SCRIPT" < /dev/null > "$T/run/upd14c.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T14c1 invalid must fail"; else PASS=$((PASS+1)); echo "PASS: T14c1 invalid must fail"; fi
check_out "T14c2 backup still sentinel" "$SS_BACKUP" "OLD-SCRIPT-SENTINEL"
check_no_out "T14c3 backup has no bad content" "$SS_BACKUP" "if [; then"
check_out "T14c4 verify-failed message" "$T/run/upd14c.out" "校验未通过"
rm -f "$T/run/fake-install.sh"
touch "$T/run/fake-install-fail"
printf '%s\n' 'OLD-SCRIPT-SENTINEL' > "$SS_BACKUP"
env ACTION=update bash "$SCRIPT" < /dev/null > "$T/run/upd14d.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T14d1 download fail must fail"; else PASS=$((PASS+1)); echo "PASS: T14d1 download fail must fail"; fi
check_out "T14d2 backup still sentinel" "$SS_BACKUP" "OLD-SCRIPT-SENTINEL"
check_out "T14d3 download-failed message" "$T/run/upd14d.out" "下载最新脚本失败"
rm -f "$T/run/fake-install-fail"
printf '%s\n' '#!/usr/bin/env bash' 'echo FAKE-NEW-SS-SCRIPT' > "$T/run/fake-install.sh"
printf '%s\n' 'OLD-SCRIPT-SENTINEL' > "$SS_BACKUP"
bash "$SCRIPT" update < /dev/null > "$T/run/upd14e.out" 2>&1
check_eq "T14e1 positional update exit 0" "$?" "0"
check_out "T14e2 backup replaced" "$SS_BACKUP" "FAKE-NEW-SS-SCRIPT"
check_out "T14e3 updated message" "$T/run/upd14e.out" "脚本已更新到最新"
if [ "${RUN_PTY_TESTS:-0}" = "1" ]; then
setup_run; clean_sys
add_node 8388 testpass123
python3 /home/hatch/workspace/vx/tests/pty-menu.py update "$T/run/menu14f.out"
check_out "T14f1 menu shows update item" "$T/run/menu14f.out" "7) 更新脚本"
check_out "T14f2 menu shows exit 8" "$T/run/menu14f.out" "8) 退出脚本"
check_out "T14f3 menu update already-latest" "$T/run/menu14f.out" "脚本已是最新"
check_out "T14f4 backup is fake new" "$SS_BACKUP" "FAKE-NEW-SS-SCRIPT"
else
echo "=== T14f: menu update (pty) SKIPPED (RUN_PTY_TESTS!=1) ==="
fi

echo "=== T15: deps at startup + wget fallback + manual IP ==="
# T15a: clean env — no curl/wget/jq/openssl; startup installs them, backup saved, add works
rm -rf "$T/bin-clean" "$T/sysbin"
mkdir -p "$T/bin-clean" "$T/sysbin"
cp -f /home/hatch/workspace/vx/tests/bin/* "$T/bin-clean/"
rm -f "$T/bin-clean/curl" "$T/bin-clean/wget"
chmod +x "$T/bin-clean/"* 2>/dev/null || true
for d in /usr/bin /bin /usr/local/bin /usr/sbin /sbin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"
    case "$b" in curl|wget|jq|openssl) continue ;; esac
    [ -e "$T/sysbin/$b" ] && continue
    [ -f "$f" ] || continue
    ln -sf "$f" "$T/sysbin/$b" 2>/dev/null || true
  done
done
setup_run; clean_sys
rm -f "$T/ssbin/ss" "$T/ssbin/ss-install.sh"
: > "$T/run/log"
printf '%s\n' '#!/usr/bin/env bash' 'echo FAKE-NEW-SS-SCRIPT' > "$T/run/fake-install.sh"
env PATH="$T/bin-clean:$T/sysbin" TQ_TEST_ROOT="$T/run" TQ_SYSFS_ROOT="$T/run/sysfs" TQ_IFACE=eth0 \
  HOME="$T/home" LC_ALL=C TZ=UTC SS_BIN="$T/ssbin/ss" SS_BACKUP="$T/ssbin/ss-install.sh" \
  ACTION=add SS_PORT=8388 SS_PASS=testpass123 \
  ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add15a.out" 2>&1
check_eq "T15a1 clean-env add exit 0" "$?" "0"
check_out "T15a2 startup installed curl wget jq openssl" "$T/run/log" "apt-get install -y curl wget jq openssl"
check_out "T15a3 backup has fake content" "$T/ssbin/ss-install.sh" "FAKE-NEW-SS-SCRIPT"
check_out "T15a4 info addr" "$INFO" "地址：198.51.100.20"
check "T15a5 config valid json" jq -e . "$SCONF"
check_no_out "T15a6 no curl-not-found" "$T/run/add15a.out" "curl: command not found"
check_no_out "T15a7 no jq-not-found" "$T/run/add15a.out" "jq: command not found"
rm -f "$T/run/fake-install.sh"
# T15b: curl fails on IP services — wget fallback
setup_run; clean_sys
rm -f "$T/ssbin/ss" "$T/ssbin/ss-install.sh"
: > "$T/run/log"
touch "$T/run/fake-ip-fail"
env ACTION=add SS_PORT=8388 SS_PASS=testpass123 \
  PUBLIC_IP= ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add15b.out" 2>&1
check_eq "T15b1 wget-fallback add exit 0" "$?" "0"
check_out "T15b2 info addr via wget" "$INFO" "地址：198.51.100.20"
check_out "T15b3 wget called for ipify" "$T/run/log" "wget -qO- --timeout=5 https://api.ipify.org"
rm -f "$T/run/fake-ip-fail"
# T15c: static checks
check_out "T15c1 backup warn both missing" "$SCRIPT" "保存 ss 备份失败（curl 和 wget 都没装）"
check_out "T15c2 backup warn github" "$SCRIPT" "保存 ss 备份失败（GitHub 连不上）"
check_out "T15c3 backup warn verify" "$SCRIPT" "保存 ss 备份失败（下载的脚本校验未通过）"
check_out "T15c4 download_file defined" "$SCRIPT" "download_file()"
check_out "T15c5 fetch_url defined" "$SCRIPT" "fetch_url()"
check_out "T15c6 ensure_deps defined" "$SCRIPT" "ensure_deps()"
check_out "T15c7 manual IP prompt" "$SCRIPT" "公网 IP（回车跳过）"
check_no_out "T15c8 no later-install warning" "$SCRIPT" "稍后安装"
check_no_out "T15c9 no bare curl ip fetch" "$SCRIPT" "curl -4s --max-time 8 https://api.ipify.org"
# T15d: all IP services fail, stdin not a tty — add still succeeds, warns, empty addr
setup_run; clean_sys
rm -f "$T/ssbin/ss" "$T/ssbin/ss-install.sh"
: > "$T/run/log"
touch "$T/run/fake-ip-fail" "$T/run/fake-wget-fail"
env ACTION=add SS_PORT=8388 SS_PASS=testpass123 \
  PUBLIC_IP= ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add15d.out" 2>&1
check_eq "T15d1 all-ip-fail add exit 0" "$?" "0"
check "T15d2 config valid json" jq -e . "$SCONF"
check_out "T15d3 warns cannot auto-get IP" "$T/run/add15d.out" "无法自动获取公网 IP"
check_out "T15d4 warns empty IP" "$T/run/add15d.out" "公网 IP 为空"
check "T15d5 info exists" test -f "$INFO"
rm -f "$T/run/fake-ip-fail" "$T/run/fake-wget-fail"
# T15e: curl fails for install.sh — wget retries, backup saved
setup_run; clean_sys
add_node 8388 testpass123
rm -f "$T/ssbin/ss-install.sh"
: > "$T/run/log"
printf '%s\n' '#!/usr/bin/env bash' 'echo FAKE-NEW-SS-SCRIPT' > "$T/run/fake-install.sh"
touch "$T/run/fake-install-fail"
env ACTION=view bash "$SCRIPT" < /dev/null > "$T/run/view15e.out" 2>&1
check_out "T15e1 backup has fake content via wget" "$SS_BACKUP" "FAKE-NEW-SS-SCRIPT"
check_out "T15e2 wget called for install.sh" "$T/run/log" "wget -q https://raw.githubusercontent.com/bestmiao/ss/main/install.sh"
rm -f "$T/run/fake-install-fail" "$T/run/fake-install.sh"
# T15f: curl and wget both fail for install.sh — warns GitHub unreachable, continues
setup_run; clean_sys
rm -f "$T/ssbin/ss" "$T/ssbin/ss-install.sh"
: > "$T/run/log"
touch "$T/run/fake-install-fail" "$T/run/fake-wget-install-fail"
env ACTION=view bash "$SCRIPT" < /dev/null > "$T/run/view15f.out" 2>&1
check_out "T15f1 warns github unreachable" "$T/run/view15f.out" "GitHub 连不上"
rm -f "$T/run/fake-install-fail" "$T/run/fake-wget-install-fail"

echo "=== T16: geoip google whitelist ==="
# T16a: toggle on builds both rule files; config has both rule_sets; sing-box check passes
setup_run; clean_sys
add_node 8388 testpass123
env ACTION=google bash "$SCRIPT" < /dev/null > "$T/run/goog16a.out" 2>&1
check_eq "T16a1 toggle on exit 0" "$?" "0"
check "T16a2 geosite exists" test -s "$GEOSITE"
check "T16a3 geoip exists" test -s "$GEOIP"
check_eq "T16a4 rule_set count" "$(jq -r '.route.rule_set | length' "$SCONF")" "2"
check_eq "T16a5 geosite tag" "$(jq -r '.route.rule_set[0].tag' "$SCONF")" "geosite-google"
check_eq "T16a6 geoip tag" "$(jq -r '.route.rule_set[1].tag' "$SCONF")" "geoip-google"
check_eq "T16a7 rules count" "$(jq -r '.route.rules | length' "$SCONF")" "3"
check_eq "T16a8 geoip rule direct" "$(jq -r '.route.rules[1].outbound' "$SCONF")" "direct"
check_eq "T16a9 blocked last" "$(jq -r '.route.rules[2].outbound' "$SCONF")" "blocked"
sing-box check -c "$SCONF" >/dev/null 2>&1
check_eq "T16a10 sing-box check passes with whitelist" "$?" "0"
# T16b: goog.json download fails (curl + wget) — add with whitelist dies clearly, no half whitelist
setup_run; clean_sys
touch "$T/run/fake-goog-fail" "$T/run/fake-wget-goog-fail"
env ACTION=add GOOGLE_WHITELIST=1 SS_PORT=8388 SS_PASS=testpass123 \
  PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add16b.out" 2>&1
if [ "$?" = "0" ]; then FAIL=$((FAIL+1)); echo "FAIL: T16b1 geoip download fail must fail add"; else PASS=$((PASS+1)); echo "PASS: T16b1 geoip download fail must fail add"; fi
check_out "T16b2 clear geoip error message" "$T/run/add16b.out" "下载谷歌 IP 名单失败"
if jq -e '.route' "$SCONF" >/dev/null 2>&1; then FAIL=$((FAIL+1)); echo "FAIL: T16b3 no half whitelist route"; else PASS=$((PASS+1)); echo "PASS: T16b3 no half whitelist route"; fi
check_nofile "T16b4 no geoip file on failure" "$GEOIP"
rm -f "$T/run/fake-goog-fail" "$T/run/fake-wget-goog-fail"
# T16c: curl fails for goog.json, wget fallback still builds geoip
setup_run; clean_sys
touch "$T/run/fake-goog-fail"
env ACTION=add GOOGLE_WHITELIST=1 SS_PORT=8388 SS_PASS=testpass123 \
  PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add16c.out" 2>&1
check_eq "T16c1 wget-fallback add exit 0" "$?" "0"
check "T16c2 geoip built via wget" test -s "$GEOIP"
check_eq "T16c3 geoip tag via wget" "$(jq -r '.route.rule_set[1].tag' "$SCONF")" "geoip-google"
rm -f "$T/run/fake-goog-fail"
# T16d: static checks
check_out "T16d1 goog.json url" "$SCRIPT" "gstatic.com/ipranges/goog.json"
check_out "T16d2 ensure_geoip defined" "$SCRIPT" "ensure_geoip()"
check_out "T16d3 geoip in apply_whitelist" "$SCRIPT" "geoip-google"
check_out "T16d4 delete removes geoip" "$SCRIPT" '"$GEOIP_SRS"'
check_out "T16d5 geoip srs var" "$SCRIPT" 'GEOIP_SRS='
check_out "T16d6 rule-set compile" "$SCRIPT" "rule-set compile"

echo "=== T17: shadowsocks specifics ==="
setup_run; clean_sys
add_node 443 testpass123
check_eq "T17a1 inbound type shadowsocks" "$(jq -r '.inbounds[0].type' "$SCONF")" "shadowsocks"
check_eq "T17a2 method aes-128-gcm" "$(jq -r '.inbounds[0].method' "$SCONF")" "aes-128-gcm"
check_eq "T17a3 default port 443" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "443"
if jq -e '.inbounds[0].users' "$SCONF" >/dev/null 2>&1; then FAIL=$((FAIL+1)); echo "FAIL: T17a4 no users field"; else PASS=$((PASS+1)); echo "PASS: T17a4 no users field"; fi
check "T17a5 link decodes" ss_link_ok "$INFO" "testpass123" "198.51.100.20:443"
check_out "T17a6 info proto ss" "$INFO" "协议：ss"
check_out "T17a7 info method" "$INFO" "加密：aes-128-gcm"
check_no_out "T17a8 info no username" "$INFO" "用户名"
check "T17a9 sing-box check passes" sing-box check -c "$SCONF"
check "T17b1 no socks5 string in script" no_socks5
check "T17b2 no socks inbound type in script" no_socks_type

echo "=== T18: add-node hang bug (miao machine) ==="
# 回归：选 1 添加节点、输完端口后卡死无输出。原因：check_port_free 用带 -p 的
# ss 拖很久、fetch_url 三个地址依次试最长 24 秒全程静默、openssl rand 熵不够会堵。
# 修法：/proc/net/tcp 优先（不带 -p）、取 IP 前打印进度、每地址超时 5 秒、
# gen_ss_pass 优先 /dev/urandom。
# T18a: ss 不可用 + 全部 IP 查询失败，添加不卡死、走到手动输入那步、配置有效
setup_run; clean_sys
rm -rf "$T/bin-noss" "$T/sysbin-noss"
mkdir -p "$T/bin-noss" "$T/sysbin-noss"
cp -f /home/hatch/workspace/vx/tests/bin/* "$T/bin-noss/"
rm -f "$T/bin-noss/ss"
chmod +x "$T/bin-noss/"* 2>/dev/null || true
for d in /usr/bin /bin /usr/local/bin /usr/sbin /sbin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"
    case "$b" in curl|wget|jq|openssl|ss) continue ;; esac
    [ -e "$T/sysbin-noss/$b" ] && continue
    [ -f "$f" ] || continue
    ln -sf "$f" "$T/sysbin-noss/$b" 2>/dev/null || true
  done
done
touch "$T/run/fake-ip-fail" "$T/run/fake-wget-fail"
: > "$T/run/log"
_start18="$(date +%s)"
env PATH="$T/bin-noss:$T/sysbin-noss" TQ_TEST_ROOT="$T/run" TQ_SYSFS_ROOT="$T/run/sysfs" TQ_IFACE=eth0 \
  HOME="$T/home" LC_ALL=C TZ=UTC SS_BIN="$T/ssbin/ss" SS_BACKUP="$T/ssbin/ss-install.sh" \
  ACTION=add SS_PORT=8443 SS_PASS=testpass123 \
  PUBLIC_IP= ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add18.out" 2>&1
_rc18=$?
_end18="$(date +%s)"
check_eq "T18a1 ss-missing + ip-fail add exit 0" "$_rc18" "0"
check "T18a2 config valid json" jq -e . "$SCONF"
check_eq "T18a3 config port 8443" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "8443"
check_out "T18a4 progress printed before IP fetch" "$T/run/add18.out" "正在获取公网 IP"
check_out "T18a5 warns cannot auto-get IP" "$T/run/add18.out" "无法自动获取公网 IP"
check_out "T18a6 warns empty IP" "$T/run/add18.out" "公网 IP 为空"
check_no_out "T18a7 no -p ss call" "$T/run/log" "ss -ltnpH"
check_no_out "T18a8 no ss call at all" "$T/run/log" "ss -ltn"
if [ $(( _end18 - _start18 )) -le 15 ]; then PASS=$((PASS+1)); echo "PASS: T18a9 add finished within 15s ($(( _end18 - _start18 ))s)"; else FAIL=$((FAIL+1)); echo "FAIL: T18a9 add finished within 15s (took $(( _end18 - _start18 ))s)"; fi
rm -f "$T/run/fake-ip-fail" "$T/run/fake-wget-fail"
# T18b: 静态检查：fetch 超时 5 秒、/dev/urandom 优先、取 IP 前有进度输出
check_out "T18b1 fetch curl timeout 5" "$SCRIPT" "curl -4s --max-time 5"
check_out "T18b2 fetch wget timeout 5" "$SCRIPT" "wget -qO- --timeout=5"
check_out "T18b3 gen_ss_pass uses urandom" "$SCRIPT" "/dev/urandom"
check_out "T18b4 IP fetch progress message" "$SCRIPT" "正在获取公网 IP"
check_no_out "T18b5 no ss -ltnpH in script" "$SCRIPT" "ss -ltnpH"

echo "=== T19: Alpine support ==="
# T19a: Alpine 环境（apk + rc-service，无 systemctl/apt-get/ss），添加节点走通
setup_run; clean_sys
rm -rf "$T/bin-alpine" "$T/sysbin-alpine"
mkdir -p "$T/bin-alpine" "$T/sysbin-alpine"
cp -f /home/hatch/workspace/vx/tests/bin/* "$T/bin-alpine/"
rm -f "$T/bin-alpine/systemctl" "$T/bin-alpine/apt-get" "$T/bin-alpine/ss" "$T/bin-alpine/curl" "$T/bin-alpine/wget"
chmod +x "$T/bin-alpine/"* 2>/dev/null || true
for d in /usr/bin /bin /usr/local/bin /usr/sbin /sbin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"
    case "$b" in curl|wget|jq|openssl|ss|systemctl|apt-get) continue ;; esac
    [ -e "$T/sysbin-alpine/$b" ] && continue
    [ -f "$f" ] || continue
    ln -sf "$f" "$T/sysbin-alpine/$b" 2>/dev/null || true
  done
done
: > "$T/run/log"
echo 0 > "$T/run/crond.active"
env PATH="$T/bin-alpine:$T/sysbin-alpine" TQ_TEST_ROOT="$T/run" TQ_SYSFS_ROOT="$T/run/sysfs" TQ_IFACE=eth0 \
  HOME="$T/home" LC_ALL=C TZ=UTC SS_BIN="$T/ssbin/ss" SS_BACKUP="$T/ssbin/ss-install.sh" \
  SS_OS_ID=alpine ACTION=add SS_PORT=443 SS_PASS=testpass123 \
  PUBLIC_IP=198.51.100.20 ENABLE_BBR=0 TQ_QUOTA=0 \
  bash "$SCRIPT" < /dev/null > "$T/run/add19.out" 2>&1
check_eq "T19a1 alpine add exit 0" "$?" "0"
check "T19a2 config valid json" jq -e . "$SCONF"
check_eq "T19a3 alpine config port 443" "$(jq -r '.inbounds[0].listen_port' "$SCONF")" "443"
check_out "T19a4 ensure_deps used apk" "$T/run/log" "apk add --no-cache curl wget jq openssl"
check_out "T19a5 full deps via apk" "$T/run/log" "apk add --no-cache curl wget socat unzip jq ca-certificates gnupg openssl iproute2 iptables coreutils"
check "T19a6 openrc init script exists" test -x /etc/init.d/sing-box
check_out "T19a7 init script runs sing-box" /etc/init.d/sing-box "command_args=\"run -c /usr/local/etc/sing-box/config.json\""
check_out "T19a8 rc-update add sing-box" "$T/run/log" "rc-update add sing-box default"
check_out "T19a9 rc-service restart sing-box" "$T/run/log" "rc-service sing-box restart"
check_out "T19a10 crond started for traffic watch" "$T/run/log" "rc-service crond start"
check "T19a11 traffic cron line exists" grep -q "traffic-watch run" /etc/crontabs/root
check_no_out "T19a12 no systemctl calls" "$T/run/log" "systemctl"
check_no_out "T19a13 no apt-get calls" "$T/run/log" "apt-get"
check_nofile "T19a14 no systemd unit on alpine" /etc/systemd/system/sing-box.service
# T19b: Alpine 上删除节点清掉 OpenRC 服务和 cron 行
env PATH="$T/bin-alpine:$T/sysbin-alpine" TQ_TEST_ROOT="$T/run" TQ_SYSFS_ROOT="$T/run/sysfs" TQ_IFACE=eth0 \
  HOME="$T/home" LC_ALL=C TZ=UTC SS_BIN="$T/ssbin/ss" SS_BACKUP="$T/ssbin/ss-install.sh" \
  SS_OS_ID=alpine ACTION=delete \
  bash "$SCRIPT" <<'EOF' > "$T/run/del19.out" 2>&1
y
EOF
check_eq "T19b1 alpine delete exit 0" "$?" "0"
check_nofile "T19b2 init script removed" /etc/init.d/sing-box
check_no_out "T19b3 cron line removed" /etc/crontabs/root "traffic-watch run"
# T19c: 静态检查
check_out "T19c1 detect_init defined" "$SCRIPT" "detect_init()"
check_out "T19c2 detect_pkg defined" "$SCRIPT" "detect_pkg()"
check_out "T19c3 pkg_install defined" "$SCRIPT" "pkg_install()"
check_out "T19c4 os check allows alpine" "$SCRIPT" "debian|ubuntu|alpine"
check_out "T19c5 openrc init in install_singbox_service" "$SCRIPT" "/etc/init.d/sing-box"
check_out "T19c6 cron in install_traffic_watch" "$SCRIPT" "/etc/crontabs/root"

echo "=== T20: one-click bootstrap (bare system) ==="
# T20a: 从 README 里抠出一键启动命令，在裸环境（只有 apk，没有 curl/wget/bash）下跑通
setup_run; clean_sys
rm -rf "$T/bare" "$T/bare-sys"
mkdir -p "$T/bare" "$T/bare-sys"
cp -f /home/hatch/workspace/vx/tests/bin/apk "$T/bare/apk"
cp -f /home/hatch/workspace/vx/tests/bin/curl "$T/bare/curl.orig"
chmod +x "$T/bare/apk" 2>/dev/null || true
rm -f "$T/bare/curl"
for d in /usr/bin /bin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"
    case "$b" in curl|wget|bash|sh|apt-get|dnf|yum|systemctl) continue ;; esac
    [ -e "$T/bare-sys/$b" ] && continue
    [ -f "$f" ] || continue
    ln -sf "$f" "$T/bare-sys/$b" 2>/dev/null || true
  done
done
ln -sf /bin/sh "$T/bare/sh" 2>/dev/null || true
: > "$T/run/log"
printf '%s\n' '#!/usr/bin/env bash' 'echo BOOTSTRAP-RAN-INSTALL-SCRIPT' > "$T/run/fake-install.sh"
sed -n '/^```bash$/,/^```$/p' /home/hatch/workspace/vx/README.md | sed '1d;$d' > "$T/run/bootstrap.sh"
env PATH="$T/bare:$T/bare-sys" TQ_TEST_ROOT="$T/run" \
  sh "$T/run/bootstrap.sh" > "$T/run/boot20.out" 2>&1
check_eq "T20a1 bootstrap exit 0" "$?" "0"
check_out "T20a2 bootstrap installed curl+bash via apk" "$T/run/log" "apk add --no-cache curl bash"
check "T20a3 apk provided bash" test -x "$T/bare/bash"
check_out "T20a4 bootstrap ran the install script" "$T/run/boot20.out" "BOOTSTRAP-RAN-INSTALL-SCRIPT"
check_out "T20a5 bootstrap downloaded install.sh" "$T/run/log" "curl -fsSL https://raw.githubusercontent.com/bestmiao/ss/main/install.sh"
rm -f "$T/run/fake-install.sh"
# T20b: 静态检查：README 里有一键启动命令（先装依赖再下脚本），且能在 sh 下跑
check_out "T20b1 readme has bootstrap" /home/hatch/workspace/vx/README.md "apk add --no-cache curl bash"
check_out "T20b2 readme has bash check" /home/hatch/workspace/vx/README.md "command -v bash"
check_out "T20b3 readme downloads ss install.sh" /home/hatch/workspace/vx/README.md "bestmiao/ss/main/install.sh"
check_no_out "T20b4 readme has no sudo" /home/hatch/workspace/vx/README.md "sudo"
check "T20b5 bootstrap is valid sh" sh -n "$T/run/bootstrap.sh"
# T20c: 裸 Debian/Ubuntu（只有 apt-get，没有 curl/wget/bash），bootstrap 经 apt-get 一次装齐 curl+bash 后跑通
setup_run; clean_sys
rm -rf "$T/bare" "$T/bare-sys"
mkdir -p "$T/bare" "$T/bare-sys"
cp -f /home/hatch/workspace/vx/tests/bin/apt-get "$T/bare/apt-get"
cp -f /home/hatch/workspace/vx/tests/bin/curl "$T/bare/curl.orig"
chmod +x "$T/bare/apt-get" 2>/dev/null || true
rm -f "$T/bare/curl"
for d in /usr/bin /bin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"
    case "$b" in curl|wget|bash|sh|apt-get|dnf|yum|systemctl) continue ;; esac
    [ -e "$T/bare-sys/$b" ] && continue
    [ -f "$f" ] || continue
    ln -sf "$f" "$T/bare-sys/$b" 2>/dev/null || true
  done
done
ln -sf /bin/sh "$T/bare/sh" 2>/dev/null || true
: > "$T/run/log"
printf '%s\n' '#!/usr/bin/env bash' 'echo BOOTSTRAP-RAN-INSTALL-SCRIPT' > "$T/run/fake-install.sh"
sed -n '/^```bash$/,/^```$/p' /home/hatch/workspace/vx/README.md | sed '1d;$d' > "$T/run/bootstrap.sh"
env PATH="$T/bare:$T/bare-sys" TQ_TEST_ROOT="$T/run" \
  sh "$T/run/bootstrap.sh" > "$T/run/boot20c.out" 2>&1
check_eq "T20c1 bootstrap exit 0" "$?" "0"
check_out "T20c2 bootstrap installed curl+bash via apt-get" "$T/run/log" "apt-get install -y curl bash"
check "T20c3 apt-get provided bash" test -x "$T/bare/bash"
check_out "T20c4 bootstrap ran the install script" "$T/run/boot20c.out" "BOOTSTRAP-RAN-INSTALL-SCRIPT"
check_out "T20c5 bootstrap downloaded install.sh" "$T/run/log" "curl -fsSL https://raw.githubusercontent.com/bestmiao/ss/main/install.sh"
rm -f "$T/run/fake-install.sh"
# T20d: 已有 curl+bash 的系统，bootstrap 不装依赖、直接下载运行
setup_run; clean_sys
rm -rf "$T/bare" "$T/bare-sys"
mkdir -p "$T/bare" "$T/bare-sys"
cp -f /home/hatch/workspace/vx/tests/bin/curl "$T/bare/curl"
cp -f /home/hatch/workspace/vx/tests/bin/wget "$T/bare/wget"
ln -sf /bin/bash "$T/bare/bash" 2>/dev/null || true
ln -sf /bin/sh "$T/bare/sh" 2>/dev/null || true
chmod +x "$T/bare/curl" "$T/bare/wget" 2>/dev/null || true
for d in /usr/bin /bin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"
    case "$b" in curl|wget|bash|sh|apt-get|apk|dnf|yum|systemctl) continue ;; esac
    [ -e "$T/bare-sys/$b" ] && continue
    [ -f "$f" ] || continue
    ln -sf "$f" "$T/bare-sys/$b" 2>/dev/null || true
  done
done
: > "$T/run/log"
printf '%s\n' '#!/usr/bin/env bash' 'echo BOOTSTRAP-RAN-INSTALL-SCRIPT' > "$T/run/fake-install.sh"
sed -n '/^```bash$/,/^```$/p' /home/hatch/workspace/vx/README.md | sed '1d;$d' > "$T/run/bootstrap.sh"
env PATH="$T/bare:$T/bare-sys" TQ_TEST_ROOT="$T/run" \
  sh "$T/run/bootstrap.sh" > "$T/run/boot20d.out" 2>&1
check_eq "T20d1 bootstrap exit 0" "$?" "0"
check_no_out "T20d2 bootstrap did not call a package manager" "$T/run/log" "apt-get install"
check_no_out "T20d3 bootstrap did not call apk" "$T/run/log" "apk add"
check_out "T20d4 bootstrap ran the install script" "$T/run/boot20d.out" "BOOTSTRAP-RAN-INSTALL-SCRIPT"
rm -f "$T/run/fake-install.sh"
# T20e: 安装脚本失败时 bootstrap 透传退出码（不像旧版那样被末尾 rm -f 盖成 0）
setup_run; clean_sys
rm -rf "$T/bare" "$T/bare-sys"
mkdir -p "$T/bare" "$T/bare-sys"
cp -f /home/hatch/workspace/vx/tests/bin/curl "$T/bare/curl"
ln -sf /bin/bash "$T/bare/bash" 2>/dev/null || true
ln -sf /bin/sh "$T/bare/sh" 2>/dev/null || true
chmod +x "$T/bare/curl" 2>/dev/null || true
for d in /usr/bin /bin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"
    case "$b" in curl|wget|bash|sh|apt-get|apk|dnf|yum|systemctl) continue ;; esac
    [ -e "$T/bare-sys/$b" ] && continue
    [ -f "$f" ] || continue
    ln -sf "$f" "$T/bare-sys/$b" 2>/dev/null || true
  done
done
: > "$T/run/log"
printf '%s\n' '#!/usr/bin/env bash' 'echo FAILING-INSTALL' 'exit 3' > "$T/run/fake-install.sh"
sed -n '/^```bash$/,/^```$/p' /home/hatch/workspace/vx/README.md | sed '1d;$d' > "$T/run/bootstrap.sh"
env PATH="$T/bare:$T/bare-sys" TQ_TEST_ROOT="$T/run" \
  sh "$T/run/bootstrap.sh" > "$T/run/boot20e.out" 2>&1
check_eq "T20e1 bootstrap propagates install exit 3" "$?" "3"
check_out "T20e2 failing install ran" "$T/run/boot20e.out" "FAILING-INSTALL"
rm -f "$T/run/fake-install.sh"

echo ""
echo "PASS=$PASS FAIL=$FAIL TOTAL=$((PASS+FAIL))"
[ "$FAIL" = "0" ] || exit 1
