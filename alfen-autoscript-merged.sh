#!/bin/bash
# ═══════════════════════════════════════════════════════════
#  ALFEN AUTOSCRIPT v6.4 - Merged Edition (SlowDNS fixed sesuai kozel)
#  SSH | VLESS | TROJAN | VMESS | SLOWDNS
#
#  CATATAN MERGE:
#  - Bagian SLOWDNS sudah diperbaiki total mengikuti arsitektur
#    kozel yang terbukti jalan (3 layer: HC / 1F / ST + dispatcher),
#    menggantikan logic lama yang cek service "dnstt" & baca 1 pubkey.
#  - Sync akun VLESS/Trojan/VMess ke Xray sekarang pakai jq langsung ke
#    config.json (lihat sync_xray_inbound), TIDAK lagi manggil
#    /usr/local/bin/xray-quota (binary itu memang tidak pernah ada,
#    itu sebabnya akun lama selalu gagal masuk ke Xray walau menu
#    bilang "berhasil"). Pastikan /usr/local/etc/xray/config.json sudah
#    diisi pakai xray-config.json (6 inbound: vless/vmess/trojan x ws/grpc)
#    sebelum pakai menu ini.
#  - Path Trojan WS sudah diperbaiki jadi /trojan-ws (sebelumnya /trojan,
#    tidak sama dengan location nginx conf.d/xray.conf kozel).
#  - m_ssh, addssh/addvless/addtr/addws-auto milik kozel sendiri (isi
#    lengkap) masih belum ada, jadi format akun SSH dasar tetap pakai
#    punya kamu (useradd biasa).
# ═══════════════════════════════════════════════════════════

[ "$(id -u)" -ne 0 ] && { echo "Jalankan sebagai root!"; exit 1; }

R='\033[0m'
B='\033[1m'
RED='\033[1;31m'
GRN='\033[1;32m'
YLW='\033[1;33m'
BLU='\033[1;34m'
CYN='\033[1;36m'
WHT='\033[1;37m'

# === Konfigurasi ===
DOMAIN="natss.biz.id"
NS_DOMAIN="ns.natss.biz.id"
IPVPS="43.128.80.5"
XRAY_CONF="/usr/local/etc/xray/config.json"
XRAY_DOMAIN="/etc/xray/domain"
LOG_FILE="/var/log/tunnel-menu.log"
CACHE_FILE="/tmp/.tunnel-cache"

DB_SSH="/etc/alfen/ssh.db"
DB_XRAY="/etc/alfen/xray.db"
DB_SLOW="/etc/alfen/slowdns.db"
DB_VLESS="/etc/tunnel/vless.db"
DB_TROJAN="/etc/tunnel/trojan.db"
DB_VMESS="/etc/tunnel/vmess.db"

# --- Path SlowDNS ala kozel (3 layer: HC / 1F / ST) ---
SLOWDNS_DIR="/etc/slowdns"
NS_HC_FILE="$SLOWDNS_DIR/ns_hc"
NS_1F_FILE="$SLOWDNS_DIR/ns_1f"
NS_ST_FILE="$SLOWDNS_DIR/ns_st"
PUB_HC_FILE="$SLOWDNS_DIR/pubkey"
PUB_1F_FILE="$SLOWDNS_DIR/pubkey_1f"
PUB_ST_FILE="$SLOWDNS_DIR/pubkey_st"
SLOWDNS_SERVICES=(slowdns dnstt-1ftunnel slowdns-st dns-dispatcher)

mkdir -p /etc/alfen /etc/tunnel /etc/xray /etc/slowdns /var/log /usr/local/bin
touch "$DB_SSH" "$DB_XRAY" "$DB_SLOW" "$DB_VLESS" "$DB_TROJAN" "$DB_VMESS" "$LOG_FILE" 2>/dev/null

log() { echo "[$(date '+%F %T')] $*" >> "$LOG_FILE"; }

# === Helper ===
get_st() {
  if systemctl is-active --quiet "$1" 2>/dev/null; then
    printf '%b' "${GRN}ON ${R}"
  else
    printf '%b' "${RED}OFF${R}"
  fi
}

get_w() {
  local w
  w=$(tput cols 2>/dev/null || echo 75)
  [[ "$w" =~ ^[0-9]+$ ]] || w=75
  if [ "$w" -gt 75 ]; then echo 73; elif [ "$w" -lt 44 ]; then echo 44; else echo $((w - 2)); fi
}

pause_menu() {
  echo ""
  read -n 1 -s -r -p "Tekan tombol apa saja untuk kembali..."
}

count_lines_safe() {
  local f="$1" n
  [ ! -f "$f" ] && echo 0 && return
  n=$(grep -c '[^[:space:]]' "$f" 2>/dev/null)
  [[ "$n" =~ ^[0-9]+$ ]] && echo "$n" || echo 0
}

count_ssh_safe() {
  local n
  n=$(awk -F: '$3 >= 1000 && $1 != "nobody" {c++} END {print c+0}' /etc/passwd 2>/dev/null)
  [[ "$n" =~ ^[0-9]+$ ]] && echo "$n" || echo 0
}

