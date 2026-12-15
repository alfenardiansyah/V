#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
XRAY_BIN="${XRAY_BIN:-/usr/local/bin/xray}"
XRAY_CONF="/usr/local/etc/xray/config.json"
MENU_DEST="/usr/local/bin/menu"
BACKUP_DIR="/root/autoscript-backup-$(date +%Y%m%d-%H%M%S)"
CLEAN_CONFLICTS=0
ASSUME_YES=0
INSTALL_SUCCESS=0
BACKED_UP=()
CREATED=()

usage() {
  cat <<'EOF'
Usage: bash install.sh [--clean-conflicts] [--yes]

Options:
  --clean-conflicts   Bersihkan komponen bentrok (port 80 / UDP 53) secara aman
  --yes, -y           Jawab ya otomatis untuk konfirmasi pembersihan
  -h, --help          Tampilkan bantuan ini
EOF
}

log() { printf '[autoscript] %s\n' "$*"; }
die() { printf '[autoscript] ERROR: %s\n' "$*" >&2; exit 1; }

confirm() {
  if [ "$ASSUME_YES" -eq 1 ]; then
    return 0
  fi
  local ans
  read -rp "$1 [y/N]: " ans || return 1
  [[ "$ans" =~ ^[Yy]$ ]]
}

backup_path() {
  local p="$1"
  if [ -e "$p" ] || [ -L "$p" ]; then
    mkdir -p "$BACKUP_DIR$(dirname "$p")"
    cp -a "$p" "$BACKUP_DIR$p"
  fi
}

track_target() {
  local p="$1"
  if [ -e "$p" ] || [ -L "$p" ]; then
    backup_path "$p"
    BACKED_UP+=("$p")
  else
    CREATED+=("$p")
  fi
}

rollback_all() {
  local p
  if [ "${#BACKED_UP[@]}" -gt 0 ]; then
    for p in "${BACKED_UP[@]}"; do
      if [ -e "$BACKUP_DIR$p" ] || [ -L "$BACKUP_DIR$p" ]; then
        rm -rf "$p"
        mkdir -p "$(dirname "$p")"
        cp -a "$BACKUP_DIR$p" "$p"
      fi
    done
  fi
  if [ "${#CREATED[@]}" -gt 0 ]; then
    for p in "${CREATED[@]}"; do
      rm -f "$p"
    done
  fi
}

on_exit() {
  local rc=$?
  if [ "$INSTALL_SUCCESS" -ne 1 ] && [ -d "$BACKUP_DIR" ]; then
    log "Instalasi gagal; mengembalikan konfigurasi dari backup..."
    rollback_all
  fi
  exit "$rc"
}
trap on_exit EXIT

while [ "$#" -gt 0 ]; do
  case "$1" in
    --clean-conflicts) CLEAN_CONFLICTS=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opsi tidak dikenal: $1" >&2; usage; exit 1 ;;
  esac
  shift
done

[ "$(id -u)" -eq 0 ] || die "Jalankan sebagai root."

validate_sources() {
  local f tmp
  for f in Xray deploy-nginx.sh deploy-cert.sh menu; do
    [ -f "$SCRIPT_DIR/$f" ] || die "File hilang: $f"
  done
  for f in slowdns.service dnstt-1ftunnel.service slowdns-st.service dns-dispatcher.service slowdns.env dns-dispatcher.py; do
    [ -f "$SCRIPT_DIR/slowdns/$f" ] || die "File hilang: slowdns/$f"
  done
  command -v python3 >/dev/null 2>&1 || die "python3 tidak ditemukan."
  command -v nginx >/dev/null 2>&1 || die "nginx tidak ditemukan."
  [ -x "$XRAY_BIN" ] || die "xray tidak ditemukan di $XRAY_BIN"
  bash -n "$SCRIPT_DIR/menu" || die "Sintaks menu tidak valid."
  bash -n "$SCRIPT_DIR/deploy-nginx.sh" || die "Sintaks deploy-nginx.sh tidak valid."
  python3 -c "compile(open('$SCRIPT_DIR/slowdns/dns-dispatcher.py').read(), 'dns-dispatcher.py', 'exec')" || die "Sintaks dns-dispatcher.py tidak valid."
  local tmp="/tmp/xray-src-$$.json"
  cp "$SCRIPT_DIR/Xray" "$tmp"
  if ! "$XRAY_BIN" run -test -config "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    die "Template Xray tidak valid."
  fi
  rm -f "$tmp"
  grep -q '127.0.0.1:10001' "$SCRIPT_DIR/slowdns/slowdns.service" || die "Upstream HC bukan 127.0.0.1:10001."
  grep -q '127.0.0.1:10001' "$SCRIPT_DIR/slowdns/dnstt-1ftunnel.service" || die "Upstream 1F bukan 127.0.0.1:10001."
  grep -q 'SLOWDNS_UPSTREAM_ADDR="127.0.0.1:10001"' "$SCRIPT_DIR/slowdns/slowdns.env" || die "Upstream ST bukan 127.0.0.1:10001."
}

cleanup_conflicts() {
  local svc
  log "Membersihkan komponen bentrok (opsional)..."
  for svc in apache2 caddy lighttpd; do
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
      if confirm "Hentikan dan disable $svc (bentrok port 80)?"; then
        systemctl disable --now "$svc" || true
      fi
    fi
  done
  if systemctl is-active --quiet haproxy 2>/dev/null && grep -qE '^[[:space:]]*bind[[:space:]]+\*?:80\b' /etc/haproxy/haproxy.cfg 2>/dev/null; then
    if confirm "Hentikan dan disable haproxy (bind port 80)?"; then
      track_target /etc/haproxy/haproxy.cfg
      systemctl disable --now haproxy || true
    fi
  fi
  if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
    if confirm "Matikan DNS stub systemd-resolved (bentrok UDP/53)?"; then
      track_target /etc/systemd/resolved.conf.d/no-stub.conf
      mkdir -p /etc/systemd/resolved.conf.d
      printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/no-stub.conf
      systemctl restart systemd-resolved || true
    fi
  fi
}

