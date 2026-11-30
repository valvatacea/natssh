#!/bin/bash
# Installer SlowDNS (SSH over DNS) untuk natssh.
# Dipanggil dari natssh.sh atau dijalankan manual dari folder natssh.
# Paket binary diambil dari packages/slowdns-linux-amd64.tar.gz (repo natssh).

set -u

RED='\u001b[0;31m'
GREEN='\u001b[0;32m'
YELLOW='\u001b[0;33m'
NC='\u001b[0m'

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${DIR}/config/.env"
PKG="${DIR}/packages/slowdns-linux-amd64.tar.gz"
INSTALL_DIR="${DIR}/slowdns"
UNIT="/etc/systemd/system/slowdns.service"

env_set() {
    local key="$1" val="$2"
    mkdir -p "$(dirname "$ENV_FILE")"
    if grep -q "^${key}=" "$ENV_FILE" 2>/dev/null; then
        sed -i "s|^${key}=.*|${key}=${val}|" "$ENV_FILE"
    else
        echo "${key}=${val}" >> "$ENV_FILE"
    fi
}

muat_env() {
    [ -f "$ENV_FILE" ] || return 0
    set -a
    . "$ENV_FILE"
    set +a
}

if [ "${EUID}" -ne 0 ]; then
    echo -e "${RED}Jalankan sebagai root.${NC}"
    exit 1
fi

[ -f "$PKG" ] || { echo -e "${RED}Paket tidak ditemukan: $PKG${NC}"; exit 1; }
command -v systemctl >/dev/null || { echo -e "${RED}systemd tidak tersedia.${NC}"; exit 1; }
for cmd in ss ip install tar; do
    command -v "$cmd" >/dev/null || { echo -e "${RED}Perintah wajib tidak ada: $cmd${NC}"; exit 1; }
done

muat_env
# Muat konfigurasi SlowDNS dari slowdns.env (jika ada)
if [ -f "${DIR}/slowdns/slowdns.env" ]; then
    set -a
    . "${DIR}/slowdns/slowdns.env"
    set +a
fi

if [ -f "$UNIT" ] || [ -n "${SLOWDNS_DOMAIN:-}" ] || [ -n "${SLOWDNS_PUBKEY:-}" ]; then
    echo -e "${YELLOW}Peringatan: SlowDNS sudah terkonfigurasi.${NC}"
    read -p "Lanjutkan reinstall? Config dan keypair akan dipakai ulang. (y/N): " konfirmasi
    [[ "$konfirmasi" =~ ^[Yy]$ ]] || { echo -e "${RED}Dibatalkan.${NC}"; exit 0; }
fi

ENV_BACKUP=0
if [ -f "$ENV_FILE" ]; then
    cp "$ENV_FILE" "${ENV_FILE}.slowdns.bak"
    ENV_BACKUP=1
fi
_rollback() {
    local rc=$?
    if [ "$rc" -ne 0 ] && [ "$ENV_BACKUP" -eq 1 ] && [ -f "${ENV_FILE}.slowdns.bak" ]; then
        cp "${ENV_FILE}.slowdns.bak" "$ENV_FILE"
        echo -e "${RED}Rollback: .env dikembalikan dari backup.${NC}"
    fi
}
trap _rollback EXIT

# Semua variabel dipertahankan; tidak ada yang dihapus.
# Host untuk SlowDNS — prompt interaktif saat instalasi (bukan dari argumen caller)
read -p "SlowDNS Host (contoh: d4.kkkumanami.my.id): " host_input
host_input="$(echo "$host_input" | xargs)"
[ -n "$host_input" ] || { echo -e "${RED}SlowDNS Host tidak wajib diisi.${NC}"; exit 1; }
host="$host_input"

sdd="${SLOWDNS_DOMAIN:-}"