valid_username() {
  if [[ "$1" =~ ^[a-zA-Z0-9_]+$ ]]; then
    return 0
  else
    echo -e "\n${RED}✘ Username hanya boleh huruf, angka, atau underscore (_)!${R}"
    return 1
  fi
}

valid_days() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }

# --- gradien teks (cyan -> magenta), murni pakai 256-color ANSI ---
gradient_text() {
  local text="$1" start=51 end=201 i char code len
  len=${#text}
  for ((i = 0; i < len; i++)); do
    char="${text:i:1}"
    if [ "$len" -gt 1 ]; then
      code=$(( start + (end - start) * i / (len - 1) ))
    else
      code=$start
    fi
    printf '\033[1;38;5;%dm%s' "$code" "$char"
  done
  printf '%b' "$R"
}

# --- progress bar berwarna: hijau <50%, kuning <80%, merah >=80% ---
make_bar() {
  local pct="$1" width="${2:-14}" filled empty color bar="" i
  [[ "$pct" =~ ^[0-9]+$ ]] || pct=0
  [ "$pct" -gt 100 ] && pct=100
  filled=$(( pct * width / 100 )); empty=$(( width - filled ))
  if [ "$pct" -ge 80 ]; then color="$RED"
  elif [ "$pct" -ge 50 ]; then color="$YLW"
  else color="$GRN"; fi
  for ((i = 0; i < filled; i++)); do bar+="█"; done
  for ((i = 0; i < empty; i++)); do bar+="░"; done
  printf '%b%s%b %3d%%' "$color" "$bar" "$R" "$pct"
}

cpu_pct() {
  local a b u1 n1 s1 i1 u2 n2 s2 i2
  read -r _ u1 n1 s1 i1 _ < /proc/stat
  sleep 0.3
  read -r _ u2 n2 s2 i2 _ < /proc/stat
  a=$(( (u2 + n2 + s2) - (u1 + n1 + s1) ))
  b=$(( i2 - i1 ))
  [ $(( a + b )) -le 0 ] && { echo 0; return; }
  echo $(( a * 100 / (a + b) ))
}

ram_pct()  { free -m 2>/dev/null | awk '/Mem:/ {if ($2>0) printf "%d", ($3/$2)*100; else print 0}'; }
disk_pct() { df -P / 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}'; }

svc_dot() {
  if systemctl is-active --quiet "$1" 2>/dev/null; then
    printf '%b●%b' "$GRN" "$R"
  else
    printf '%b●%b' "$RED" "$R"
  fi
}

# === Load Data ===
load_data() {
  if [[ -f "$CACHE_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CACHE_FILE"
  else
    OS=$(lsb_release -ds 2>/dev/null | cut -c 1-30)
    [ -z "$OS" ] && OS=$(grep -m1 '^PRETTY_NAME=' /etc/os-release 2>/dev/null | cut -d '"' -f2 | cut -c 1-30)
    [ -z "$OS" ] && OS="Linux"
    RAM=$(free -m 2>/dev/null | awk '/Mem:/ {print $2" MB"}')
    [ -z "$RAM" ] && RAM="Unknown"
    IPVPS=$(curl -s --max-time 5 ipv4.icanhazip.com 2>/dev/null || curl -s --max-time 5 ifconfig.me 2>/dev/null)
    [ -z "$IPVPS" ] && IPVPS="43.128.80.5"
    DOMAIN=$(cat "$XRAY_DOMAIN" 2>/dev/null | tr -d '\r\n')
    [ -z "$DOMAIN" ] && DOMAIN="natss.biz.id"
    ISP=$(curl -s --max-time 5 ipinfo.io/org 2>/dev/null | cut -d ' ' -f 2-10 | cut -c 1-36)
    [ -z "$ISP" ] && ISP="Unknown ISP"
    CITY=$(curl -s --max-time 5 ipinfo.io/city 2>/dev/null)
    [ -z "$CITY" ] && CITY="Unknown City"
    cat > "$CACHE_FILE" <<CACHE
OS='${OS}'
RAM='${RAM}'
IPVPS='${IPVPS}'
DOMAIN='${DOMAIN}'
ISP='${ISP}'
CITY='${CITY}'
CACHE
  fi
  UPTIME=$(uptime -p 2>/dev/null | sed 's/^up //')
  [ -z "$UPTIME" ] && UPTIME="active"
  DATE_NOW=$(date +"%d %b %Y")
  TIME_NOW=$(date +"%H:%M:%S")
  CPU_PCT=$(cpu_pct)
  RAM_PCT=$(ram_pct); [ -z "$RAM_PCT" ] && RAM_PCT=0
  DISK_PCT=$(disk_pct); [ -z "$DISK_PCT" ] && DISK_PCT=0
  RAM_USED=$(free -m 2>/dev/null | awk '/Mem:/ {print $3}')
  RAM_TOTAL=$(free -m 2>/dev/null | awk '/Mem:/ {print $2}')
  DISK_USED=$(df -h / 2>/dev/null | awk 'NR==2{print $3}')
  DISK_TOTAL=$(df -h / 2>/dev/null | awk 'NR==2{print $2}')
  KERNEL=$(uname -r)
  CNT_SSH=$(count_ssh_safe)
  CNT_VLESS=$(count_lines_safe "$DB_VLESS")
  CNT_TROJAN=$(count_lines_safe "$DB_TROJAN")
  CNT_VMESS=$(count_lines_safe "$DB_VMESS")
}

# Sync akun ke config.json Xray langsung lewat jq, berdasarkan inbound
# "tag" (vless-ws/vless-grpc/vmess-ws/vmess-grpc/trojan-ws/trojan-grpc) yang
# ada di xray-config.json. id_field: "id" (vless/vmess) atau "password" (trojan).
# TIDAK lagi memanggil /usr/local/bin/xray-quota (binary itu tidak ada/tidak
# pernah terpasang, makanya sebelumnya akun baru selalu gagal masuk ke Xray).
sync_xray_inbound() {
  local proto="$1" db="$2" id_field="$3" clients="[]" user val exp
  { [ -f "$XRAY_CONF" ] && command -v jq >/dev/null 2>&1; } || return 0
  while IFS=: read -r user val exp; do
    [ -z "$user" ] && continue
    clients=$(echo "$clients" | jq --arg v "$val" --arg e "$user" --arg k "$id_field" '. += [{($k): $v, email: $e}]')
  done < "$db"
  jq --argjson clients "$clients" --arg proto "$proto" '
    (.inbounds[] | select(.tag==($proto+"-ws") or .tag==($proto+"-grpc")) .settings.clients) = $clients
  ' "$XRAY_CONF" > /tmp/xray_new.json 2>/tmp/xray_err.log \
    && mv /tmp/xray_new.json "$XRAY_CONF" \
    || { echo -e "${RED}Gagal update config Xray, cek: cat /tmp/xray_err.log${R}"; return 1; }
  systemctl restart xray >/dev/null 2>&1
}
update_xray_vless()  { sync_xray_inbound "vless"  "$DB_VLESS"  "id"; }
update_xray_trojan() { sync_xray_inbound "trojan" "$DB_TROJAN" "password"; }
update_xray_vmess()  { sync_xray_inbound "vmess"  "$DB_VMESS"  "id"; }

line_sep() { echo -e "${WHT}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${R}"; }

# === Create Account ===
# TODO-KOZEL: m_ssh, m_vless, m_trojan, m_vmess di bawah belum disamakan
# dengan addssh/addvless/addtr/addws-auto kozel (butuh file utuh, bukan grep).
m_ssh() {
  clear
  echo -e "${CYN}=== CREATE SSH ACCOUNT ===${R}"
  read -rp "Username   : " u
  valid_username "$u" || { pause_menu; return; }
  read -rp "Password   : " p
  [ -z "$p" ] && echo -e " ${RED}Password tidak boleh kosong.${R}" && { pause_menu; return; }
  read -rp "Expired(Hr): " exp
  valid_days "$exp" || exp=30
  read -rp "Limit login (1-3): " lim; [[ "$lim" =~ ^[1-3]$ ]] || lim=2
  read -rp "Kuota GB (0=tanpa batas): " qt; [[ "$qt" =~ ^[0-9]+$ ]] || qt=0
  EXP_DATE=$(date -d "+$exp days" +"%Y-%m-%d")

  id "$u" >/dev/null 2>&1 || useradd -e "$EXP_DATE" -s /bin/false -M "$u" 2>/dev/null
  echo -e "$p\n$p" | passwd "$u" >/dev/null 2>&1
  echo "$u:$p:$EXP_DATE" >> "$DB_SSH"
  sed -i "/^$u:/d" /etc/alfen/ssh.limit; echo "$u:$lim" >> /etc/alfen/ssh.limit
  /usr/local/bin/ssh-quota reset "$u" >/dev/null; /usr/local/bin/ssh-quota set "$u" "$qt" >/dev/null

  echo ""; line_sep
  echo -e "${GRN}      ✔ SSH ACCOUNT CREATED SUCCESSFULLY${R}"
  line_sep
  echo -e " ${CYN}Username${R}      : ${YLW}${u}${R}"
  echo -e " ${CYN}Password${R}      : ${YLW}${p}${R}"
  echo -e " ${CYN}Host${R}          : ${YLW}${DOMAIN}${R}"
  echo -e " ${CYN}IP Public${R}     : ${YLW}${IPVPS}${R}"
  echo -e " ${CYN}Expired${R}       : ${YLW}${EXP_DATE}${R} ($exp Days)"
  line_sep
  log "CREATE SSH: $u expired: $EXP_DATE"
  pause_menu
}

m_vless() {
  clear
  echo -e "${CYN}=== CREATE VLESS ACCOUNT ===${R}"
  read -rp "Username   : " vu
  valid_username "$vu" || { pause_menu; return; }
  read -rp "Expired(Hr): " vexp
  valid_days "$vexp" || vexp=30
  read -rp "Limit IP (1-3): " vip; [[ "$vip" =~ ^[1-3]$ ]] || vip=2
  read -rp "Kuota GB (0=tanpa batas): " vgb; [[ "$vgb" =~ ^[0-9]+$ ]] || vgb=0
  UUID_V=$(cat /proc/sys/kernel/random/uuid)
  EXP_DATE=$(date -d "+$vexp days" +"%Y-%m-%d")

  echo "$vu:$UUID_V:$EXP_DATE" >> "$DB_VLESS"
  echo "vless:$vu:$UUID_V:$EXP_DATE" >> "$DB_XRAY"
  update_xray_vless

  echo ""; line_sep
  echo -e "${GRN}     ✔ VLESS ACCOUNT CREATED SUCCESSFULLY${R}"
  line_sep
  echo -e " ${CYN}Remarks${R}       : ${YLW}${vu}${R}"
  echo -e " ${CYN}Domain${R}        : ${YLW}${DOMAIN}${R}"
  echo -e " ${CYN}IP Public${R}     : ${YLW}${IPVPS}${R}"
  echo -e " ${CYN}UUID${R}          : ${YLW}${UUID_V}${R}"
  echo -e " ${CYN}Expired${R}       : ${YLW}${EXP_DATE}${R} ($vexp Days)"
  echo -e " ${CYN}Limit IP${R}      : ${YLW}${vip} IP${R}"
  echo -e " ${CYN}Kuota${R}         : ${YLW}$([ "$vgb" = 0 ] && echo Tanpa batas || echo "$vgb GB")${R}"
  echo -e " ${CYN}Link WS TLS${R}   : ${GRN}vless://${UUID_V}@${DOMAIN}:443?path=/vless&security=tls&encryption=none&host=${DOMAIN}&type=ws&sni=${DOMAIN}#${vu}${R}"
  echo -e " ${CYN}Link gRPC TLS${R} : ${GRN}vless://${UUID_V}@${DOMAIN}:443?mode=gun&security=tls&encryption=none&type=grpc&serviceName=vless-grpc&sni=${DOMAIN}#${vu}${R}"
  line_sep
  log "CREATE VLESS: $vu uuid: $UUID_V exp: $EXP_DATE"
  pause_menu
}

m_trojan() {
  clear
  echo -e "${CYN}=== CREATE TROJAN ACCOUNT ===${R}"
  read -rp "Username   : " tu
  valid_username "$tu" || { pause_menu; return; }
  read -rp "Expired(Hr): " texp
  valid_days "$texp" || texp=30
  PASS_T=$(tr -d '-' < /proc/sys/kernel/random/uuid)
  EXP_DATE=$(date -d "+$texp days" +"%Y-%m-%d")

  echo "$tu:$PASS_T:$EXP_DATE" >> "$DB_TROJAN"
  echo "trojan:$tu:$PASS_T:$EXP_DATE" >> "$DB_XRAY"
  update_xray_trojan

  echo ""; line_sep
  echo -e "${GRN}    ✔ TROJAN ACCOUNT CREATED SUCCESSFULLY${R}"
  line_sep
  echo -e " ${CYN}Remarks${R}       : ${YLW}${tu}${R}"
  echo -e " ${CYN}Domain${R}        : ${YLW}${DOMAIN}${R}"
  echo -e " ${CYN}IP Public${R}     : ${YLW}${IPVPS}${R}"
  echo -e " ${CYN}Password${R}      : ${YLW}${PASS_T}${R}"
  echo -e " ${CYN}Expired${R}       : ${YLW}${EXP_DATE}${R} ($texp Days)"
  echo -e " ${CYN}Link WS TLS${R}   : ${GRN}trojan://${PASS_T}@${DOMAIN}:443?security=tls&type=ws&host=${DOMAIN}&path=%2Ftrojan-ws&sni=${DOMAIN}#${tu}${R}"
  echo -e " ${CYN}Link gRPC TLS${R} : ${GRN}trojan://${PASS_T}@${DOMAIN}:443?mode=gun&security=tls&type=grpc&serviceName=trojan-grpc&sni=${DOMAIN}#${tu}${R}"
  line_sep
  log "CREATE TROJAN: $tu pass: $PASS_T exp: $EXP_DATE"
  pause_menu
}

m_vmess() {
  clear
  echo -e "${CYN}=== CREATE VMESS ACCOUNT ===${R}"
  read -rp "Username   : " mu
  valid_username "$mu" || { pause_menu; return; }
  read -rp "Expired(Hr): " mexp
  valid_days "$mexp" || mexp=30
  UUID_M=$(cat /proc/sys/kernel/random/uuid)
  EXP_DATE=$(date -d "+$mexp days" +"%Y-%m-%d")

  echo "$mu:$UUID_M:$EXP_DATE" >> "$DB_VMESS"
  echo "vmess:$mu:$UUID_M:$EXP_DATE" >> "$DB_XRAY"
  update_xray_vmess

  JSON_WS="{\"v\":\"2\",\"ps\":\"$mu\",\"add\":\"$DOMAIN\",\"port\":\"443\",\"id\":\"$UUID_M\",\"aid\":\"0\",\"net\":\"ws\",\"path\":\"/vmess\",\"host\":\"$DOMAIN\",\"tls\":\"tls\",\"sni\":\"$DOMAIN\"}"
  LINK_WS=$(echo -n "$JSON_WS" | base64 -w0)
  JSON_GRPC="{\"v\":\"2\",\"ps\":\"$mu-GRPC\",\"add\":\"$DOMAIN\",\"port\":\"443\",\"id\":\"$UUID_M\",\"aid\":\"0\",\"net\":\"grpc\",\"path\":\"vmess-grpc\",\"host\":\"$DOMAIN\",\"tls\":\"tls\",\"sni\":\"$DOMAIN\"}"
  LINK_GRPC=$(echo -n "$JSON_GRPC" | base64 -w0)

  echo ""; line_sep
  echo -e "${GRN}    ✔ VMESS ACCOUNT CREATED SUCCESSFULLY${R}"
  line_sep
  echo -e " ${CYN}Remarks${R}       : ${YLW}${mu}${R}"
  echo -e " ${CYN}Domain${R}        : ${YLW}${DOMAIN}${R}"
  echo -e " ${CYN}IP Public${R}     : ${YLW}${IPVPS}${R}"
  echo -e " ${CYN}UUID${R}          : ${YLW}${UUID_M}${R}"
  echo -e " ${CYN}Expired${R}       : ${YLW}${EXP_DATE}${R} ($mexp Days)"
  echo -e " ${CYN}Link WS TLS${R}   : ${GRN}vmess://${LINK_WS}${R}"
  echo -e " ${CYN}Link gRPC TLS${R} : ${GRN}vmess://${LINK_GRPC}${R}"
  line_sep
  log "CREATE VMESS: $mu uuid: $UUID_M exp: $EXP_DATE"
  pause_menu
}

# === SLOWDNS — DIGANTI TOTAL, mengikuti arsitektur kozel (HC/1F/ST) ===
m_slowdns() {
  clear
  local ns_hc ns_1f ns_st pub_hc pub_1f pub_st
  ns_hc=$(cat "$NS_HC_FILE" 2>/dev/null || echo "-")
  ns_1f=$(cat "$NS_1F_FILE" 2>/dev/null || echo "-")
  ns_st=$(cat "$NS_ST_FILE" 2>/dev/null || echo "-")
  pub_hc=$(cat "$PUB_HC_FILE" 2>/dev/null || echo "-")
  pub_1f=$(cat "$PUB_1F_FILE" 2>/dev/null || echo "-")
  pub_st=$(cat "$PUB_ST_FILE" 2>/dev/null || echo "-")

  echo -e "${CYN}=== SLOWDNS (HC / 1F / ST) ===${R}"
  line_sep
  echo -e " ${YLW}[HC]${R} NS     : ${GRN}${ns_hc}${R}"
  echo -e " ${YLW}[HC]${R} PubKey : ${pub_hc}"
  echo -e " ${YLW}[1F]${R} NS     : ${GRN}${ns_1f}${R}"
  echo -e " ${YLW}[1F]${R} PubKey : ${pub_1f}"
  echo -e " ${YLW}[ST]${R} NS     : ${GRN}${ns_st}${R}"
  echo -e " ${YLW}[ST]${R} PubKey : ${pub_st}"
  line_sep
  local s svc_ok=1
  for s in "${SLOWDNS_SERVICES[@]}"; do
    systemctl is-active --quiet "$s" || svc_ok=0
    printf " %-16s : %b\n" "$s" "$(get_st "$s")"
  done
  line_sep
  [ "$svc_ok" -eq 0 ] && echo -e " ${RED}⚠ Ada service SlowDNS yang belum aktif — cek: systemctl status <nama_service>${R}"
  echo ""

  read -rp "Buat akun SlowDNS? (y/n): " yn
  if [[ "$yn" =~ ^[Yy] ]]; then
    read -rp "Username : " user
    valid_username "$user" || { pause_menu; return; }
    read -rp "Password : " pass
    [ -z "$pass" ] && echo -e " ${RED}Password kosong.${R}" && { pause_menu; return; }
    read -rp "Hari     : " days
    valid_days "$days" || days=30
    EXP_DATE=$(date -d "+$days days" +"%Y-%m-%d")
    id "$user" >/dev/null 2>&1 || useradd -e "$EXP_DATE" -s /bin/false -M "$user"
    echo -e "$pass\n$pass" | passwd "$user" >/dev/null 2>&1
    sed -i "/^$user:/d" "$DB_SLOW"
    echo "$user:$pass:$EXP_DATE" >> "$DB_SLOW"

    echo ""; line_sep
    echo -e "${GRN}✔ Akun SlowDNS dibuat${R}"
    echo -e " User     : ${YLW}${user}${R}"
    echo -e " Pass     : ${YLW}${pass}${R}"
    echo -e " Expired  : ${YLW}${EXP_DATE}${R} ($days hari)"
    echo -e " Host/IP  : ${YLW}${IPVPS}${R}"
    line_sep
    echo -e " ${YLW}NS HC${R}  : $ns_hc   | Pubkey: $pub_hc"
    echo -e " ${YLW}NS 1F${R}  : $ns_1f   | Pubkey: $pub_1f"
    echo -e " ${YLW}NS ST${R}  : $ns_st   | Pubkey: $pub_st"
    line_sep
    log "CREATE SLOWDNS: $user expired: $EXP_DATE"
  fi
  pause_menu
}

list_db() {
  local title="$1" db="$2"
  clear
  echo -e "${CYN}=== ${title} ===${R}"
  if [ ! -s "$db" ]; then
    echo -e "${YLW}Belum ada data tersimpan.${R}"
  else
    nl -w2 -s'. ' "$db"
  fi
  pause_menu
}

# === Hapus Akun ===
kill_ssh_sessions() {
  local u="$1" p
  for p in $(pgrep -x dropbear); do
    journalctl _PID=$p -o cat --no-pager 2>/dev/null | grep -q "succeeded for '$u'" && kill "$p" 2>/dev/null
  done
  for p in $(pgrep -f "^sshd: ${u}( |@)"); do kill "$p" 2>/dev/null; done
  pkill -KILL -u "$u" 2>/dev/null
}

del_ssh_user() {
  local u="$1"
  kill_ssh_sessions "$u"
  userdel -f "$u" 2>/dev/null
  sed -i "/^$u:/d" "$DB_SSH" "$DB_SLOW" /etc/alfen/ssh.limit
  /usr/local/bin/ssh-quota set "$u" 0 >/dev/null 2>&1
  /usr/local/bin/ssh-quota reset "$u" >/dev/null 2>&1
}

m_hapus() {
  clear
  echo -e "${CYN}=== HAPUS AKUN ===${R}"
  echo -e " ${YLW}1${R}) SSH / SlowDNS"
  echo -e " ${YLW}2${R}) VLESS"
  echo -e " ${YLW}3${R}) TROJAN"
  echo -e " ${YLW}4${R}) VMESS"
  echo -e " ${YLW}0${R}) Batal"
  read -rp "Pilih jenis akun : " t
  local db="" proto="" names=() n du ans
  case "$t" in
    1) ;;
    2) db="$DB_VLESS";  proto=vless ;;
    3) db="$DB_TROJAN"; proto=trojan ;;
    4) db="$DB_VMESS";  proto=vmess ;;
    *) return ;;
  esac
  echo ""
  if [ "$t" = "1" ]; then
    mapfile -t names < <(awk -F: '$3 >= 1000 && $1 != "nobody" && $7 ~ /(false|nologin)$/ {print $1}' /etc/passwd)
    for n in "${!names[@]}"; do
      printf " %2d. %-16s exp: %s\n" $((n + 1)) "${names[$n]}" \
        "$(chage -l "${names[$n]}" 2>/dev/null | awk -F': ' '/Account expires/ {print $2}')"
    done
  else
    mapfile -t names < <(cut -d: -f1 "$db" | grep -v '^$')
    for n in "${!names[@]}"; do
      printf " %2d. %-16s exp: %s\n" $((n + 1)) "${names[$n]}" \
        "$(grep -m1 "^${names[$n]}:" "$db" | cut -d: -f3)"
    done
  fi
  [ "${#names[@]}" -eq 0 ] && { echo -e "${YLW}Belum ada akun.${R}"; pause_menu; return; }
  echo ""
  read -rp "Username / nomor yang dihapus : " du
  if [[ "$du" =~ ^[0-9]+$ ]] && ! printf '%s\n' "${names[@]}" | grep -qx "$du"; then
    if [ "$du" -ge 1 ] && [ "$du" -le "${#names[@]}" ]; then du="${names[$((du - 1))]}"; fi
  fi
  valid_username "$du" || { pause_menu; return; }
  printf '%s\n' "${names[@]}" | grep -qx "$du" || { echo -e "\n${RED}Akun '$du' tidak ditemukan.${R}"; pause_menu; return; }
  read -rp "Yakin hapus '$du'? (y/n): " ans
  [[ "$ans" =~ ^[Yy] ]] || { echo "Dibatalkan."; pause_menu; return; }
  case "$t" in
    1) del_ssh_user "$du" ;;
    *)
      sed -i "/^$du:/d" "$db"
      sed -i "/^$proto:$du:/d" "$DB_XRAY"
      "update_xray_$proto" ;;
  esac
  log "DELETE ${proto:-ssh}: $du"
  echo -e "\n${GRN}✔ Akun '$du' dihapus.${R}"
  pause_menu
}

