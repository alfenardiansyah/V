#!/bin/bash
set -e
DOMAIN=$(cat /etc/xray/domain 2>/dev/null | tr -d '\r\n')
[ -z "$DOMAIN" ] && DOMAIN="natss.biz.id"

mkdir -p /etc/nginx/conf.d
# matikan default site nginx agar port 80 dikelola oleh conf.d/xray.conf
rm -f /etc/nginx/sites-enabled/default

cat > /etc/nginx/nginx.conf << 'NGINXEOF'
user www-data;
worker_processes auto;
error_log /var/log/nginx/error.log notice;
pid /var/run/nginx.pid;
events {
    worker_connections 1024;
}
http {
    log_format main '[$time_local] $proxy_protocol_addr "$http_user_agent"';
    access_log /var/log/nginx/access.log main;
    set_real_ip_from 127.0.0.1;

    include /etc/nginx/mime.types;
    include /etc/nginx/conf.d/xray.conf;
}
NGINXEOF

cat > /etc/nginx/conf.d/xray.conf << CONFEOF
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    root /var/www/html;
    index index.html index.htm;
    server_name _;

    location /vless {
        proxy_http_version 1.1;
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10001;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$http_x_forwarded_for;
        proxy_set_header X-Forwarded-For \$http_x_forwarded_for;
    }

    location / {
        try_files \$uri \$uri/ =404;
    }
}

server {
    listen 1010 proxy_protocol so_keepalive=on reuseport;
    real_ip_header proxy_protocol;
    server_name ${DOMAIN};
    client_body_buffer_size 200K;
    client_header_buffer_size 2k;
    client_max_body_size 10M;
    large_client_header_buffers 3 1k;
    client_header_timeout 86400000m;
    keepalive_timeout 86400000m;

    location ~ /vless {
        if (\$http_upgrade != "Websocket") { rewrite /(.*) /vless break; }
        proxy_http_version 1.1;
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10001;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$http_x_forwarded_for;
        proxy_set_header X-Forwarded-For \$http_x_forwarded_for;
    }
    location ~ /vmess {
        if (\$http_upgrade != "Websocket") { rewrite /(.*) /vmess break; }
        proxy_http_version 1.1;
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10002;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$http_x_forwarded_for;
        proxy_set_header X-Forwarded-For \$http_x_forwarded_for;
    }
    location ~ /trojan-ws {
        if (\$http_upgrade != "Websocket") { rewrite /(.*) /trojan-ws break; }
        proxy_http_version 1.1;
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10003;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$http_x_forwarded_for;
        proxy_set_header X-Forwarded-For \$http_x_forwarded_for;
    }
}

server {
    listen 81 ssl http2 reuseport;
    ssl_certificate /etc/xray/xray.crt;
    ssl_certificate_key /etc/xray/xray.key;
    root /var/www/html;
}

server {
    listen 1013 http2 proxy_protocol so_keepalive=on reuseport;
    real_ip_header proxy_protocol;
    server_name ${DOMAIN};
    location ~ /vless-grpc {
        grpc_set_header Host \$host;
        grpc_set_header X-Real-IP \$http_x_forwarded_for;
        grpc_set_header X-Forwarded-For \$http_x_forwarded_for;
        grpc_pass grpc://127.0.0.1:10005;
    }
    location ~ /vmess-grpc {
        grpc_set_header Host \$host;
        grpc_set_header X-Real-IP \$http_x_forwarded_for;
        grpc_set_header X-Forwarded-For \$http_x_forwarded_for;
        grpc_pass grpc://127.0.0.1:10006;
    }
    location ~ /trojan-grpc {
        grpc_set_header Host \$host;
        grpc_set_header X-Real-IP \$http_x_forwarded_for;
        grpc_set_header X-Forwarded-For \$http_x_forwarded_for;
        grpc_pass grpc://127.0.0.1:10007;
    }
}
CONFEOF

echo "=== Konfigurasi ditulis. Cek syntax: ==="
nginx -t
