#!/bin/bash
# Wrapper Installer SlowDNS (dengan Dispatcher) untuk natssh.
# Pelapis di luar install.sh resmi dari paket tar.
# Tidak menimpa logika inti install.sh.

set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# Folder kerja ditentukan secara dinamis (tidak hardcode)
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${BASE_DIR}/slowdns.env"
INSTALL_SH="${BASE_DIR}/install.sh"
SLOWDNS_BIN="${BASE_DIR}/slowdns"
DISPATCH_PY="${BASE_DIR}/dispatcher.py"

# 9 variabel resmi install.sh
SLOWDNS_BINARY="slowdns"
SLOWDNS_UDP_ADDR=""
SLOWDNS_DOMAIN=""
SLOWDNS_UPSTREAM_ADDR=""
SLOWDNS_PRIVKEY_FILE="${BASE_DIR}/server.key"
SLOWDNS_EXTRA_ARGS=""
SLOWDNS_DIRECT_IPV4=""
SLOWDNS_DIRECT_INTERFACE=""
SLOWDNS_DIRECT_BINDINGS=""

# Variabel dispatcher
SLOWDNS_DISPATCH_ENABLED="0"
SLOWDNS_DISPATCH_LISTEN="127.0.0.1:20022"
SLOWDNS_SSH_TARGET="127.0.0.1:22"
SLOWDNS_VMESS_TARGET="127.0.0.1:10001"
SLOWDNS_VLESS_TARGET="127.0.0.1:10002"
SLOWDNS_TROJAN_TARGET="127.0.0.1:10003"

echo -e "${YELLOW}================================================${NC}"
echo -e "${GREEN}   WRAPPER INSTALLER SLOWDNS (dengan Dispatcher)${NC}"
echo -e "${YELLOW}================================================${NC}"
echo -e "Folder kerja: ${BASE_DIR}"
echo ""

# Ekstrak file tar di awal jika install.sh atau binary belum ada
TAR_FILE=""
shopt -s nullglob
for cand in "${BASE_DIR}/slowdns.tar" "${BASE_DIR}/slowdns.tar.gz" "${BASE_DIR}/slowdns.tgz" \
            "${BASE_DIR}/../packages/slowdns.tar" "${BASE_DIR}/../packages/slowdns.tar.gz" "${BASE_DIR}/../packages/slowdns.tgz" \
            "${BASE_DIR}/../packages/slowdns-"*.tar.gz "${BASE_DIR}/../packages/slowdns-"*.tar "${BASE_DIR}/../packages/slowdns-"*.tgz; do
    if [ -f "${cand}" ]; then
        TAR_FILE="${cand}"
        break
    fi
done
shopt -u nullglob

if [ -n "${TAR_FILE}" ]; then
    echo -e "${YELLOW}Mengekstrak ${TAR_FILE} ...${NC}"
    case "${TAR_FILE}" in
        *.tar.gz|*.tgz) tar -xzf "${TAR_FILE}" -C "${BASE_DIR}" ;;
        *.tar) tar -xf "${TAR_FILE}" -C "${BASE_DIR}" ;;
        *) echo -e "${RED}Format tar tidak dikenal: ${TAR_FILE}${NC}"; exit 1 ;;
    esac
    echo -e "${GREEN}Ekstraksi selesai.${NC}"
    echo ""
fi

# Cek file install.sh dan binary
if [ ! -x "${INSTALL_SH}" ]; then
    echo -e "${RED}install.sh tidak ditemukan atau tidak executable di ${BASE_DIR}${NC}"
    exit 1
fi
if [ ! -x "${SLOWDNS_BIN}" ]; then
    echo -e "${RED}Binary slowdns tidak ditemukan atau tidak executable di ${BASE_DIR}${NC}"
    exit 1
fi

# Cek apakah slowdns.env sudah ada (reinstall / reuse)
REUSE=0
if [ -f "${ENV_FILE}" ]; then
    echo -e "${YELLOW}Perhatian: ${ENV_FILE} sudah ada.${NC}"
    read -p "Overwrite konfigurasi lama? (y = overwrite, N = reuse / batal): " ow
    if [[ "${ow}" =~ ^[Yy]$ ]]; then
        REUSE=0
        echo -e "${YELLOW}Konfigurasi akan ditimpa.${NC}"
    else
        REUSE=1
        echo -e "${YELLOW}Reuse konfigurasi lama. Instalasi dibatalkan.${NC}"
        exit 0
    fi
