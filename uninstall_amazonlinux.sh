#!/bin/bash
# Uninstaller for natssh on Amazon Linux 2023

RED='\u001b[0;31m'
GREEN='\u001b[0;32m'
YELLOW='\u001b[0;33m'
CYAN='\u001b[0;36m'
NC='\u001b[0m'

DIR="${1:-/root/natssh}"

echo -e "${CYAN}================================================${NC}"
echo -e "${YELLOW}   UNINSTALL NATSSH (Amazon Linux)  ${NC}"
echo -e "${CYAN}================================================${NC}"

if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}Tolong jalankan skrip ini sebagai root (sudo -i).${NC}"
  exit 1
fi

echo -e "\n[*] Menghentikan dan menghapus service natssh-ws..."
systemctl stop natssh-ws.service 2>/dev/null
systemctl disable natssh-ws.service 2>/dev/null
rm -f /etc/systemd/system/natssh-ws.service
systemctl daemon-reload
echo -e "${GREEN}Service natssh-ws dihapus.${NC}"

echo -e "\n[*] Menghentikan dan menghapus service natssh-speed..."
systemctl disable --now natssh-speed.service 2>/dev/null
rm -f /etc/systemd/system/natssh-speed.service
systemctl daemon-reload
echo -e "${GREEN}Service natssh-speed dihapus.${NC}"

echo -e "\n[*] Menghentikan dan menghapus service natssh-udpgw..."
for pp in 7100 7200 7300 7400 7500; do
    systemctl disable --now natssh-udpgw@${pp} 2>/dev/null
done
rm -f /etc/systemd/system/natssh-udpgw@.service
systemctl daemon-reload
echo -e "${GREEN}Service natssh-udpgw dihapus.${NC}"

echo -e "\n[*] Menghentikan dan menghapus service natssh-dnstt..."
systemctl stop natssh-dnstt.service 2>/dev/null
systemctl disable natssh-dnstt.service 2>/dev/null
rm -f /etc/systemd/system/natssh-dnstt.service
systemctl daemon-reload
systemctl stop slowdns.service 2>/dev/null || true
systemctl disable slowdns.service 2>/dev/null || true
rm -f /etc/systemd/system/slowdns.service
systemctl stop slowdns-dispatch.service 2>/dev/null || true
systemctl disable slowdns-dispatch.service 2>/dev/null || true
rm -f /etc/systemd/system/slowdns-dispatch.service
systemctl daemon-reload 2>/dev/null || true
echo -e "${GREEN}Service natssh-dnstt, slowdns, dan slowdns-dispatch dihapus.${NC}"

echo -e "\n[*] Menghapus binary badvpn-udpgw & dnstt..."
rm -f /usr/local/bin/badvpn-udpgw
rm -f /usr/local/bin/dnstt-server
rm -rf /tmp/badvpn-build /tmp/dnstt-build
echo -e "${GREEN}Binary dihapus.${NC}"

IFACE="${IFACE:-$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}')}"
if [ -n "$IFACE" ] && command -v iptables >/dev/null 2>&1; then
    if iptables -w 5 -t nat -C PREROUTING -i "$IFACE" -p udp --dport 53 -j REDIRECT --to-port 5300 2>/dev/null; then
        iptables -w 5 -t nat -D PREROUTING -i "$IFACE" -p udp --dport 53 -j REDIRECT --to-port 5300 2>/dev/null || true
    fi
    iptables -w 5 -D INPUT -p udp --dport 53 -j ACCEPT 2>/dev/null || true
    iptables -w 5 -D INPUT -p udp --dport 5300 -j ACCEPT 2>/dev/null || true
    echo -e "${GREEN}Aturan redirect UDP 53 lama dihapus.${NC}"
fi

echo -e "\n[*] Membersihkan konfigurasi Nginx natssh..."
systemctl stop nginx 2>/dev/null || true
rm -f /etc/nginx/sites-enabled/natssh-ws /etc/nginx/sites-available/natssh-ws
rm -f /etc/nginx/conf.d/cdn-label.conf
rm -f /etc/nginx/stream.conf
rm -f /etc/nginx/stream.d/ssh_direct.conf
rm -f /etc/nginx/stream.d/dnstt.conf /etc/nginx/stream.d/sni.conf
sed -i '/include \/etc\/nginx\/stream\.conf;/d' /etc/nginx/nginx.conf 2>/dev/null || true
rm -f /etc/nginx/ssl/natssh.pem /etc/nginx/ssl/natssh_key.pem /etc/nginx/ssl/natssh_fullchain.pem /etc/nginx/ssl/natssh.crt /etc/nginx/ssl/natssh.key
if systemctl is-active --quiet nginx 2>/dev/null; then
    nginx -t 2>/dev/null && systemctl reload nginx 2>/dev/null || true