while [ -z "$sdd" ]; do
    read -p "SlowDNS Domain (SlowDNS domain wajib diisi.): " domain_input
    domain_input="$(echo "$domain_input" | xargs)"

    case "$domain_input" in
        0|batal|Batal)
            echo -e "${YELLOW}SlowDNS dilewati. Instalasi natssh tetap dilanjutkan.${NC}"
            exit 0
            ;;
    esac

    [ -n "$domain_input" ] && sdd="$domain_input"

    if [ -z "$sdd" ]; then
        echo -e "${YELLOW}Domain masih kosong dan slowdns.env belum punya SLOWDNS_DOMAIN. Silakan isi ulang.${NC}"
        continue
    fi
    if [[ ! "$sdd" =~ ^[a-zA-Z0-9.-]{3,100}$ ]]; then
        echo -e "${RED}Format Domain salah. Contoh: ns1.kkkumanami.my.id${NC}"
        sdd=""
        continue
    fi
done

if [ "${SLOWDNS_DISPATCH_ENABLED:-0}" = "1" ]; then
    upstream="${SLOWDNS_UPSTREAM_ADDR:-${SLOWDNS_DISPATCH_LISTEN:-127.0.0.1:20022}}"
    echo -e "${YELLOW}Dispatcher aktif — upstream dikunci ke ${upstream} (tidak ditanya/ diubah).${NC}"
else
    upstream="${SLOWDNS_UPSTREAM_ADDR:-127.0.0.1:22}"
    read -p "Upstream SSH [$upstream]: " upstream_input
    upstream_input="$(echo "$upstream_input" | xargs)"
    [ -n "$upstream_input" ] && upstream="$upstream_input"
fi

record_type="${SLOWDNS_RECORD_TYPE:-auto}"

# Hindari auto :53 karena systemd-resolved memakai 127.0.0.53/54.
listen_ip="${SLOWDNS_LISTEN_IP:-}"
if [ -z "$listen_ip" ]; then
    listen_ip="$(ip -o -4 addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}')"
fi
read -p "Listener IP UDP 53 [$listen_ip]: " listen_input
listen_input="$(echo "$listen_input" | xargs)"
[ -n "$listen_input" ] && listen_ip="$listen_input"
[ -n "$listen_ip" ] || { echo -e "${RED}Listener IP wajib diisi.${NC}"; exit 1; }

echo -e "\n[*] Menyiapkan folder $INSTALL_DIR ..."
mkdir -p "$INSTALL_DIR"
tar -xzf "$PKG" -C "$INSTALL_DIR"
chmod 0755 "$INSTALL_DIR/slowdns" "$INSTALL_DIR/install.sh"

# Pakai key lama kalau ada; kalau tidak, installer paket yang generate.
if [ -f "${DIR}/dnstt/server.key" ] && [ ! -f "$INSTALL_DIR/server.key" ]; then
    cp "${DIR}/dnstt/server.key" "$INSTALL_DIR/server.key"
    [ ! -f "${DIR}/dnstt/server.pub" ] || cp "${DIR}/dnstt/server.pub" "$INSTALL_DIR/server.pub"
    echo -e "${YELLOW}Mencoba memakai keypair DNSTT lama.${NC}"
fi

# Pastikan keypair sudah ada agar install.sh read_config tidak gagal
# (install.sh hanya generate key di write_files, yang dipanggil setelah read_config)
if [ ! -s "$INSTALL_DIR/server.key" ]; then
    echo -e "${YELLOW}Menghasilkan keypair SlowDNS...${NC}"
    "$INSTALL_DIR/slowdns" -gen-key -privkey-file "$INSTALL_DIR/server.key" -pubkey-file "$INSTALL_DIR/server.pub" >/dev/null 2>&1 || true
    chmod 0600 "$INSTALL_DIR/server.key" 2>/dev/null || true
    chmod 0644 "$INSTALL_DIR/server.pub" 2>/dev/null || true
fi

