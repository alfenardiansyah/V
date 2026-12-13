#!/bin/bash
set -e

mkdir -p /etc/default
if [ -f /etc/default/dropbear ]; then
  cp /etc/default/dropbear /etc/default/dropbear.bak
fi

cat > /etc/default/dropbear << 'EOF'
NO_START=0
DROPBEAR_PORT=109
DROPBEAR_EXTRA_ARGS="-p 127.0.0.1:109"
DROPBEAR_BANNER=""
DROPBEAR_RECEIVE_WINDOW=65536
EOF

systemctl restart dropbear
systemctl status dropbear --no-pager -l
echo "---"
ss -tlnp | grep ':109' || echo "WARNING: dropbear belum kelihatan listen di 109"