else
    systemctl start nginx 2>/dev/null || true
fi
echo -e "${GREEN}Config nginx natssh dibersihkan.${NC}"

# Jangan hapus nginx otomatis (dipertahankan untuk 3x-ui/reverse proxy)
echo -e "${YELLOW}Package nginx dipertahankan (berguna untuk 3x-ui/reverse proxy).${NC}"

echo -e "\n[*] Membersihkan crontab natssh..."
crontab_l=$(crontab -l 2>/dev/null)
crontab_tmp=$(mktemp)
echo "$crontab_l" | grep -v "unsuspend.sh" | grep -v "autobackup.sh" | grep -v "apply_speed.sh" | grep -v "generate_cdn_geo.sh" | grep -v "systemctl.*restart.*natssh-ws" | grep -v "systemctl.*restart.*natssh-udpgw" | grep -v "systemctl.*restart.*nginx" | grep -v "sess_audit" | grep -v "dnstt_sessions" | grep -v "slowdns_sessions" | grep -v "autokill.sh" | grep -v "acme.sh --cron" > "$crontab_tmp" || true
if [ -s "$crontab_tmp" ]; then
    crontab "$crontab_tmp"
else
    crontab -r 2>/dev/null || true
fi
rm -f "$crontab_tmp"

echo -e "\n[*] Merestore sshd_config dari backup (jika ada)..."
if [ -f /etc/ssh/sshd_config.natssh_backup ]; then
    cp /etc/ssh/sshd_config.natssh_backup /etc/ssh/sshd_config
    rm -f /etc/ssh/sshd_config.natssh_backup
    systemctl restart sshd 2>/dev/null || systemctl restart ssh 2>/dev/null
    echo -e "${GREEN}sshd_config dikembalikan.${NC}"
else
    echo -e "${YELLOW}Tidak ada backup sshd_config. Lewati.${NC}"
fi

rm -f /usr/local/bin/natssh
echo -e "${GREEN}Perintah 'natssh' dihapus.${NC}"

echo -e "\n[*] Menghapus file skrip natssh..."
read -p "Hapus juga file di $DIR (menu.sh, ws.py, autokill.sh, natssh.sh, dll)? (y/N): " hapus_file
if [[ "$hapus_file" =~ ^[Yy]$ ]]; then
    rm -f "$DIR/menu.sh" "$DIR/ws.py" "$DIR/autokill.sh" "$DIR/natssh.sh" "$DIR/natssh_amazonlinux.sh" "$DIR/slowdns.sh" "$DIR/slowdns_amazonlinux.sh" "$DIR/slowdns_dispatch.py" "$DIR/slowdns_dispatch_history.py" "$DIR/autobackup.sh" "$DIR/uninstall.sh" "$DIR/uninstall_amazonlinux.sh" "$DIR/promo_rotate.sh" "$DIR/sess_audit.py" "$DIR/reap.py" "$DIR/audit_kill.py" "$DIR/ws_match.py" "$DIR/generate_cdn_geo.sh" "$DIR/apply_speed.sh" "$DIR/unsuspend.sh"
    read -p "Hapus juga data (logs, config, banners, limits, dnstt, .acme.sh)? (y/N): " hapus_data
    if [[ "$hapus_data" =~ ^[Yy]$ ]]; then
        rm -f "$DIR/logs/slowdns_dispatch.jsonl"
        rm -rf "$DIR/banners" "$DIR/logs" "$DIR/limits" "$DIR/dnstt" "$DIR/slowdns" "$DIR/suspended"
        rm -f "$DIR/config/host.conf" "$DIR/config/port.conf" "$DIR/config/ip.conf" "$DIR/config/hide_ip.conf" "$DIR/config/suspend_minutes.conf" "$DIR/config/cdn_geo.conf" "$DIR/config/cf_ips.cache" "$DIR/config/cfront_ips.cache" "$DIR/config/host_cf.conf" "$DIR/config/.env" "$DIR/config/promo"
        echo -e "${GREEN}Data natssh terhapus (acme.sh/.acme.sh dipertahankan).${NC}"
    else
        echo -e "${YELLOW}Data dipertahankan.${NC}"
    fi
    rmdir "$DIR" 2>/dev/null || true
    echo -e "${GREEN}File skrip natssh dihapus dari $DIR.${NC}"
else
    echo -e "${YELLOW}File skrip tetap dipertahankan.${NC}"
fi

echo -e "\n${CYAN}================================================${NC}"
echo -e "${GREEN} UNINSTALL NATSSH (Amazon Linux) SELESAI!       ${NC}"
echo -e "${CYAN}================================================${NC}"