echo -e "[*] Menjalankan installer paket SlowDNS (listen ${listen_ip}:53, SLOWDNS_DOMAIN ${sdd}) ..."
# Tulis konfigurasi ke slowdns.env (sumber tunggal untuk semua variabel SlowDNS)
cat > "$INSTALL_DIR/slowdns.env" <<EOF
SLOWDNS_HOST="${host}"
SLOWDNS_DOMAIN="${sdd}"
SLOWDNS_UPSTREAM_ADDR="${upstream}"
SLOWDNS_UDP_ADDR="${listen_ip}:53"
SLOWDNS_EXTRA_ARGS="-record-type ${record_type}"
SLOWDNS_RECORD_TYPE="${record_type}"
SLOWDNS_PRIVKEY_FILE="$INSTALL_DIR/server.key"
SLOWDNS_PUBKEY=""
SLOWDNS_LISTEN_IP="${listen_ip}"
EOF
chmod 0600 "$INSTALL_DIR/slowdns.env"
bash "$INSTALL_DIR/install.sh" install

[ -s "$INSTALL_DIR/server.pub" ] || { echo -e "${RED}server.pub tidak dibuat.${NC}"; exit 1; }
pubkey="$(tr -d '[:space:]' < "$INSTALL_DIR/server.pub")"

# Simpan SLOWDNS_PUBKEY ke slowdns.env
if [ -f "$INSTALL_DIR/slowdns.env" ]; then
    if grep -q "^SLOWDNS_PUBKEY=" "$INSTALL_DIR/slowdns.env"; then
        sed -i "s|^SLOWDNS_PUBKEY=.*|SLOWDNS_PUBKEY=$pubkey|" "$INSTALL_DIR/slowdns.env"
    else
        echo "SLOWDNS_PUBKEY=$pubkey" >> "$INSTALL_DIR/slowdns.env"
    fi
fi

# Dispatcher SSH + Xray — unit dipasang tapi TIDAK di-start / di-enable di sini.
DISPATCH_SCRIPT="${DIR}/slowdns_dispatch.py"
DISPATCH_UNIT="/etc/systemd/system/slowdns-dispatch.service"
PYTHON_BIN="$(command -v python3 || true)"
if [ -f "$DISPATCH_SCRIPT" ] && [ -n "$PYTHON_BIN" ]; then
    chmod 0755 "$DISPATCH_SCRIPT"
    cat > "$DISPATCH_UNIT" <<EOF
[Unit]
Description=SlowDNS dispatcher (SSH + Xray)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${DIR}
ExecStart=${PYTHON_BIN} ${DISPATCH_SCRIPT}
Restart=on-failure
RestartSec=2
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload >/dev/null 2>&1 || true
    echo -e "${YELLOW}Dispatcher: unit terpasang, belum di-start. Aktifkan lewat menu setelah konfirmasi.${NC}"
else
    echo -e "${YELLOW}Dispatcher: script/python3 tidak ada, unit tidak dibuat.${NC}"
fi

if ! grep -q '^SLOWDNS_EXTRA_ARGS=' "$INSTALL_DIR/slowdns.env" 2>/dev/null; then
    echo "SLOWDNS_EXTRA_ARGS=\"-record-type ${record_type}\"" >> "$INSTALL_DIR/slowdns.env"
fi

if [ "$ENV_BACKUP" -eq 1 ]; then
    rm -f "${ENV_FILE}.slowdns.bak"
fi
trap - EXIT

echo -e "\n${GREEN}SlowDNS siap.${NC}"
echo -e "Service : ${YELLOW}systemctl status slowdns${NC}"
echo -e "SLOWDNS_DOMAIN     : ${GREEN}${sdd}${NC}"
echo -e "SLOWDNS_HOST       : ${GREEN}${host}${NC}"
echo -e "SLOWDNS_UPSTREAM_ADDR : ${GREEN}${upstream}${NC}"
echo -e "SLOWDNS_UDP_ADDR   : ${GREEN}${listen_ip}:53${NC}"
echo -e "SLOWDNS_EXTRA_ARGS : ${GREEN}-record-type ${record_type}${NC}"
echo -e "SLOWDNS_PRIVKEY_FILE : ${GREEN}${INSTALL_DIR}/server.key${NC}"
echo -e "SLOWDNS_PUBKEY   : ${GREEN}${pubkey}${NC}"
echo -e "${YELLOW}Pastikan DNS dan UDP 53 publik sudah diarahkan ke VPS oleh kamu.${NC}"
