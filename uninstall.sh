#!/bin/bash
# Uninstaller for natssh (SSH WebSocket Proxy & Autokill)
# Idempotent: aman dijalankan ulang.
#
# Opsi:
#   -y, --yes         jawab "ya" otomatis untuk hapus file/data & restart sshd
#       --purge-nginx  ikut hapus package nginx (default: dipertahankan)

RED='\u001b[0;31m'
GREEN='\u001b[0;32m'
YELLOW='\u001b[0;33m'
CYAN='\u001b[0;36m'
NC='\u001b[0m'

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || DIR="/root/natssh"
AUTO_YES=0
PURGE_NGINX=0

for arg in "$@"; do
    case "$arg" in
        -y|--yes) AUTO_YES=1 ;;
        --purge-nginx) PURGE_NGINX=1 ;;
        -h|--help)
            echo "Usage: $0 [-y|--yes] [--purge-nginx]"
            exit 0 ;;
        *)
            echo -e "${RED}Argumen tidak dikenal: $arg${NC}" >&2
            echo "Usage: $0 [-y|--yes] [--purge-nginx]" >&2
            exit 1 ;;
    esac
done

# ask <prompt> — yes kalau dijawab y/Y, atau kalau mode -y aktif.
ask() {
    local ans
    if [ "$AUTO_YES" -eq 1 ]; then
        return 0
    fi
    read -r -p "$1 " ans
    [[ "$ans" =~ ^[Yy]$ ]]
}

echo -e "${CYAN}================================================${NC}"
echo -e "${YELLOW}   UNINSTALL NATSSH (WebSocket Proxy & Autokill)  ${NC}"
echo -e "${CYAN}================================================${NC}"

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Tolong jalankan skrip ini sebagai root (sudo -i).${NC}"
    exit 1
fi

[ -n "$DIR" ] || DIR="/root/natssh"

echo -e "\n[*] Menghentikan dan menghapus unit systemd natssh / slowdns / dnstt..."

# Instance udpgw yang dikenal (template tidak bisa di-stop langsung).
for pp in 7100 7200 7300 7400 7500; do
    systemctl disable --now "natssh-udpgw@${pp}" >/dev/null 2>&1 || true
done

# Kumpulkan unit dari file unit DAN unit yang sedang aktif.
units="$(systemctl list-unit-files --no-legend 2>/dev/null | awk '$1 ~ /^(natssh-|slowdns|dnstt)/ {print $1}')"
units="$units $(systemctl list-units --all --no-legend 2>/dev/null | awk '$1 ~ /^(natssh-|slowdns|dnstt)/ {print $1}')"
for u in $units; do
    case "$u" in
        *@.service) continue ;;   # lewati template murni, instance sudah ditangani
    esac
    systemctl stop "$u" >/dev/null 2>&1 || true
    systemctl disable --now "$u" >/dev/null 2>&1 || true
done

# Sisa proses python natssh yang tidak terkelola systemd.
for pid in $(pgrep -f '^([^[:space:]]*/)?python3 .*natssh/.*\.py$' 2>/dev/null); do
    [ "$pid" = "$$" ] || kill "$pid" >/dev/null 2>&1 || true
done

# Hapus file unit DAN symlink enable-nya (wildcard, bukan nama exact).
rm -f /etc/systemd/system/natssh-* /etc/systemd/system/slowdns* /etc/systemd/system/dnstt* 2>/dev/null || true
rm -f /etc/systemd/system/multi-user.target.wants/natssh-* \
      /etc/systemd/system/multi-user.target.wants/slowdns* \
      /etc/systemd/system/multi-user.target.wants/dnstt* 2>/dev/null || true
systemctl daemon-reload >/dev/null 2>&1 || true
systemctl reset-failed >/dev/null 2>&1 || true
echo -e "${GREEN}Unit systemd dibersihkan.${NC}"

echo -e "\n[*] Menghapus binary badvpn-udpgw / natssh / dnstt-server..."
rm -f /usr/local/bin/badvpn-udpgw /usr/local/bin/natssh /usr/local/bin/dnstt-server
rm -rf /tmp/badvpn-build
echo -e "${GREEN}Binary dibersihkan.${NC}"

