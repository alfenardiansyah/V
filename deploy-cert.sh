#!/bin/bash
set -e
DOMAIN=$(cat /etc/xray/domain 2>/dev/null | tr -d '\r\n')
[ -z "$DOMAIN" ] && DOMAIN="natss.biz.id"

mkdir -p /etc/xray /etc/haproxy

# sertifikat untuk nginx (dipakai di conf.d/xray.conf listen 81 ssl)
if [ ! -f /etc/xray/xray.crt ] || [ ! -f /etc/xray/xray.key ]; then
  openssl req -x509 -nodes -newkey rsa:2048 -days 3650 \
    -keyout /etc/xray/xray.key -out /etc/xray/xray.crt \
    -subj "/CN=${DOMAIN}"
  echo "Sertifikat self-signed untuk nginx dibuat."
else
  echo "Sertifikat nginx sudah ada, dilewati."
fi

# haproxy butuh satu file gabungan cert+key
cat /etc/xray/xray.crt /etc/xray/xray.key > /etc/haproxy/hap.pem
chmod 600 /etc/haproxy/hap.pem

echo "=== hap.pem untuk haproxy sudah dibuat ==="
ls -la /etc/xray/xray.crt /etc/xray/xray.key /etc/haproxy/hap.pem