m_pakai() { clear; /usr/local/bin/pakai; pause_menu; }

# === UI ===
draw_ui() {
  clear
  local W INNER LINE VAL_W IN PAD_ACC
  W=$(get_w)
  INNER=$((W - 4))
  [ "$INNER" -lt 40 ] && INNER=40
  IN=$((INNER - 2))
  LINE=$(printf '─%.0s' $(seq 1 "$INNER"))
  VAL_W=$((INNER - 17)); [ "$VAL_W" -lt 8 ] && VAL_W=8
  PAD_ACC=$((INNER - 38)); [ "$PAD_ACC" -lt 0 ] && PAD_ACC=0

  # --- Banner gradien ---
  local banner="ALFEN AUTOSCRIPT :: NATSS TUNNEL" blen pad_l pad_r
  blen=${#banner}
  pad_l=$(( (IN - blen) / 2 )); [ "$pad_l" -lt 0 ] && pad_l=0
  pad_r=$(( IN - blen - pad_l )); [ "$pad_r" -lt 0 ] && pad_r=0
  echo -e "${CYN}┌${LINE}┐${R}"
  printf "${CYN}│${R} %*s" "$pad_l" ""
  gradient_text "$banner"
  printf "%*s ${CYN}│${R}\n" "$pad_r" ""
  printf "${CYN}│${R} ${WHT}%-${IN}s${R} ${CYN}│${R}\n" "$(hostname 2>/dev/null) | v6.4 | up: $UPTIME"
  echo -e "${CYN}└${LINE}┘${R}"

  # --- SERVER ---
  echo -e "${BLU}┌${LINE}┐${R}"
  printf "${BLU}│${R} ${CYN}%-8s${R} : ${WHT}%-${VAL_W}.${VAL_W}s${R} ${BLU}│${R}\n" "OS" "$OS"
  printf "${BLU}│${R} ${CYN}%-8s${R} : ${WHT}%-${VAL_W}.${VAL_W}s${R} ${BLU}│${R}\n" "KERNEL" "$KERNEL"
  printf "${BLU}│${R} ${CYN}%-8s${R} : %b ${BLU}│${R}\n" "CPU" "$(make_bar "$CPU_PCT" 16)"
  printf "${BLU}│${R} ${CYN}%-8s${R} : %b  ${WHT}%s/%sMB${R} ${BLU}│${R}\n" "RAM" "$(make_bar "$RAM_PCT" 16)" "$RAM_USED" "$RAM_TOTAL"
  printf "${BLU}│${R} ${CYN}%-8s${R} : %b  ${WHT}%s/%s${R} ${BLU}│${R}\n" "DISK" "$(make_bar "$DISK_PCT" 16)" "$DISK_USED" "$DISK_TOTAL"
  printf "${BLU}│${R} ${CYN}%-8s${R} : ${WHT}%-${VAL_W}.${VAL_W}s${R} ${BLU}│${R}\n" "UPTIME" "$UPTIME"
  printf "${BLU}│${R} ${CYN}%-8s${R} : ${WHT}%-${VAL_W}.${VAL_W}s${R} ${BLU}│${R}\n" "WAKTU" "$DATE_NOW $TIME_NOW"
  echo -e "${BLU}└${LINE}┘${R}"

  # --- NETWORK ---
  echo -e "${BLU}┌${LINE}┐${R}"
  printf "${BLU}│${R} ${CYN}%-8s${R} : ${WHT}%-${VAL_W}.${VAL_W}s${R} ${BLU}│${R}\n" "IP VPS" "$IPVPS"
  printf "${BLU}│${R} ${CYN}%-8s${R} : ${WHT}%-${VAL_W}.${VAL_W}s${R} ${BLU}│${R}\n" "ISP" "$ISP"
  printf "${BLU}│${R} ${CYN}%-8s${R} : ${WHT}%-${VAL_W}.${VAL_W}s${R} ${BLU}│${R}\n" "DOMAIN" "$DOMAIN"
  echo -e "${BLU}└${LINE}┘${R}"

  # --- AKUN ---
  echo -e "                  ${CYN}>>> INFORMATION ACCOUNT <<<${R}"
  echo -e "${BLU}┌${LINE}┐${R}"
  printf "${BLU}│${R} ${WHT}%-16s${R} : ${YLW}%2d${R} ${WHT}ACCOUNT PREMIUM${R}%*s${BLU}│${R}\n" "SSH/OPENVPN/UDP" "$CNT_SSH" "$PAD_ACC" ""
  printf "${BLU}│${R} ${WHT}%-16s${R} : ${YLW}%2d${R} ${WHT}ACCOUNT PREMIUM${R}%*s${BLU}│${R}\n" "VLESS/WS/GRPC" "$CNT_VLESS" "$PAD_ACC" ""
  printf "${BLU}│${R} ${WHT}%-16s${R} : ${YLW}%2d${R} ${WHT}ACCOUNT PREMIUM${R}%*s${BLU}│${R}\n" "TROJAN/WS/GRPC" "$CNT_TROJAN" "$PAD_ACC" ""
  printf "${BLU}│${R} ${WHT}%-16s${R} : ${YLW}%2d${R} ${WHT}ACCOUNT PREMIUM${R}%*s${BLU}│${R}\n" "VMESS/WS/GRPC" "$CNT_VMESS" "$PAD_ACC" ""
  echo -e "${BLU}└${LINE}┘${R}"

  # --- SERVICES (titik status) ---
  echo -e "${BLU}┌──────────────────────┬──────────────────────┬──────────────────────┐${R}"
  printf "${BLU}│${R} %b %-18s${BLU}│${R} %b %-18s${BLU}│${R} %b %-18s${BLU}│${R}\n" \
    "$(svc_dot ssh)" "SSH" "$(svc_dot slowdns)" "SLOWDNS" "$(svc_dot nginx)" "NGINX"
  printf "${BLU}│${R} %b %-18s${BLU}│${R} %b %-18s${BLU}│${R} %b %-18s${BLU}│${R}\n" \
    "$(svc_dot xray)" "XRAY" "$(svc_dot haproxy)" "HAPROXY" "$(svc_dot dropbear)" "DROPBEAR"
  echo -e "${BLU}└──────────────────────┴──────────────────────┴──────────────────────┘${R}"

  # --- MENU ---
  echo -e "             ${CYN}>>> MENU AUTOSCRIPT BY ALFEN ARDIANSYAH <<<${R}"
  echo -e "${BLU}┌─────────────────────┬─────────────────────┬─────────────────────┐${R}"
  local F="${BLU}│${R} ${YLW}[%s]${R} ${WHT}%-15s${R}"
  printf "${F}${F}${F}${BLU}│${R}\n" 01 "MENU SSH"     06 "MENU SLOWDNS" 11 "RESTART SVC"
  printf "${F}${F}${F}${BLU}│${R}\n" 02 "MENU VLESS"   07 "CEK RAM/CPU"  12 "SET DOMAIN"
  printf "${F}${F}${F}${BLU}│${R}\n" 03 "MENU TROJAN"  08 "INFO PORT"    13 "CLEAR CACHE"
  printf "${F}${F}${F}${BLU}│${R}\n" 04 "MENU VMESS"   09 "LIST VLESS"   14 "LIST TROJAN"
  printf "${F}${F}${F}${BLU}│${R}\n" 05 "INFO VPS"     10 "LIST VMESS"   15 "HAPUS AKUN"
  printf "${BLU}│${R}%21s${F}${F}${BLU}│${R}\n" "" 16 "PAKAI DATA" 17 "KELUAR"
  echo -e "${BLU}└─────────────────────┴─────────────────────┴─────────────────────┘${R}"

  echo -e "${BLU}┌${LINE}┐${R}"
  printf "${BLU}│${R} ${CYN}%-13s${R} : ${WHT}%-$((INNER - 18))s${R} ${BLU}│${R}\n" "Script Version" "v6.4 (Merged w/ kozel SlowDNS)"
  printf "${BLU}│${R} ${CYN}%-13s${R} : ${GRN}%-$((INNER - 18))s${R} ${BLU}│${R}\n" "Script Status" "(Active)"
  echo -e "${BLU}└${LINE}┘${R}"

  echo ""
  echo -ne " ${WHT}Select menu [1-17] (0=Exit) :${R} "
}

# === Main Loop ===
# TODO-KOZEL: restart service di opsi 11 & cek port di opsi 8 masih pakai
# nama service/port versi kamu (xray, dropbear, port 5300/8080 dst). Kalau
# kozel pakai haproxy + nginx_ws_handler (127.0.0.1:1010) seperti di
# haproxy.cfg yang kamu kirim, opsi 11 sebaiknya juga restart haproxy &
# dns-dispatcher — tapi saya belum tahu nama service xray/haproxy lengkap
# punya kozel, jadi belum saya ubah.
while true; do
  load_data
  draw_ui
  read -r opt
  [[ "$opt" =~ ^[0-9]+$ ]] && opt=$((10#$opt))
  case "$opt" in
    1) m_ssh ;;
    2) m_vless ;;
    3) m_trojan ;;
    4) m_vmess ;;
    5) clear; echo -e "${CYN}=== INFO VPS & DOMAIN ===${R}\nIP: $IPVPS\nDomain: $DOMAIN\nISP: $ISP\nCity: $CITY\nNS: $NS_DOMAIN"; pause_menu ;;
    6) m_slowdns ;;
    7) clear; free -h; echo ""; top -bn1 | head -n 5; pause_menu ;;
    8) clear; ss -tulpn 2>/dev/null | grep -E ':22|:53|:80|:143|:443|:5300|:5301|:5302|:8080' || true; pause_menu ;;
    9) list_db "LIST VLESS" "$DB_VLESS" ;;
    10) list_db "LIST VMESS" "$DB_VMESS" ;;
    11) systemctl restart xray nginx dropbear "${SLOWDNS_SERVICES[@]}" 2>/dev/null; clear; echo -e "${GRN}Layanan di-restart.${R}"; pause_menu ;;
    12) clear; read -rp "Domain baru : " nd
        if [ -n "$nd" ]; then echo "$nd" > "$XRAY_DOMAIN"; rm -f "$CACHE_FILE"; echo -e " ${GRN}Domain diperbarui.${R}"; fi
        pause_menu ;;
    13) rm -f "$CACHE_FILE"; clear; echo -e " ${GRN}Cache dibersihkan.${R}"; pause_menu ;;
    14) list_db "LIST TROJAN" "$DB_TROJAN" ;;
    15) m_hapus ;;
    16) m_pakai ;;
    0|17) clear; break ;;
    *) echo -e "\n${RED}Pilihan tidak valid.${R}"; sleep 1 ;;
  esac
done