echo -e "\n[*] Membersihkan aturan iptables / tc SlowDNS & speed limit..."
IFACE="${IFACE:-$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}')}"
if [ -n "$IFACE" ] && command -v iptables >/dev/null 2>&1; then
    iptables -w 5 -t nat -D PREROUTING -i "$IFACE" -p udp --dport 53 -j REDIRECT --to-port 5300 >/dev/null 2>&1 || true
    iptables -w 5 -D INPUT -p udp --dport 53 -j ACCEPT >/dev/null 2>&1 || true
    iptables -w 5 -D INPUT -p udp --dport 5300 -j ACCEPT >/dev/null 2>&1 || true
fi
if command -v tc >/dev/null 2>&1; then
    for dev in eth0 ifb0; do
        tc qdisc del dev "$dev" root >/dev/null 2>&1 || true
        tc qdisc del dev "$dev" ingress >/dev/null 2>&1 || true
    done
    ip link del ifb0 >/dev/null 2>&1 || true
fi
echo -e "${GREEN}Aturan jaringan dibersihkan.${NC}"

echo -e "\n[*] Membersihkan konfigurasi nginx..."
rm -f /etc/nginx/sites-enabled/natssh* /etc/nginx/sites-available/natssh*
rm -f /etc/nginx/conf.d/cdn-label.conf
rm -f /etc/nginx/stream.d/*natssh* /etc/nginx/stream.d/*dnstt* \
      /etc/nginx/stream.d/*sni* /etc/nginx/stream.d/*ssh_direct*
rm -f /etc/nginx/stream.conf
rm -f /etc/nginx/ssl/*natssh* /etc/nginx/ssl/*NATSSH*
rmdir /etc/nginx/ssl >/dev/null 2>&1 || true
sed -i '/include[[:space:]]*\/etc\/nginx\/stream\.conf;/d' /etc/nginx/nginx.conf 2>/dev/null || true
if command -v nginx >/dev/null 2>&1; then
    nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1 || true
fi
echo -e "${GREEN}Konfigurasi nginx dibersihkan.${NC}"

if [ "$PURGE_NGINX" -eq 1 ]; then
    echo -e "\n[*] Purge package nginx..."
    apt-get purge -y nginx nginx-common libnginx-mod-stream >/dev/null 2>&1 || true
    apt-get autoremove -y >/dev/null 2>&1 || true
    rm -rf /etc/nginx
    echo -e "${GREEN}Package nginx dihapus.${NC}"
elif [ "$AUTO_YES" -eq 0 ]; then
    echo -e "\n${YELLOW}Package nginx dipertahankan. (pakai --purge-nginx kalau mau dihapus)${NC}"
fi

echo -e "\n[*] Membersihkan crontab..."
if command -v crontab >/dev/null 2>&1; then
    crontab_tmp="$(mktemp)"
    crontab -l 2>/dev/null | grep -Ev -i \
        'natssh|slowdns|dnstt|promo_disrupt|autokill|unsuspend\.sh|sess_audit|generate_cdn_geo|apply_speed|autobackup|acme\.sh --cron' \
        > "$crontab_tmp" 2>/dev/null || true
    if [ -s "$crontab_tmp" ]; then
        crontab "$crontab_tmp" 2>/dev/null || true
    else
        crontab -r 2>/dev/null || true
    fi
    rm -f "$crontab_tmp"
fi
echo -e "${GREEN}Crontab dibersihkan.${NC}"

echo -e "\n[*] Merestore sshd_config dari backup (rollback)..."
# Prioritaskan backup bertimestamp (nama mengandung tanggal), baru fallback ke nama polos.
sshd_backup="$(ls -1 /etc/ssh/sshd_config.natssh_backup_* 2>/dev/null | tail -1)"
if [ -z "$sshd_backup" ] && [ -f /etc/ssh/sshd_config.natssh_backup ]; then
    sshd_backup="/etc/ssh/sshd_config.natssh_backup"
fi
if [ -n "$sshd_backup" ] && [ -f "$sshd_backup" ]; then
    cp -f "$sshd_backup" /etc/ssh/sshd_config
    echo -e "${GREEN}sshd_config dikembalikan dari: $sshd_backup${NC}"
else
    echo -e "${YELLOW}Tidak ada backup. Membuang baris natssh secara manual...${NC}"
    sed -i -E '/^[[:space:]]*#?[[:space:]]*(Banner|ClientAliveInterval|ClientAliveCountMax|PermitTunnel|GatewayPorts|TCPKeepAlive|MaxSessions|MaxStartups|UseDNS|Compression|AllowTcpForwarding)[[:space:]]/d' /etc/ssh/sshd_config 2>/dev/null || true
fi
rm -f /etc/ssh/sshd_config.natssh_backup*
rm -f /etc/issue.net
if ask "Restart sshd sekarang agar konfigurasi aktif? (y/N):"; then
    systemctl restart sshd >/dev/null 2>&1 || systemctl restart ssh >/dev/null 2>&1 || true
    echo -e "${GREEN}sshd direstart.${NC}"
else
    echo -e "${YELLOW}sshd belum direstart — lakukan manual kalau perlu.${NC}"
fi

echo -e "\n[*] File & data natssh..."
if ask "Hapus SELURUH folder natssh ($DIR) beserta isinya? (y/N):"; then
    rm -rf "$DIR"
    echo -e "${GREEN}Folder $DIR dihapus.${NC}"
else
    echo -e "${YELLOW}Folder dipertahankan. Membersihkan file yang dikenal saja...${NC}"
    rm -f "$DIR"/menu.sh "$DIR"/ws.py "$DIR"/autokill.sh "$DIR"/natssh.sh \
          "$DIR"/natssh_amazonlinux.sh "$DIR"/slowdns.sh "$DIR"/slowdns_amazonlinux.sh \
          "$DIR"/slowdns/slowdns_dispatch_history.py "$DIR"/slowdns/slowdns_match.py "$DIR"/slowdns/slowdns_sessions.py "$DIR"/autokill_v2.sh \
          "$DIR"/autobackup.sh "$DIR"/uninstall.sh "$DIR"/uninstall_amazonlinux.sh \
          "$DIR"/sess_audit.py "$DIR"/reap.py "$DIR"/audit_kill.py \
          "$DIR"/ws_match.py "$DIR"/generate_cdn_geo.sh "$DIR"/unsuspend.sh \
          "$DIR"/apply_speed.sh "$DIR"/install.sh "$DIR"/install_amazonlinux.sh \
          "$DIR"/install_api.sh "$DIR"/install_dnstt.sh "$DIR"/install_dnstt_amazonlinux.sh \
          "$DIR"/install-slowdns.sh "$DIR"/dispatcher.py "$DIR"/menu-slowdns.sh \
          "$DIR"/scripts/promo_manage.sh "$DIR"/scripts/promo_disrupt.sh \
          "$DIR"/.api_token "$DIR"/api.log
    if ask "Hapus juga log, backup, banner, config, dan cache? (y/N):"; then
        rm -rf "$DIR"/banners "$DIR"/logs "$DIR"/config "$DIR"/api "$DIR"/packages \
               "$DIR"/__pycache__ "$DIR"/dnstt "$DIR"/slowdns "$DIR"/suspended \
               "$DIR"/limits "$DIR"/config/promo "$DIR"/api/.env
        rm -f "$DIR"/logs/*.bak-* "$DIR"/logs/*.old "$DIR"/backup_akun_ssh.sh \
              /root/backup_akun_ssh.sh /root/.acme.sh
    fi
    rmdir "$DIR" >/dev/null 2>&1 || true
    echo -e "${GREEN}Pembersihan selektif selesai.${NC}"
fi

echo -e "\n${CYAN}================================================${NC}"
echo -e "${GREEN} UNINSTALL SELESAI!                             ${NC}"
echo -e "${CYAN}================================================${NC}"