install_xray() {
  local tmp="/tmp/xray-install-$$.json"
  log "Memasang konfigurasi Xray..."
  mkdir -p /usr/local/etc/xray /var/log/xray /etc/xray
  track_target "$XRAY_CONF"
  cp "$SCRIPT_DIR/Xray" "$tmp"
  if ! "$XRAY_BIN" run -test -config "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    die "Validasi template Xray gagal."
  fi
  rm -f "$tmp"
  install -m 0640 "$SCRIPT_DIR/Xray" "$XRAY_CONF"
  if id xray >/dev/null 2>&1; then
    chown root:xray "$XRAY_CONF" || true
  fi
  if ! "$XRAY_BIN" run -test -config "$XRAY_CONF" >/dev/null 2>&1; then
    die "Validasi config Xray terpasang gagal."
  fi
  if systemctl list-unit-files 2>/dev/null | grep -q '^xray\.service'; then
    systemctl enable xray >/dev/null 2>&1 || true
    systemctl restart xray
  else
    log "PERINGATAN: unit xray.service belum ada; config terpasang tanpa restart."
  fi
}

install_nginx() {
  local logfile="/tmp/nginx-install-$$.log"
  log "Memasang konfigurasi Nginx (port 80 /vless)..."
  if [ ! -f /etc/xray/xray.crt ] || [ ! -f /etc/xray/xray.key ]; then
    track_target /etc/xray/xray.crt
    track_target /etc/xray/xray.key
    track_target /etc/haproxy/hap.pem
    bash "$SCRIPT_DIR/deploy-cert.sh" >/dev/null
  fi
  track_target /etc/nginx/nginx.conf
  track_target /etc/nginx/conf.d/xray.conf
  track_target /etc/nginx/sites-enabled/default
  if ! bash "$SCRIPT_DIR/deploy-nginx.sh" >"$logfile" 2>&1; then
    cat "$logfile" >&2
    rm -f "$logfile"
    die "deploy-nginx.sh gagal."
  fi
  rm -f "$logfile"
  if ! nginx -t >/dev/null 2>&1; then
    die "nginx -t gagal setelah instalasi konfigurasi."
  fi
  if systemctl list-unit-files 2>/dev/null | grep -q '^nginx\.service'; then
    systemctl enable nginx >/dev/null 2>&1 || true
    if systemctl is-active --quiet nginx 2>/dev/null; then
      systemctl reload nginx
    else
      systemctl start nginx
    fi
  else
    log "PERINGATAN: unit nginx.service belum ada; config terpasang tanpa restart."
  fi
}

install_slowdns() {
  local item src dst mode
  log "Memasang konfigurasi SlowDNS (upstream 127.0.0.1:10001)..."
  mkdir -p /etc/systemd/system /root/slowdns-st /usr/local/bin
  local mapping=(
    "slowdns.service:/etc/systemd/system/slowdns.service:0644"
    "dnstt-1ftunnel.service:/etc/systemd/system/dnstt-1ftunnel.service:0644"
    "slowdns-st.service:/etc/systemd/system/slowdns-st.service:0644"
    "dns-dispatcher.service:/etc/systemd/system/dns-dispatcher.service:0644"
    "slowdns.env:/root/slowdns-st/slowdns.env:0644"
    "dns-dispatcher.py:/usr/local/bin/dns-dispatcher.py:0755"
  )
  for item in "${mapping[@]}"; do
    src="${item%%:*}"
    item="${item#*:}"
    dst="${item%%:*}"
    mode="${item#*:}"
    track_target "$dst"
    install -m "$mode" "$SCRIPT_DIR/slowdns/$src" "$dst"
  done
  python3 -c "compile(open('/usr/local/bin/dns-dispatcher.py').read(), '/usr/local/bin/dns-dispatcher.py', 'exec')" || die "Sintaks dns-dispatcher.py terpasang tidak valid."
  systemctl daemon-reload
  if [ -x /root/slowdns/slowdns ] && [ -x /usr/local/bin/dnstt-1ftunnel ] && [ -x /root/slowdns-st/slowdns ] && [ -f /root/slowdns/server.key ] && [ -f /etc/dnstt-1ftunnel/server.key ] && [ -f /root/slowdns-st/server.key ]; then
    systemctl enable slowdns dnstt-1ftunnel slowdns-st dns-dispatcher >/dev/null 2>&1 || true
    systemctl restart slowdns dnstt-1ftunnel slowdns-st dns-dispatcher
  else
    log "PERINGATAN: binary/key SlowDNS belum lengkap; file konfigurasi terpasang, layanan tidak dijalankan."
  fi
}

install_menu() {
  log "Memasang menu ke $MENU_DEST..."
  track_target "$MENU_DEST"
  install -m 0755 "$SCRIPT_DIR/menu" "$MENU_DEST"
  bash -n "$MENU_DEST" || die "Sintaks menu tidak valid."
}

main() {
  validate_sources
  mkdir -p "$BACKUP_DIR"
  log "Backup akan disimpan di $BACKUP_DIR"
  if [ "$CLEAN_CONFLICTS" -eq 1 ]; then
    cleanup_conflicts
  else
    log "Info: jalankan dengan --clean-conflicts untuk pembersihan komponen bentrok."
  fi
  install_xray
  install_nginx
  install_slowdns
  install_menu
  INSTALL_SUCCESS=1
  log "Instalasi selesai. Jalankan perintah: menu"
}

main "$@"
