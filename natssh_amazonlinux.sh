#!/bin/bash
# Installer for natssh (SSH WebSocket Proxy & Autokill untuk VPS NAT)
# Repo: https://github.com/valvatacea/natssh.git
# Path dinamis: $(pwd) = direktori tempat installer dijalankan

# ============================================================================
# PERMISSION ROOT (wajib pada Amazon Linux / casavaxing)
# /root bawaan mode 750 (hanya root & group root yang bisa masuk).
# Skrip ini dieksekusi oleh user non-root (ec2-user) saat dipakai via menu
# atau cron tanpa sudo. Tanpa traverse permission pada /root/, semua path
# di bawah /root/natssh/ akan gagal diakses diam-diam (Permission denied).
# Oleh karena itu: /root diubah ke 711 (boleh lewat, tidak boleh isi folder),
# sementara /root/natssh dan isinya dibuka ke 755/644 agar bisa dibaca dieksekusi
# oleh user non-root. Ini tidak membuka isi /root untuk umum — hanya memberi
# jalan lolos ke direktori natssh yang sengaja diletakkan di sini.
# ============================================================================
chmod 711 /root 2>/dev/null || true
chmod 755 "$DIR" 2>/dev/null || true
chmod 755 "$DIR/slowdns" 2>/dev/null || true
chmod 755 "$DIR/slowdns/logs" 2>/dev/null || true
chmod 644 "$DIR"/*.py 2>/dev/null || true
chmod 644 "$DIR"/*.jsonl 2>/dev/null || true
chmod 644 "$DIR/slowdns"/*.py 2>/dev/null || true
chmod 644 "$DIR/slowdns"/*.jsonl 2>/dev/null || true

RED='\u001b[0;31m'
GREEN='\u001b[0;32m'
YELLOW='\u001b[0;33m'
CYAN='\u001b[0;36m'
NC='\u001b[0m'

port_owner() {
    # $1 = port -> "nama_proses(pid=...)" atau "?"
    ss -ltnp 2>/dev/null | awk -v p=":$1" '$4 ~ p {
        if (match($0, /users:\(\("[^"]+"/)) {
            print substr($0, RSTART+9, RLENGTH-10)
        } else { print "?" }
        exit
    }'
}

cek_reuse() {
    # $1=label  $2=port  $3=flag_sebelumnya(0/1)  $4=expected_owner
    local label="$1" port="$2" was_used="$3" expected="$4" owner
    owner="$(port_owner "$port")"
    if [ "$was_used" = "0" ]; then
        echo -e "${GREEN}PORT ${label} ${port}: BARU${NC}"
        return 0
    fi
    if [ -z "$owner" ]; then
        echo -e "${RED}PORT ${label} ${port}: REUSE GAGAL — tidak ada listener${NC}"
        return 1
    fi
    if [[ "$owner" == *"$expected"* ]]; then
        echo -e "${GREEN}PORT ${label} ${port}: REUSE BERHASIL — ${owner}${NC}"
        return 0
    fi
    echo -e "${YELLOW}PORT ${label} ${port}: REUSE GAGAL — dipakai ${owner}, bukan ${expected}${NC}"
    return 1
}

# ── Helper: tulis/perbarui key=value ke config/.env tanpa duplikasi ──
env_set() {
    local key="$1" val="$2" env_file="${DIR}/config/.env"
    mkdir -p "$(dirname "$env_file")"
    if grep -q "^${key}=" "$env_file" 2>/dev/null; then
        sed -i "s|^${key}=.*|${key}=${val}|" "$env_file"
    else
        echo "${key}=${val}" >> "$env_file"
    fi
}

# ── Helper: email akun ACME (validasi + prompt bila hilang/tidak valid) ──
email_acme_valid() {
    local e="${1,,}"
    # buang spasi di ujung/awal (bikin email valid nggak ditolak gara-gara spasi)
    e="${e#"${e%%[![:space:]]*}"}"
    e="${e%"${e##*[![:space:]]}"}"
    [[ "$e" =~ ^[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$ ]] || return 1
    case "$e" in
        *@example.com|*@example.org|*@example.net|*.test|*.invalid|*.localhost) return 1 ;;
    esac
    return 0
}

# Akun lama di acme.sh boleh pakai email placeholder — yang penting ada email.
acme_akun_ada() {
    local conf="$HOME/.acme.sh/account.conf" cur
    cur=$(grep -E '^ACCOUNT_EMAIL=' "$conf" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d "\"'")
    [[ -n "$cur" && "$cur" == *@* ]]
}

pastikan_email_acme() {
    local conf="$HOME/.acme.sh/account.conf" email env_file="${DIR}/config/.env"
    local timeout_s="${ACME_REGISTER_TIMEOUT:-30}" rc=0

    # Kalau acme.sh sudah punya akun dan user nggak set ACME_Email eksplisit,
    # jangan daftarkan ulang (ini yang bikin install hang di sini).
    if [ -z "${ACME_Email:-}" ] && acme_akun_ada; then
        echo -e "${GREEN}Akun ACME sudah terdaftar, registrasi dilewati.${NC}"
        return 0
    fi

    email="${ACME_Email:-${CF_Email:-}}"
    if [ -z "$email" ] && [ -f "$env_file" ]; then
        email=$(grep -E '^ACME_Email=' "$env_file" 2>/dev/null | tail -1 | cut -d= -f2-)
        if [ -z "$email" ]; then
            email=$(grep -E '^CF_Email=' "$env_file" 2>/dev/null | tail -1 | cut -d= -f2-)
        fi
    fi
    if ! email_acme_valid "$email"; then
        read -p "Email untuk akun ACME (notifikasi sertifikat, kosongkan untuk lewati): " email
        if [ -z "$email" ]; then
            echo -e "${YELLOW}Email ACME kosong — registrasi dilewati.${NC}"
            return 0
        fi
        if ! email_acme_valid "$email"; then
            echo -e "${RED}Email tidak valid. Dibatalkan.${NC}"
            return 1
        fi
    fi

    echo -e "${YELLOW}Mendaftarkan email ke CA (timeout ${timeout_s}s)...${NC}"
    if command -v timeout >/dev/null 2>&1; then
        timeout "$timeout_s" "$HOME/.acme.sh/acme.sh" --register-account \
            --server "${ACME_SERVER:-letsencrypt}" -m "$email" || rc=$?
    else
        "$HOME/.acme.sh/acme.sh" --register-account \
            --server "${ACME_SERVER:-letsencrypt}" -m "$email" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        echo -e "${YELLOW}Registrasi email gagal/timeout (rc=$rc). Instalasi tetap dilanjutkan.${NC}"
        return 0
    fi
    env_set "ACME_Email" "$email"
    echo -e "${GREEN}Email akun ACME tersimpan: ${email}${NC}"
    return 0
}

# Ekstraksi root domain menggunakan Public Suffix List (unduh dari publicsuffix.org)
extract_root_domain() {
    local domain="$1"
    local psl_file="$2"
    local parts count best_len line trimmed
    local best_suffix="" best_len=0

    # Hitung jumlah label domain (titik + 1)
    local ddots="${domain//[^.]/}"
    parts=${#ddots}
    parts=$((parts + 1))

    local line_count=0
    while IFS= read -r line; do
        line_count=$((line_count + 1))
        # Progress tiap 2000 baris
        if [ $((line_count % 2000)) -eq 0 ]; then
            echo -e "${YELLOW}   ... memproses baris ke-$line_count${NC}" >&2
        fi

        # Trim whitespace (bash only, tidak pakai sed)
        trimmed="${line#"${line%%[![:space:]]*}"}"
        trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
        line="$trimmed"

        [[ -z "$line" || "$line" == \/\/ ]] && continue

        # Hilangkan leading *. dari wildcard rules
        if [[ "$line" == \*.* ]]; then
            line="${line#*.}"
        fi

        # Lewati exceptions (!rule)
        [[ "$line" == !* ]] && continue
        [[ -z "$line" ]] && continue

        # Hitung jumlah label suffix (titik + 1)
        local sdots="${line//[^.]/}"
        count=${#sdots}
        count=$((count + 1))

        # Cek apakah domain cocok dengan suffix (sama atau diakhiri dengan .suffix)
        if [[ "$domain" == "$line" || "$domain" == *".$line" ]]; then
            if [ "$count" -gt "$best_len" ] && [ "$parts" -gt "$count" ]; then
                best_suffix="$line"
                best_len="$count"
            fi
        fi
    done < "$psl_file"

    echo -e "${GREEN}   Selesai memproses $line_count baris PSL${NC}" >&2

    if [ -n "$best_suffix" ]; then
        # Ekstrak root domain: hilangkan label di depan sampai tersisa best_len label
        local start=$((parts - best_len))
        local remaining="$domain"
        local idx=1
        while [ $idx -lt $start ]; do
            remaining="${remaining#*.}"
            idx=$((idx + 1))
        done
        echo "$remaining"
        return 0
    fi
    return 1
}

echo -e "${CYAN}================================================${NC}"
echo -e "${YELLOW}   INSTALASI NATSSH (WebSocket Proxy & Autokill)  ${NC}"
echo -e "${CYAN}================================================${NC}"

if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}Tolong jalankan skrip ini sebagai root (sudo -i).${NC}"
  exit 1
fi

DIR=$(pwd)

# ── Idempotensi: jangan install ulang tanpa konfirmasi ──
if [ -f "$DIR/config/.env" ] || [ -f /etc/systemd/system/natssh-ws.service ]; then
    echo -e "${YELLOW}Peringatan: natssh sudah terinstal di $DIR${NC}"
    read -p "Lanjutkan install ulang? Semua konfigurasi akan ditimpa. (y/N): " reinstall_confirm
    if [[ ! "$reinstall_confirm" =~ ^[Yy]$ ]]; then
        echo -e "${RED}Instalasi dibatalkan.${NC}"
        exit 0
    fi
fi
## Fase 1: Setup & Validasi Awal (selesai)

ulimit -n 65535

echo -e "\n[*] Memeriksa dependensi..."
if ! command -v python3 &> /dev/null; then
    echo -e "${YELLOW}Python3 belum terinstal. Menginstal...${NC}"
    dnf makecache -y && dnf install -y python3
else
    echo -e "${GREEN}Python3 sudah terinstal.${NC}"
fi
read -p "Maksimal perangkat per akun / batas autokill (default: 5): " max_login
max_login=${max_login:-5}
if ! [[ "$max_login" =~ ^[0-9]+$ ]] || [ "$max_login" -lt 1 ] || [ "$max_login" -gt 20 ]; then
    echo "Batas perangkat tidak valid!"; exit 1
fi

read -p "Masukkan Port SSH WS (kosongkan untuk otomatis): " ws_port
if [ -z "$ws_port" ]; then
    ws_port=20865
fi
if ! [[ "$ws_port" =~ ^[0-9]+$ ]] || [ "$ws_port" -lt 1 ] || [ "$ws_port" -gt 65535 ]; then
    echo "Port tidak valid!"; exit 1
fi
WS_PORT_WAS_USED=0
if ss -tln | grep -q ":${ws_port} "; then
    WS_PORT_WAS_USED=1
    echo -e "${YELLOW}Port ${ws_port} sudah dipakai; akan diverifikasi setelah service jalan.${NC}"
fi

# Port SSH Direct (raw TCP listener di ws.py, untuk SSH non-WebSocket)
default_direct=$((ws_port + 4))
read -p "Masukkan Port SSH Direct (kosongkan untuk otomatis): " direct_port
if [ -z "$direct_port" ]; then
    direct_port=$default_direct
fi
if ! [[ "$direct_port" =~ ^[0-9]+$ ]] || [ "$direct_port" -lt 1 ] || [ "$direct_port" -gt 65535 ]; then
    echo "Port SSH Direct tidak valid!"; exit 1
fi
DIRECT_PORT_WAS_USED=0
if ss -tln | grep -q ":${direct_port} "; then
    DIRECT_PORT_WAS_USED=1
    echo -e "${YELLOW}Port ${direct_port} sudah dipakai; akan diverifikasi setelah service jalan.${NC}"
fi

echo -e "\n[*] Direktori instalasi: $DIR"

mkdir -p "$DIR/config"
mkdir -p "$DIR/config/promo"
mkdir -p "$DIR/logs"
mkdir -p "$DIR/suspended"
mkdir -p /etc/nginx/ssl

echo -e "\n[*] Konfigurasi Domain/Host (wajib diisi)"
while true; do
    read -p "Masukkan Domain/Host (Contoh: id1.xenonblue.qzz.io): " ssl_domain
    ssl_domain=$(echo "$ssl_domain" | xargs)
    if [ -z "$ssl_domain" ]; then
        echo -e "${RED}Domain/Host wajib diisi, tidak boleh kosong!${NC}"
    else
        break
    fi
done

# Backup .env untuk rollback jika instalasi gagal di tengah jalan
INSTALL_SUKSES=0
ENV_BACKUP=0
if [ -f "$DIR/config/.env" ]; then
    cp "$DIR/config/.env" "$DIR/config/.env.bak"
    ENV_BACKUP=1
fi

_rollback_env() {
    if [ "$INSTALL_SUKSES" -eq 0 ] && [ "$ENV_BACKUP" -eq 1 ] && [ -f "$DIR/config/.env.bak" ]; then
        cp "$DIR/config/.env.bak" "$DIR/config/.env"
        rm -f "$DIR/config/.env.bak"
        echo -e "${RED}Rollback: config/.env dikembalikan ke versi sebelumnya.${NC}"
    fi
}
trap '_rollback_env' EXIT

env_set "DOMAIN" "$ssl_domain"
echo -e "${GREEN}Domain disimpan ke $DIR/config/.env${NC}"

# Ekstraksi root domain via Public Suffix List, fallback ke .env jika gagal
echo -e "\n[*] Mengecek Public Suffix List..."
PSL_FILE="$DIR/config/public_suffix_list.dat"
root_domain=""
if [ -s "$PSL_FILE" ]; then
    echo -e "${GREEN}PSL sudah tersedia di $PSL_FILE, lewati unduhan.${NC}"
else
    echo -e "[*] Mengunduh Public Suffix List..."
    if wget -q "https://publicsuffix.org/list/public_suffix_list.dat" -O "$PSL_FILE" 2>/dev/null; then
        echo -e "${GREEN}PSL tersimpan di $PSL_FILE.${NC}"
    else
        echo -e "${YELLOW}Gagal unduh Public Suffix List, pakai fallback .env${NC}"
    fi
fi

if [ -s "$PSL_FILE" ]; then
    root_domain=$(extract_root_domain "$ssl_domain" "$PSL_FILE")
    if [ -z "$root_domain" ]; then
        echo -e "${YELLOW}Public Suffix List tidak dapat menentukan root domain, pakai fallback .env${NC}"
        root_domain="$ssl_domain"
    fi
fi

if [ -z "$root_domain" ]; then
    echo -e "${YELLOW}PSL tidak tersedia, pakai fallback .env${NC}"
    root_domain="$ssl_domain"
fi
echo -e "${GREEN}Root domain untuk sertifikat: ${root_domain}${NC}"

# Validasi suffix domain terhadap Public Suffix List
if [ "$root_domain" = "$ssl_domain" ]; then
    echo -e "${YELLOW}Peringatan: Suffix domain '${ssl_domain}' tidak ditemukan dalam Public Suffix List.${NC}"
    echo -e "${YELLOW}Sertifikat SSL mungkin tidak valid untuk domain dengan suffix tidak dikenal.${NC}"
    read -p "Lanjutkan terbitkan sertifikat untuk ${root_domain}? (y/N): " confirm_suffix
    if [[ ! "$confirm_suffix" =~ ^[Yy]$ ]]; then
        echo -e "${RED}Instalasi dibatalkan.${NC}"; exit 1
    fi
fi
## Fase 2: Ekstraksi Domain & Public Suffix List (selesai)

echo -e "\n[*] Mengunduh file dari repositori..."
wget -qO "$DIR/menu.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/menu.sh
wget -qO "$DIR/ws.py" https://raw.githubusercontent.com/valvatacea/natssh/main/ws.py
wget -qO "$DIR/autokill.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/autokill.sh
wget -qO "$DIR/unsuspend.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/unsuspend.sh
wget -qO "$DIR/autobackup.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/autobackup.sh
wget -qO "$DIR/uninstall.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/uninstall.sh
wget -qO "$DIR/apply_speed.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/apply_speed.sh
wget -qO "$DIR/sess_audit.py" https://raw.githubusercontent.com/valvatacea/natssh/main/sess_audit.py
wget -qO "$DIR/reap.py" https://raw.githubusercontent.com/valvatacea/natssh/main/reap.py
wget -qO "$DIR/audit_kill.py" https://raw.githubusercontent.com/valvatacea/natssh/main/audit_kill.py
wget -qO "$DIR/ws_match.py" https://raw.githubusercontent.com/valvatacea/natssh/main/ws_match.py
wget -qO "$DIR/slowdns/slowdns_sessions.py" https://raw.githubusercontent.com/valvatacea/natssh/main/slowdns_sessions.py
wget -qO "$DIR/slowdns/slowdns_match.py" https://raw.githubusercontent.com/valvatacea/natssh/main/slowdns_match.py
wget -qO "$DIR/generate_cdn_geo.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/generate_cdn_geo.sh
wget -qO "$DIR/scripts/promo_manage.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/scripts/promo_manage.sh
wget -qO "$DIR/scripts/promo_disrupt.sh" https://raw.githubusercontent.com/valvatacea/natssh/main/scripts/promo_disrupt.sh

for f in menu.sh ws.py autokill.sh unsuspend.sh autobackup.sh uninstall.sh apply_speed.sh sess_audit.py reap.py audit_kill.py ws_match.py slowdns/slowdns_sessions.py slowdns/slowdns_match.py generate_cdn_geo.sh scripts/promo_manage.sh scripts/promo_disrupt.sh; do
    [ -s "$DIR/$f" ] || { echo "Gagal mengunduh $f (repo privat/offline?)"; exit 1; }
done
echo -e "\n[*] Port WebSocket akan disetel via Environment systemd (ws.py v2): ${ws_port}"
## Fase 3: Persiapan File & Port (selesai)

echo -e "\n[*] Mengatur izin eksekusi..."
chmod +x "$DIR/menu.sh" "$DIR/autokill.sh" "$DIR/unsuspend.sh" "$DIR/autobackup.sh" "$DIR/uninstall.sh" "$DIR/apply_speed.sh" "$DIR/sess_audit.py" "$DIR/reap.py" "$DIR/audit_kill.py" "$DIR/ws_match.py" "$DIR/slowdns/slowdns_sessions.py" "$DIR/slowdns/slowdns_match.py" "$DIR/generate_cdn_geo.sh" "$DIR/scripts/promo_manage.sh" "$DIR/scripts/promo_disrupt.sh"

echo -e "\n[*] Menghasilkan cdn_geo.conf dari cache IP Cloudflare/CloudFront..."
bash "$DIR/generate_cdn_geo.sh"
if [ -s "$DIR/config/cdn_geo.conf" ]; then
    echo -e "${GREEN}cdn_geo.conf berhasil dihasilkan.${NC}"
else
    echo -e "${YELLOW}cdn_geo.conf kosong (cache IP belum tersedia).${NC}"
fi
## Fase 4: Generate cdn_geo.conf (selesai)

# Simpan semua konfigurasi natssh ke .env SEBELUM start service
mkdir -p "$DIR/config"
env_set "NATSSH_WS_PORT" "$ws_port"
env_set "NATSSH_MAX_TOTAL" "150"
env_set "NATSSH_SSH_DIRECT_ENABLED" "1"
env_set "NATSSH_SSH_DIRECT_PORT" "$direct_port"
env_set "NATSSH_PROXY_PROTOCOL" "1"
env_set "NATSSH_TCP_HEARTBEAT" "1"
env_set "NATSSH_IDLE_TIMEOUT" "300"
env_set "NATSSH_MAX_CONN_AGE" "3600"
env_set "NATSSH_SSH_PORT" "22"
env_set "MAX_LOGIN" "$max_login"
env_set "NATSSH_MAX_PER_IP" "15"
# Deteksi interface aktif (jangan hardcode eth0; di cloud sering ens5/eth1)
DETECTED_IFACE="$(ip -o -4 route show to default 2>/dev/null | awk '{print $5}' | head -1)"
env_set "IFACE" "${DETECTED_IFACE:-eth0}"
env_set "MODE" "cdn-split"
env_set "SUSPEND_MINUTES" "15"
env_set "UP_CF" "100mbit"
env_set "DOWN_CF" "100mbit"
env_set "UP_CFRONT" "100mbit"
env_set "DOWN_CFRONT" "100mbit"

echo -e "\n[*] Mengatur Service Systemd untuk WebSocket Proxy (ws.py)..."
cat > /etc/systemd/system/natssh-ws.service <<EOF
[Unit]
Description=NATSSH WebSocket Proxy Service
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=$DIR
ExecStart=/usr/bin/python3 $DIR/ws.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable natssh-ws.service
systemctl start natssh-ws.service
echo -e "${GREEN}Service natssh-ws berhasil dibuat dan dijalankan!${NC}"
cek_reuse "WS" "$ws_port" "$WS_PORT_WAS_USED" "python3" || true
cek_reuse "DIRECT" "$direct_port" "$DIRECT_PORT_WAS_USED" "python3" || true
## Fase 5: Service Systemd & .env Configuration (selesai)

## Fase 6: badvpn-udpgw & Nginx Install (selesai)

udpgw_ports="7100 7200 7300 7400 7500"

echo -e "\n[*] Menginstal dependensi build badvpn-udpgw..."
dnf makecache -y >/dev/null 2>&1
dnf install -y gcc gcc-c++ make cmake git >/dev/null 2>&1

# tc (iproute-tc) dipakai apply_speed.sh untuk HTB/TBF + ifb
dnf install -y iproute-tc >/dev/null 2>&1
if ! command -v tc >/dev/null 2>&1; then
    echo -e "${RED}Gagal memasang tc (iproute-tc). Speed limit tidak akan bekerja.${NC}"
fi

echo -e "\n[*] Mengunduh dan build badvpn-udpgw..."
rm -rf /tmp/badvpn-build
git clone --depth 1 https://github.com/ambrop72/badvpn.git /tmp/badvpn-build >/dev/null 2>&1
mkdir -p /tmp/badvpn-build/build
cd /tmp/badvpn-build/build
cmake .. -DBUILD_NOTHING_BY_DEFAULT=1 -DBUILD_UDPGW=1 >/dev/null 2>&1
make >/dev/null 2>&1
make install >/dev/null 2>&1
cd - >/dev/null

if ! command -v badvpn-udpgw >/dev/null 2>&1; then
    echo -e "${RED}Gagal build/install badvpn-udpgw.${NC}"; exit 1
fi

# Bersihkan source/build sementara dan tools build setelah sukses.
# git dipertahankan karena dipakai oleh fitur lain (mis. update Hermes).
rm -rf /tmp/badvpn-build
dnf remove -y gcc gcc-c++ make cmake >/dev/null 2>&1
dnf autoremove -y >/dev/null 2>&1
echo -e "${GREEN}Build tools badvpn dibersihkan.${NC}"
## Fase 7: badvpn-udpgw Selesai (selesai)

echo -e "\n[*] Mengatur template Service Systemd untuk badvpn-udpgw..."
cat > /etc/systemd/system/natssh-udpgw@.service <<EOF
[Unit]
Description=NATSSH badvpn-udpgw (UDP Gateway) port %i (localhost only)
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/badvpn-udpgw --listen-addr 127.0.0.1:%i
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
for pp in $udpgw_ports; do
    systemctl enable --now natssh-udpgw@${pp} >/dev/null 2>&1
done
echo -e "${GREEN}Service natssh-udpgw aktif di: ${udpgw_ports} (localhost only).${NC}"
## Fase 8: Nginx Install (selesai)

echo -e "\n[*] Menginstal nginx (reverse proxy WebSocket)..."
DEBIAN_FRONTEND=noninteractive dnf install -y nginx >/dev/null 2>&1
if ! command -v nginx &> /dev/null; then
    echo -e "${RED}Gagal menginstal nginx.${NC}"; exit 1
fi

read -p "Masukkan Port Nginx Reverse (kosongkan untuk 443 atau 8443): " nginx_port
if [ -z "$nginx_port" ]; then
    if ss -tln | grep -q ":443 "; then
        nginx_port=8443
    else
        nginx_port=443
    fi
fi
if ! [[ "$nginx_port" =~ ^[0-9]+$ ]] || [ "$nginx_port" -lt 1 ] || [ "$nginx_port" -gt 65535 ]; then
    echo "Port tidak valid!"; exit 1
fi
NGINX_PORT_WAS_USED=0
if ss -tln | grep -q ":${nginx_port} "; then
    NGINX_PORT_WAS_USED=1
    echo -e "${YELLOW}Port ${nginx_port} sudah dipakai; akan diverifikasi dari menu.${NC}"
fi

mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled /etc/nginx/conf.d
# Amazon Linux default nginx.conf biasanya tidak include sites-enabled/* (layout Debian).
# Tambahkan include langsung di nginx.conf (bukan via conf.d) agar tidak duplikat.
if ! grep -q 'sites-enabled' /etc/nginx/nginx.conf 2>/dev/null; then
    sed -i '/include \/etc\/nginx\/conf.d\/\*.conf;/a include /etc/nginx/sites-enabled/*;' /etc/nginx/nginx.conf
fi
# Hapus file include lama (dari versi sebelumnya) agar tidak dobel
rm -f /etc/nginx/conf.d/natssh-sites.conf

rm -f /etc/nginx/sites-enabled/default

# Backup config default lalu hapus blok default server (listen 80) — setara Ubuntu
if [ -f /etc/nginx/nginx.conf ] && [ ! -f /etc/nginx/nginx.conf.bak ]; then
    cp /etc/nginx/nginx.conf /etc/nginx/nginx.conf.bak
fi
python3 - <<'PY'
import re
path = '/etc/nginx/nginx.conf'
if not __import__('os').path.exists(path):
    raise SystemExit
lines = open(path).read().splitlines(keepends=True)
out = []; i = 0; n = len(lines)
pat = re.compile(r'listen\s+80\b')
while i < n:
    if lines[i].strip() == 'server {':
        block = []; depth = 0; k = i
        while k < n:
            block.append(lines[k])
            depth += lines[k].count('{') - lines[k].count('}')
            if k > i and depth == 0:
                break
            k += 1
        text = ''.join(block)
        if pat.search(text):
            i = k + 1
            continue
        out.extend(block)
        i = k + 1
        continue
    out.append(lines[i])
    i += 1
open(path, 'w').write(''.join(out))
PY

ssl_domain=${ssl_domain}
if [ -z "$ssl_domain" ]; then
    read -p "Masukkan Domain/Host (contoh: id1.xenonblue.qzz.io): " ssl_domain
    if [ -z "$ssl_domain" ]; then
        echo -e "${RED}Domain/Host kosong! Instalasi dibatalkan.${NC}"; exit 1
    fi
fi

echo -e "\n[*] Memeriksa cron (untuk acme.sh auto-renew)..."
if ! command -v crontab >/dev/null 2>&1; then
    dnf install -y cronie >/dev/null 2>&1
    systemctl enable --now crond >/dev/null 2>&1 || true
fi

echo -e "\n[*] Memeriksa acme.sh..."
if [ -x "$HOME/.acme.sh/acme.sh" ]; then
    acme_version=$("$HOME/.acme.sh/acme.sh" --version 2>/dev/null | head -1)
    echo -e "${GREEN}acme.sh sudah terinstal: ${acme_version:-versi tidak terbaca}, lewati instalasi.${NC}"
else
    acme_email="${ACME_Email:-${CF_Email:-}}"
    if [ -z "$acme_email" ] && [ -f "$DIR/config/.env" ]; then
        acme_email=$(grep -E '^ACME_Email=' "$DIR/config/.env" 2>/dev/null | tail -1 | cut -d= -f2-)
        if [ -z "$acme_email" ]; then
            acme_email=$(grep -E '^CF_Email=' "$DIR/config/.env" 2>/dev/null | tail -1 | cut -d= -f2-)
        fi
    fi
    if [ -z "$acme_email" ]; then
        read -p "Email untuk akun ACME (notifikasi sertifikat, boleh kosong): " acme_email
    fi
    echo -e "[*] Memasang acme.sh (belum ada)..."
    if [ -n "$acme_email" ]; then
        curl https://get.acme.sh | sh -s email="$acme_email"
    else
        curl https://get.acme.sh | sh
    fi
    env_set "ACME_Email" "$acme_email"
fi

# Pemeriksaan acme.sh
if [ ! -x "$HOME/.acme.sh/acme.sh" ]; then
    echo -e "${RED}acme.sh tidak ditemukan atau tidak dapat dieksekusi di $HOME/.acme.sh/acme.sh${NC}"; exit 1
fi
acme_version=$("$HOME/.acme.sh/acme.sh" --version 2>/dev/null | head -1)
if [ -z "$acme_version" ]; then
    echo -e "${RED}Gagal menjalankan acme.sh. Periksa koneksi internet dan instalasi acme.sh.${NC}"; exit 1
fi
echo -e "${GREEN}acme.sh siap: $acme_version${NC}"
if ! pastikan_email_acme; then exit 1; fi
## Fase 9: SSL & Konfigurasi Nginx (selesai)

echo -e "\n[*] Muat variabel dari config/.env (jika ada)..."
if [ -f "$DIR/config/.env" ]; then
    set -a
    . "$DIR/config/.env"
    set +a
    echo -e "${GREEN}Variabel .env dimuat.${NC}"
else
    echo -e "${YELLOW}File config/.env tidak ditemukan, lewati.${NC}"
fi

echo -e "\n[*] Konfigurasi Cloudflare (untuk DNS challenge)..."
if [ -z "${CF_Token}" ] && [ -z "${CF_Key}" ]; then
    echo -e "${YELLOW}Pilih jenis kredensial Cloudflare:${NC}"
    echo -e "  1) API Token"
    echo -e "  2) API Key + Email"
    read -p "Pilihan (1-2, 0 = batal): " cf_pilih
    case "$cf_pilih" in
        1)
            read -p "Masukkan Cloudflare API Token: " CF_Token
            export CF_Token="${CF_Token}"
            ;;
        2)
            read -p "Masukkan Cloudflare API Key: " CF_Key
            read -p "Masukkan Cloudflare Account Email: " CF_Email
            export CF_Key="${CF_Key}"
            export CF_Email="${CF_Email}"
            ;;
        0|"")
            echo -e "${RED}Dibatalkan.${NC}"; exit 1
            ;;
        *)
            echo -e "${RED}Pilihan tidak valid.${NC}"; exit 1
            ;;
    esac
fi

# Simpan kredensial ke config/.env
if [ -n "${CF_Token}" ]; then
    env_set "CF_Token" "${CF_Token}"
    echo -e "${GREEN}Cloudflare API Token disimpan ke config/.env${NC}"
fi

if [ -n "${CF_Key}" ]; then
    env_set "CF_Key" "${CF_Key}"
    if [ -n "${CF_Email}" ]; then
        env_set "CF_Email" "${CF_Email}"
    fi
    echo -e "${GREEN}Cloudflare API Key + Email disimpan ke config/.env${NC}"
fi

if [ -z "${CF_Token}" ] && [ -n "${CF_Key}" ] && [ -z "${CF_Email}" ]; then
    echo -e "${YELLOW}CF_Key terisi tetapi CF_Email kosong.${NC}"
    read -p "Masukkan Cloudflare Account Email: " CF_Email
    if ! email_acme_valid "$CF_Email"; then
        echo -e "${RED}Email Cloudflare tidak valid. Instalasi dibatalkan.${NC}"; exit 1
    fi
    env_set "CF_Email" "$CF_Email"
    export CF_Email="$CF_Email"
fi

if [ -z "$CF_Token" ] && [ -z "${CF_Key}" ]; then
    echo -e "${RED}Kredensial Cloudflare tidak diisi. Instalasi dibatalkan.${NC}"; exit 1
fi
## Fase 10: Kredensial Cloudflare & Persiapan SSL (selesai)

echo -e "\n[*] Memeriksa perintah idn/idn2 (untuk domain internasional)..."
if ! command -v idn >/dev/null 2>&1 && ! command -v idn2 >/dev/null 2>&1; then
    echo -e "${YELLOW}idn/idn2 belum terpasang. Memasang libidn2...${NC}"
    if command -v dnf >/dev/null 2>&1; then
        dnf makecache -y -qq && dnf install -y idn2
    elif command -v apk >/dev/null 2>&1; then
        apk add idn2
    else
        echo -e "${RED}Gagal memasang idn (paket manager tidak didukung).${NC}"
    fi
fi
# Buat alias idn -> idn2 jika perlu (Amazon Linux menyediakan idn2)
if [ ! -x /usr/local/bin/idn ] && command -v idn2 >/dev/null 2>&1; then
    ln -sf "$(command -v idn2)" /usr/local/bin/idn
fi
if ! command -v idn >/dev/null 2>&1 && ! command -v idn2 >/dev/null 2>&1; then
    echo -e "${RED}idn/idn2 tidak tersedia, sertifikat untuk domain IDN mungkin gagal.${NC}"
else
    echo -e "${GREEN}idn/idn2 siap.${NC}"
fi

echo -e "\n[*] Membuat sertifikat SSL untuk ${root_domain} via acme.sh (DNS Challenge Cloudflare)..."
export CF_Token="${CF_Token:-}"
export CF_Key="${CF_Key:-}"
export CF_Email="${CF_Email:-}"
if "$HOME/.acme.sh/acme.sh" --issue --dns dns_cf -d "${root_domain}" -d "*.${root_domain}" -k ec-256 --server letsencrypt --home "$HOME/.acme.sh" --force; then
    mkdir -p /etc/nginx/ssl
    "$HOME/.acme.sh/acme.sh" --install-cert -d "${root_domain}" --home "$HOME/.acme.sh" \
        --key-file /etc/nginx/ssl/natssh_key.pem \
        --fullchain-file /etc/nginx/ssl/natssh_fullchain.pem \
        --reloadcmd "systemctl reload nginx 2>/dev/null || true"
    echo -e "${GREEN}Sertifikat berhasil dibuat di /etc/nginx/ssl/${NC}"
    CERT_OK=1
else
    echo -e "${RED}Gagal membuat sertifikat SSL.${NC}"
    echo -e "${YELLOW}Nginx tidak dijalankan. Jalankan menu natssh → Terbitkan ulang sertifikat setelah DNS siap.${NC}"
    CERT_OK=0
fi


cat > /etc/nginx/sites-available/natssh-ws <<EOF
server {
    listen ${nginx_port} ssl;
    server_name _;

    ssl_certificate /etc/nginx/ssl/natssh_fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/natssh_key.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384;
    ssl_prefer_server_ciphers on;

    location / {
        proxy_pass http://127.0.0.1:${ws_port};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Port \$server_port;
        proxy_set_header X-CDN \$cdn_label;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
}
EOF
ln -sf /etc/nginx/sites-available/natssh-ws /etc/nginx/sites-enabled/natssh-ws

echo -e "\n[*] Membuat konfigurasi label CDN untuk nginx..."
if [ ! -f "$DIR/config/cdn_geo.conf" ]; then
    touch "$DIR/config/cdn_geo.conf"
fi
cat > /etc/nginx/conf.d/cdn-label.conf <<'EOF'
geo $cdn_label {
    default "Langsung";
    include /root/natssh/config/cdn_geo.conf;
}
EOF

echo -e "\n[*] Mengoptimalkan nginx untuk WebSocket (file descriptor & connections)..."
sed -i 's/^[[:space:]]*worker_connections .*/    worker_connections 4096;/' /etc/nginx/nginx.conf
if ! grep -q 'worker_rlimit_nofile' /etc/nginx/nginx.conf; then
    sed -i '/^pid \/run\/nginx\.pid;$/a worker_rlimit_nofile 65535;' /etc/nginx/nginx.conf