fi

# Prompt input user
echo ""
echo -e "${CYAN}--- Konfigurasi SlowDNS ---${NC}"

# Listener IP
default_ip="$(ip -o -4 addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}')"
read -p "Listener IP [${default_ip}]: " listen_input
listen_input="$(echo "${listen_input}" | xargs)"
[ -n "${listen_input}" ] && default_ip="${listen_input}"

# Deteksi interface untuk NOTRACK (langsung dari listener IP)
direct_interface="$(ip route get "${default_ip}" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1); exit}')"
SLOWDNS_DIRECT_IPV4="${default_ip}"
SLOWDNS_DIRECT_INTERFACE="${direct_interface}"
echo -e "${CYAN}NOTRACK direct IP: ${SLOWDNS_DIRECT_IPV4}, interface: ${SLOWDNS_DIRECT_INTERFACE:-(kosong)}${NC}"

# UDP Port
read -p "UDP Port [53]: " port_input
port_input="$(echo "${port_input}" | xargs)"
[ -z "${port_input}" ] && port_input="53"
SLOWDNS_UDP_ADDR="${default_ip}:${port_input}"

# Domain
read -p "SlowDNS Domain (contoh: d4.kkkumanami.my.id): " domain_input
domain_input="$(echo "${domain_input}" | xargs)"
[ -z "${domain_input}" ] && { echo -e "${RED}Domain wajib diisi.${NC}"; exit 1; }
SLOWDNS_DOMAIN="${domain_input}"

# Upstream
read -p "Upstream SSH [127.0.0.1:22]: " upstream_input
upstream_input="$(echo "${upstream_input}" | xargs)"
[ -z "${upstream_input}" ] && upstream_input="127.0.0.1:22"
SLOWDNS_UPSTREAM_ADDR="${upstream_input}"

# Record type
echo ""
echo -e "${CYAN}Record Type:${NC}"
echo "  1) auto   2) TXT   3) NULL   4) ST   5) FT   6) RX   7) VX"
read -p "Pilih (1-7, default 1): " rt_input
rt_input="$(echo "${rt_input}" | xargs)"
[ -z "${rt_input}" ] && rt_input="1"
case "${rt_input}" in
    1) rt_val="auto" ;;
    2) rt_val="1" ;;
    3) rt_val="2" ;;
    4) rt_val="3" ;;
    5) rt_val="4" ;;
    6) rt_val="5" ;;
    7) rt_val="6" ;;
    *) echo -e "${RED}Pilihan tidak valid.${NC}"; exit 1 ;;
esac
SLOWDNS_EXTRA_ARGS="-record-type ${rt_val}"

# Dispatcher
echo ""
echo -e "${CYAN}--- Konfigurasi Dispatcher (SSH + Xray) ---${NC}"
read -p "Aktifkan dispatcher? (y/N): " disp_input
disp_input="$(echo "${disp_input}" | xargs)"
if [[ "${disp_input}" =~ ^[Yy]$ ]]; then
    SLOWDNS_DISPATCH_ENABLED="1"
    read -p "Dispatcher Listen [127.0.0.1:20022]: " dl_input
    dl_input="$(echo "${dl_input}" | xargs)"
    [ -n "${dl_input}" ] && SLOWDNS_DISPATCH_LISTEN="${dl_input}"

    read -p "SSH Target [127.0.0.1:22]: " ssh_input
    ssh_input="$(echo "${ssh_input}" | xargs)"
    [ -n "${ssh_input}" ] && SLOWDNS_SSH_TARGET="${ssh_input}"

    read -p "VMess Target [127.0.0.1:10001]: " vm_input
    vm_input="$(echo "${vm_input}" | xargs)"
    [ -n "${vm_input}" ] && SLOWDNS_VMESS_TARGET="${vm_input}"

    read -p "VLESS Target [127.0.0.1:10002]: " vl_input
    vl_input="$(echo "${vl_input}" | xargs)"
    [ -n "${vl_input}" ] && SLOWDNS_VLESS_TARGET="${vl_input}"

    read -p "Trojan Target [127.0.0.1:10003]: " tr_input
    tr_input="$(echo "${tr_input}" | xargs)"
    [ -n "${tr_input}" ] && SLOWDNS_TROJAN_TARGET="${tr_input}"
