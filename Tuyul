#!/bin/bash
# ═══════════════════════════════════════════════════════════
#  ssh-iplimit-watch.sh
#  Jalan tiap 1 menit via cron. Membaca batas IP per akun dari
#  /etc/alfen/ssh.limit (format: user:limit — ditulis otomatis
#  oleh m_ssh di alfen-autoscript-merged.sh).
#
#  Kalau jumlah IP unik yang sedang login > limit:
#    - password akun dikunci (passwd -l)
#    - semua sesi SSH/dropbear aktif milik akun itu di-kill paksa
#    - akun otomatis dibuka lagi (passwd -u) setelah 300 detik (5 menit)
#
#  limit = 0  -> tanpa batas, tidak pernah dikunci
# ═══════════════════════════════════════════════════════════

LIMIT_DB="/etc/alfen/ssh.limit"
LOCK_DB="/etc/alfen/ssh.iplock"
LOG_FILE="/var/log/ssh-iplimit.log"
LOCK_SECONDS=300

mkdir -p /etc/alfen
touch "$LIMIT_DB" "$LOCK_DB" "$LOG_FILE"

log() { echo "[$(date '+%F %T')] $*" >> "$LOG_FILE"; }

now=$(date +%s)

# === 1) proses UNLOCK dulu, untuk akun yang masa kuncinya sudah habis ===
tmp_lock=$(mktemp)
while IFS=: read -r user until_ts; do
  [ -z "$user" ] && continue
  if [ "$now" -ge "$until_ts" ]; then
    passwd -u "$user" >/dev/null 2>&1
    log "UNLOCK $user (masa kunci limit IP sudah habis)"
  else
    echo "$user:$until_ts" >> "$tmp_lock"
  fi
done < "$LOCK_DB"
mv "$tmp_lock" "$LOCK_DB"

# daftar user yang MASIH terkunci saat ini (jangan dicek ulang)
locked_users=$(cut -d: -f1 "$LOCK_DB" 2>/dev/null)

kill_user_sessions() {
  local u="$1" p
  for p in $(pgrep -x dropbear 2>/dev/null); do
    journalctl _PID="$p" -o cat --no-pager 2>/dev/null | grep -q "succeeded for '$u'" && kill "$p" 2>/dev/null
  done
  for p in $(pgrep -f "^sshd: ${u}( |@)" 2>/dev/null); do kill "$p" 2>/dev/null; done
  pkill -KILL -u "$u" 2>/dev/null
}

count_ips() {
  local user="$1"
  who | awk -v u="$user" '$1==u' | grep -oE '\([0-9a-fA-F:.]+\)' | tr -d '()' | sort -u | wc -l
}

# === 2) cek IP limit untuk user yang BELUM terkunci ===
while IFS=: read -r user limit; do
  [ -z "$user" ] && continue
  [[ "$limit" =~ ^[0-9]+$ ]] || continue
  [ "$limit" -le 0 ] && continue

  if echo "$locked_users" | grep -qx "$user"; then
    continue
  fi

  ip_count=$(count_ips "$user")
  if [ "$ip_count" -gt "$limit" ]; then
    passwd -l "$user" >/dev/null 2>&1
    kill_user_sessions "$user"
    until_ts=$((now + LOCK_SECONDS))
    echo "$user:$until_ts" >> "$LOCK_DB"
    log "LOCK $user - IP terdeteksi $ip_count, limit $limit. Auto-unlock jam $(date -d @"$until_ts" '+%H:%M:%S')"
  fi
done < "$LIMIT_DB"