fi
if [ "${CERT_OK:-0}" = "1" ]; then
    echo -e "${GREEN}Sertifikat siap, menyalakan nginx...${NC}"
    systemctl enable nginx >/dev/null 2>&1 || true
    systemctl start nginx >/dev/null 2>&1 || true
    echo -e "${GREEN}Nginx dijalankan.${NC}"
    cek_reuse "NGINX" "$nginx_port" "$NGINX_PORT_WAS_USED" "nginx" || true
else
    echo -e "${YELLOW}Nginx tidak dijalankan (sertifikat gagal). Aktifkan setelah sertifikat dibuat.${NC}"
    echo -e "${YELLOW}PORT NGINX ${nginx_port}: DITUNDA — nginx tidak dijalankan${NC}"
fi

echo -e "\n[*] Menginstal modul Nginx Stream untuk SSH Direct (TCP proxy)..."
dnf install -y nginx-mod-stream >/dev/null 2>&1

read -p "Masukkan Port Nginx Stream (kosongkan untuk 80 atau 8080): " stream_port
if [ -z "$stream_port" ]; then
    if ss -tln | grep -q ":80 "; then
        stream_port=8080
    else
        stream_port=80
    fi
fi
if ! [[ "$stream_port" =~ ^[0-9]+$ ]] || [ "$stream_port" -lt 1 ] || [ "$stream_port" -gt 65535 ]; then
    echo "Port tidak valid!"; exit 1