fi

# Tulis slowdns.env
echo ""
echo -e "${YELLOW}Menulis ${ENV_FILE} ...${NC}"

# Bersihkan nilai variabel dari tanda petik dan nama variabel yang mungkin ada
clean_val() {
    local val="$1"
    # Hapus tanda petik di awal dan akhir
    val="${val#\"}"
    val="${val%\"}"
    val="${val#\'}"
    val="${val%\'}"
    # Jika nilai berformat VAR="isi" atau VAR=isi, ambil hanya isi
    if [[ "${val}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
        val="${val#*=}"
        val="${val#\"}"
        val="${val%\"}"
    fi
    echo "${val}"
}

SLOWDNS_BINARY_VAL=$(clean_val "${SLOWDNS_BINARY}")
SLOWDNS_UDP_ADDR_VAL=$(clean_val "${SLOWDNS_UDP_ADDR}")
SLOWDNS_DOMAIN_VAL=$(clean_val "${SLOWDNS_DOMAIN}")
SLOWDNS_UPSTREAM_ADDR_VAL=$(clean_val "${SLOWDNS_UPSTREAM_ADDR}")
SLOWDNS_PRIVKEY_FILE_VAL=$(clean_val "${SLOWDNS_PRIVKEY_FILE}")
SLOWDNS_EXTRA_ARGS_VAL=$(clean_val "${SLOWDNS_EXTRA_ARGS}")
SLOWDNS_DIRECT_IPV4_VAL=$(clean_val "${SLOWDNS_DIRECT_IPV4}")
SLOWDNS_DIRECT_INTERFACE_VAL=$(clean_val "${SLOWDNS_DIRECT_INTERFACE}")
SLOWDNS_DIRECT_BINDINGS_VAL=$(clean_val "${SLOWDNS_DIRECT_BINDINGS}")
SLOWDNS_DISPATCH_ENABLED_VAL=$(clean_val "${SLOWDNS_DISPATCH_ENABLED}")
SLOWDNS_DISPATCH_LISTEN_VAL=$(clean_val "${SLOWDNS_DISPATCH_LISTEN}")
SLOWDNS_SSH_TARGET_VAL=$(clean_val "${SLOWDNS_SSH_TARGET}")
SLOWDNS_VMESS_TARGET_VAL=$(clean_val "${SLOWDNS_VMESS_TARGET}")
SLOWDNS_VLESS_TARGET_VAL=$(clean_val "${SLOWDNS_VLESS_TARGET}")
SLOWDNS_TROJAN_TARGET_VAL=$(clean_val "${SLOWDNS_TROJAN_TARGET}")

cat > "${ENV_FILE}" <<EOF
# Konfigurasi SlowDNS (dibuat oleh wrapper install-slowdns.sh)
# 9 variabel resmi install.sh (dibaca oleh install.sh):
SLOWDNS_BINARY=${SLOWDNS_BINARY_VAL}
SLOWDNS_UDP_ADDR=${SLOWDNS_UDP_ADDR_VAL}
SLOWDNS_DOMAIN=${SLOWDNS_DOMAIN_VAL}
SLOWDNS_UPSTREAM_ADDR=${SLOWDNS_UPSTREAM_ADDR_VAL}
SLOWDNS_PRIVKEY_FILE=${SLOWDNS_PRIVKEY_FILE_VAL}
SLOWDNS_EXTRA_ARGS=${SLOWDNS_EXTRA_ARGS_VAL}
SLOWDNS_DIRECT_IPV4=${SLOWDNS_DIRECT_IPV4_VAL}
SLOWDNS_DIRECT_INTERFACE=${SLOWDNS_DIRECT_INTERFACE_VAL}
SLOWDNS_DIRECT_BINDINGS=${SLOWDNS_DIRECT_BINDINGS_VAL}

# Variabel dispatcher (dibaca oleh dispatcher.py lewat EnvironmentFile systemd):
SLOWDNS_DISPATCH_ENABLED=${SLOWDNS_DISPATCH_ENABLED_VAL}
SLOWDNS_DISPATCH_LISTEN=${SLOWDNS_DISPATCH_LISTEN_VAL}
SLOWDNS_SSH_TARGET=${SLOWDNS_SSH_TARGET_VAL}
SLOWDNS_VMESS_TARGET=${SLOWDNS_VMESS_TARGET_VAL}
SLOWDNS_VLESS_TARGET=${SLOWDNS_VLESS_TARGET_VAL}
SLOWDNS_TROJAN_TARGET=${SLOWDNS_TROJAN_TARGET_VAL}
EOF
chmod 0600 "${ENV_FILE}"
echo -e "${GREEN}slowdns.env berhasil ditulis.${NC}"

# Generate key jika belum ada (install.sh membutuhkan server.key saat slowdns.env sudah ada)
if [ ! -s "${BASE_DIR}/server.key" ]; then
    echo -e "${YELLOW}Generating private key...${NC}"
    "${SLOWDNS_BIN}" -gen-key -privkey-file "${BASE_DIR}/server.key" -pubkey-file "${BASE_DIR}/server.pub" >/dev/null 2>&1 || true
    chmod 0600 "${BASE_DIR}/server.key" 2>/dev/null || true
    chmod 0644 "${BASE_DIR}/server.pub" 2>/dev/null || true
    if [ ! -s "${BASE_DIR}/server.key" ]; then
        echo -e "${RED}Gagal generate private key.${NC}"
        exit 1
    fi
    echo -e "${GREEN}Private key berhasil dibuat.${NC}"
fi

# Jalankan install.sh install
echo ""
echo -e "${YELLOW}Menjalankan install.sh install ...${NC}"
cd "${BASE_DIR}" || exit 1
bash "${INSTALL_SH}" install
INSTALL_RC=$?
if [ "${INSTALL_RC}" -ne 0 ]; then
    echo -e "${RED}install.sh gagal (exit ${INSTALL_RC}).${NC}"
    exit "${INSTALL_RC}"
fi
echo -e "${GREEN}Installasi SlowDNS selesai.${NC}"

# Pasang slowdns-dispatch.service (di akhir, setelah instalasi slowdns selesai)
echo ""
echo -e "${YELLOW}Memasang slowdns-dispatch.service ...${NC}"
DISPATCH_UNIT="/etc/systemd/system/slowdns-dispatch.service"

if [ "${SLOWDNS_DISPATCH_ENABLED}" = "1" ]; then
    # Jika service sudah ada, stop dulu sebelum reuse config
    if [ -f "${DISPATCH_UNIT}" ]; then
        echo -e "${YELLOW}Unit sudah ada. Stop sebelum reconfigure...${NC}"
        systemctl stop slowdns-dispatch >/dev/null 2>&1 || true
    fi

    cat > "${DISPATCH_UNIT}" <<EOF
[Unit]
Description=SlowDNS Dispatcher (SSH + Xray)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${BASE_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=/usr/bin/python3 ${DISPATCH_PY}
Restart=on-failure
RestartSec=2
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

    chmod 0644 "${DISPATCH_UNIT}"
    systemctl daemon-reload
    systemctl enable slowdns-dispatch >/dev/null 2>&1
    systemctl start slowdns-dispatch >/dev/null 2>&1
    DISPATCH_RC=$?
    if [ "${DISPATCH_RC}" -ne 0 ]; then
        echo -e "${RED}Gagal start slowdns-dispatch.service.${NC}"
    else
        echo -e "${GREEN}slowdns-dispatch.service aktif.${NC}"
    fi
else
    echo -e "${YELLOW}Dispatcher tidak diaktifkan. Unit tidak dipasang.${NC}"
fi

# Tampilkan public key
echo ""
echo -e "${YELLOW}================================================${NC}"
echo -e "${GREEN}   INSTALASI SELESAI${NC}"
echo -e "${YELLOW}================================================${NC}"
echo -e "Public Key (untuk HTTP Custom):"
cat "${BASE_DIR}/server.pub" 2>/dev/null || echo -e "${RED}server.pub tidak ditemukan.${NC}"
echo ""
echo -e "File konfigurasi: ${ENV_FILE}"
echo -e "Service SlowDNS : systemctl status slowdns"
echo -e "Service Dispatch: systemctl status slowdns-dispatch"
echo -e "${YELLOW}================================================${NC}"