fi
env_set "NGINX_STREAM_PORT" "$stream_port"
STREAM_PORT_WAS_USED=0
if ss -tln | grep -q ":${stream_port} "; then
    STREAM_PORT_WAS_USED=1
    echo -e "${YELLOW}Port ${stream_port} sudah dipakai; akan diverifikasi dari menu.${NC}"
fi

mkdir -p /etc/nginx/stream.d
if ! grep -q 'include /etc/nginx/stream.conf' /etc/nginx/nginx.conf; then
    sed -i '/^http {/i include /etc/nginx/stream.conf;' /etc/nginx/nginx.conf
fi
cat > /etc/nginx/stream.d/ssh_direct.conf <<EOF
server {
    listen ${stream_port};
    proxy_pass 127.0.0.1:${direct_port};
    proxy_protocol on;
    proxy_timeout 300s;
}
EOF
cat > /etc/nginx/stream.conf <<EOF
stream {
    include /etc/nginx/stream.d/*.conf;
}
EOF
if [ "${CERT_OK:-0}" = "1" ]; then
    echo -e "${GREEN}Nginx Stream siap (config ditulis, akan aktif setelah nginx dimuat ulang).${NC}"
else
    echo -e "${YELLOW}Nginx Stream tidak dijalankan (sertifikat gagal).${NC}"
    echo -e "${YELLOW}PORT STREAM ${stream_port}: DITUNDA — nginx tidak dijalankan${NC}"
fi

echo -e "\n[*] Menyiapkan service NATSSH speed limit (tidak diaktifkan otomatis)..."
cat > /etc/systemd/system/natssh-speed.service <<EOF
[Unit]
Description=NATSSH SSH speed limit (tc)
After=network.target

[Service]
Type=oneshot
ExecStart=/root/natssh/apply_speed.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
echo -e "${GREEN}Service natssh-speed disiapkan (belum diaktifkan). Aktif setelah konfigurasi limit speed.${NC}"

echo -e "\n[*] Mengatur Cronjob untuk Autokill..."
if ! crontab -l 2>/dev/null | grep -q "autokill.sh"; then
    (crontab -l 2>/dev/null; echo "*/1 * * * * $DIR/autokill.sh") | crontab -
    env_set "SUSPEND_MINUTES" "15"
    echo -e "${GREEN}Cronjob Autokill berhasil ditambahkan (berjalan setiap 1 menit).${NC}"
else
    echo -e "${GREEN}Cronjob Autokill sudah ada.${NC}"
fi

if ! crontab -l 2>/dev/null | grep -q "unsuspend.sh"; then
    (crontab -l 2>/dev/null; echo "* * * * * $DIR/unsuspend.sh >> $DIR/logs/autokill.log 2>&1") | crontab -
fi
[ -f "$DIR/config/.env" ] || env_set "SUSPEND_MINUTES" "15"

if ! crontab -l 2>/dev/null | grep -q "sess_audit"; then
    (crontab -l 2>/dev/null; echo "*/2 * * * * /usr/bin/python3 $DIR/sess_audit.py >/dev/null 2>&1") | crontab -
fi

if ! crontab -l 2>/dev/null | grep -q "systemctl.*restart.*natssh-ws"; then
    (crontab -l 2>/dev/null; echo "0 4 * * * /usr/bin/systemctl restart natssh-ws >/dev/null 2>&1") | crontab -
fi

if ! crontab -l 2>/dev/null | grep -q "acme.sh --cron"; then
    (crontab -l 2>/dev/null; echo "0 2 * * * $HOME/.acme.sh/acme.sh --cron --home $HOME/.acme.sh >> /var/log/acme-renew.log 2>&1") | crontab -
    echo -e "${GREEN}Cronjob acme.sh auto-renew berhasil ditambahkan (berjalan setiap jam 02:00).${NC}"
else
    echo -e "${GREEN}Cronjob acme.sh auto-renew sudah ada.${NC}"
fi

if ! crontab -l 2>/dev/null | grep -q "systemctl.*restart.*natssh-udpgw"; then
    (crontab -l 2>/dev/null; echo "0 4,15 * * * /usr/bin/systemctl restart 'natssh-udpgw@*' >/dev/null 2>&1") | crontab -
fi

if ! crontab -l 2>/dev/null | grep -q "promo_disrupt.sh"; then
    (crontab -l 2>/dev/null; echo "* * * * * $DIR/scripts/promo_disrupt.sh >> $DIR/logs/promo.log 2>&1") | crontab -
fi

# nginx tidak dijadwalkan saat instalasi (sertifikat belum dibuat).

echo -e "${GREEN}Cronjob auto-restart per-layanan berhasil ditambahkan (ws 04:00, udpgw 04:15). nginx tidak dijadwalkan.${NC}"

echo -e "\n[*] Backup sshd_config untuk rollback..."
if [ ! -f /etc/ssh/sshd_config.natssh_backup ]; then
    cp /etc/ssh/sshd_config /etc/ssh/sshd_config.natssh_backup
fi

echo -e "\n[*] Mengatur Banner Pesan SSH..."
cat > /etc/issue.net <<EOF
<br>
<center>
<p align="center">
<font color="cyan">╔═══════════════════════╗</font><br>
<font color="yellow"><b>⚡ PREMIUM VPN SERVICE ⚡</b></font><br>
<font color="cyan">╠═══════════════════════╣</font><br>
<font color="green">✅ KONEKSI BERHASIL</font><br>
<font color="orange">🌍 Server : Indonesia — Premium</font><br>
<font color="aqua">🚀 Speed : up 100 Mbps</font><br>
<font color="lime">📱 Maksimal ${max_login} Perangkat/Akun</font><br>
<font color="orange">⚔ Auto-Kill AKTIF</font><br>
<font color="white">──────────────────</font><br>
<font color="red">⛔ Dilarang: Torrent · DDoS · Data Waster · Hack</font><br>
<font color="grey">🛡 Support : </font><font color="magenta"><a href="https://wa.me/6281223711096?text=Halo%2C%20saya%20ingin%20membeli%20layanan%20SSH%2FVPN.%20Bisa%20info%20paket%20dan%20harganya%3F" target="_blank" rel="noopener">+628****1096</a></font><br>
<font color="cyan">╚═══════════════════════╝</font><br>
<font color="green"><b>═══ SELAMAT MENIKMATI ═══</b></font><br>
</p>
</center>
EOF

if grep -qE "^#?\s*Banner" /etc/ssh/sshd_config; then
    sed -i 's/^\s*#\s*Banner.*/Banner \/etc\/issue.net/' /etc/ssh/sshd_config
else
    echo "Banner /etc/issue.net" >> /etc/ssh/sshd_config
fi

sed -i "/^[#[:space:]]*PasswordAuthentication[[:space:]]/d" /etc/ssh/sshd_config
echo "PasswordAuthentication yes" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*AllowTcpForwarding[[:space:]]/d" /etc/ssh/sshd_config
echo "AllowTcpForwarding yes" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*ClientAliveInterval[[:space:]]/d" /etc/ssh/sshd_config
echo "ClientAliveInterval 30" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*ClientAliveCountMax[[:space:]]/d" /etc/ssh/sshd_config
echo "ClientAliveCountMax 3" >> /etc/ssh/sshd_config

echo -e "\n[*] Mengaktifkan SSH Enhanced (TCP forwarding, tunnel, keep-alive, kapasitas)..."

sed -i "/^[#[:space:]]*PermitTunnel[[:space:]]/d" /etc/ssh/sshd_config
echo "PermitTunnel yes" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*GatewayPorts[[:space:]]/d" /etc/ssh/sshd_config
echo "GatewayPorts no" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*TCPKeepAlive[[:space:]]/d" /etc/ssh/sshd_config
echo "TCPKeepAlive yes" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*MaxSessions[[:space:]]/d" /etc/ssh/sshd_config
echo "MaxSessions 100" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*MaxStartups[[:space:]]/d" /etc/ssh/sshd_config
echo "MaxStartups 100:30:200" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*UseDNS[[:space:]]/d" /etc/ssh/sshd_config
echo "UseDNS no" >> /etc/ssh/sshd_config
sed -i "/^[#[:space:]]*Compression[[:space:]]/d" /etc/ssh/sshd_config
echo "Compression no" >> /etc/ssh/sshd_config

systemctl restart sshd 2>/dev/null || systemctl restart ssh 2>/dev/null
echo -e "${GREEN}SSH Enhanced diaktifkan.${NC}"

echo -e "\n[*] Membuat perintah pintas 'natssh'..."
cat > /usr/local/bin/natssh << EOF
#!/bin/bash
# Jalankan menu sebagai root agar passwd -S dan usermod -L/-U berjalan dengan benar.
# Tanpa sudo, menu dieksekusi sebagai user biasa (ec2-user) dan gagal diam-diam
# saat mengecek status akun / mengunci membuka kunci akun.
exec sudo $DIR/menu.sh \$@
EOF
chmod +x /usr/local/bin/natssh
echo -e "${GREEN}Perintah 'natssh' telah dibuat (jalan sebagai root via sudo). Ketik 'natssh' untuk membuka menu.${NC}"
echo -e "\n[*] SlowDNS server (opsional)..."
if [ ! -f "$DIR/slowdns/install-slowdns.sh" ]; then
    echo -e "${RED}Wrapper SlowDNS tidak ditemukan: $DIR/slowdns/install-slowdns.sh${NC}"
fi
read -p "Install SlowDNS server juga? (y/N): " install_slowdns
if [[ "$install_slowdns" =~ ^[Yy]$ ]]; then
    if [ -x "$DIR/slowdns/install-slowdns.sh" ]; then
        bash "$DIR/slowdns/install-slowdns.sh"
    else
        echo -e "${RED}Gagal menyiapkan install-slowdns.sh.${NC}"
    fi
fi

# Tandai natssh sukses agar hook DNSTT tidak memicu rollback .env (hanya setelah slowdns selesai)
INSTALL_SUKSES=1
rm -f "$DIR/config/.env.bak"

echo -e "\n${CYAN}================================================${NC}"
echo -e "${GREEN} INSTALASI SELESAI!                             ${NC}"
echo -e "${CYAN}================================================${NC}"
echo -e "1. Untuk mengelola akun, jalankan: ${YELLOW}natssh${NC}"
echo -e "2. Untuk mengecek status WebSocket: ${YELLOW}systemctl status natssh-ws${NC}"
echo -e "3. Port WebSocket Anda saat ini: ${YELLOW}${ws_port}${NC}"
echo -e "4. Batas perangkat per akun (autokill): ${YELLOW}${max_login}${NC}"
echo -e "5. badvpn-udpgw (localhost only): ${YELLOW}${udpgw_ports}${NC}"
echo -e "6. Nginx reverse proxy (port publik): ${YELLOW}${nginx_port}${NC} -> 127.0.0.1:${ws_port}"
echo -e "7. SSH Direct (TCP listener): ${YELLOW}${direct_port}${NC}"
echo -e "8. Nginx Stream (SSH Direct via proxy): ${YELLOW}${stream_port}${NC} -> 127.0.0.1:${direct_port}"

# Tandai instalasi sukses agar trap rollback tidak aktif
INSTALL_SUKSES=1
rm -f "$DIR/config/.env.bak"
