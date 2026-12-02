#!/bin/bash
# Menu kontrol SlowDNS (skrip terpisah, tidak dimasukkan ke menu.sh natssh)
# Ditempatkan di folder kerja SlowDNS: /root/natssh/slowdns/menu-slowdns.sh
# Dapat dipanggil langsung atau lewat opsi menu natssh (butuh konfirmasi user untuk patch menu.sh)

set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# Resolve script directory (handles relative paths when run via SSH)
SCRIPT_PATH="${BASH_SOURCE[0]}"
if [[ "$SCRIPT_PATH" != /* ]]; then
    SCRIPT_PATH="$PWD/$SCRIPT_PATH"
fi
BASE_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
ENV_FILE="${BASE_DIR}/slowdns.env"
SERVICE="slowdns.service"
DISPATCH_SERVICE="slowdns-dispatch.service"
SERVER_PUB="${BASE_DIR}/server.pub"
SERVER_KEY="${BASE_DIR}/server.key"
LOG_DISPATCH="${BASE_DIR}/logs/slowdns_dispatch.jsonl"

muat_env() {
    if [ -f "${ENV_FILE}" ]; then
        while IFS='=' read -r key value || [ -n "${key}" ]; do
            key="$(echo "${key}" | xargs)"
            [ -z "${key}" ] && continue
            [[ "${key}" == \#* ]] && continue
            value="${value#\"}"
            value="${value%\"}"
            export "${key}=${value}"
        done < "${ENV_FILE}"
    fi
}

muat_env

garis() { echo -e "${GREEN}======================================${NC}"; }
pause()  { echo ""; read -r -p "Tekan Enter untuk kembali..." _ || true; }

status_layanan() {
    muat_env
    clear
    garis
    echo -e "${YELLOW}   STATUS LAYANAN SLOWDNS${NC}"
    garis

    echo -e "${CYAN}slowdns.service:${NC}"
    if systemctl is-active --quiet "${SERVICE}" 2>/dev/null; then
        echo -e "  Status : ${GREEN}active (running)${NC}"
    else
        echo -e "  Status : ${RED}inactive${NC}"
    fi
    echo -e "  Domain : ${YELLOW}${SLOWDNS_DOMAIN:-belum diatur}${NC}"
    echo -e "  UDP    : ${YELLOW}${SLOWDNS_UDP_ADDR:-belum diatur}${NC}"
    echo -e "  Upstream: ${YELLOW}${SLOWDNS_UPSTREAM_ADDR:-belum diatur}${NC}"
    echo -e "  Record Type: ${YELLOW}${SLOWDNS_EXTRA_ARGS:-belum diatur}${NC}"
    echo -e "  Direct IP (NOTRACK): ${YELLOW}${SLOWDNS_DIRECT_IPV4:-belum diatur}${NC}"
    echo -e "  Direct Interface (NOTRACK): ${YELLOW}${SLOWDNS_DIRECT_INTERFACE:-belum diatur}${NC}"
    echo -e "  Direct Bindings (NOTRACK): ${YELLOW}${SLOWDNS_DIRECT_BINDINGS:-(kosong)}${NC}"

    echo ""
    echo -e "${CYAN}slowdns-dispatch.service:${NC}"
    if systemctl is-active --quiet "${DISPATCH_SERVICE}" 2>/dev/null; then
        echo -e "  Status : ${GREEN}active (running)${NC}"
    else
        echo -e "  Status : ${RED}inactive${NC}"
    fi
    echo -e "  Listen : ${YELLOW}${SLOWDNS_DISPATCH_LISTEN:-belum diatur}${NC}"
    echo -e "  SSH    : ${YELLOW}${SLOWDNS_SSH_TARGET:-belum diatur}${NC}"
    echo -e "  VMess  : ${YELLOW}${SLOWDNS_VMESS_TARGET:-belum diatur}${NC}"
    echo -e "  VLESS  : ${YELLOW}${SLOWDNS_VLESS_TARGET:-belum diatur}${NC}"
    echo -e "  Trojan : ${YELLOW}${SLOWDNS_TROJAN_TARGET:-belum diatur}${NC}"
    pause
}

kontrol_slowdns() {
    while true; do
        clear
        garis
        echo -e "${YELLOW}   KONTROL slowdns.service${NC}"
        garis
        if systemctl is-active --quiet "${SERVICE}" 2>/dev/null; then
            echo -e "  Status : ${GREEN}active${NC}"
        else
            echo -e "  Status : ${RED}inactive${NC}"
        fi
        garis
        echo "  1. Start slowdns"
        echo "  2. Stop slowdns"
        echo "  3. Restart slowdns"
        echo "  0. Kembali"
        read -p "Pilih (0-3): " p || return
        case $p in
            1) echo -n "Yakin memulai slowdns? (y/N): "
               read -r konfirm
               if [[ ! "$konfirm" =~ ^[Yy]$ ]]; then
                   echo -e "${YELLOW}Dibatalkan.${NC}"
                   pause
                   continue
               fi
               sudo systemctl start "${SERVICE}" && echo -e "${GREEN}slowdns started.${NC}" || echo -e "${RED}Gagal start.${NC}"
               pause
               ;;
            2) echo -n "Yakin menghentikan slowdns? (y/N): "
               read -r konfirm
               if [[ ! "$konfirm" =~ ^[Yy]$ ]]; then
                   echo -e "${YELLOW}Dibatalkan.${NC}"
                   pause
                   continue
               fi
               sudo systemctl stop "${SERVICE}" && echo -e "${YELLOW}slowdns stopped.${NC}" || echo -e "${RED}Gagal stop.${NC}"
               pause
               ;;
            3) echo -n "Yakin merestart slowdns? (y/N): "
               read -r konfirm
               if [[ ! "$konfirm" =~ ^[Yy]$ ]]; then
                   echo -e "${YELLOW}Dibatalkan.${NC}"
                   pause
                   continue
               fi
               sudo systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart.${NC}"
               pause
               ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

kontrol_dispatch() {
    while true; do
        clear
        garis
        echo -e "${YELLOW}   KONTROL slowdns-dispatch.service${NC}"
        garis
        if systemctl is-active --quiet "${DISPATCH_SERVICE}" 2>/dev/null; then
            echo -e "  Status : ${GREEN}active${NC}"
        else
            echo -e "  Status : ${RED}inactive${NC}"
        fi
        garis
        echo "  1. Start dispatcher"
        echo "  2. Stop dispatcher"
        echo "  3. Restart dispatcher"
        echo "  0. Kembali"
        read -p "Pilih (0-3): " p || return
        case $p in
            1)
                CURRENT=$(grep '^SLOWDNS_UPSTREAM_ADDR=' "${ENV_FILE}" | cut -d= -f2-)
                NEW="$SLOWDNS_DISPATCH_LISTEN"
                if [ "$CURRENT" = "$NEW" ]; then
                    echo -e "${CYAN}Sedang menggunakan dispatcher.${NC}"
                else
                    echo -n "Yakin mengaktifkan dispatcher? (y/N): "
                    read -r konfirm
                    if [[ ! "$konfirm" =~ ^[Yy]$ ]]; then
                        echo -e "${YELLOW}Dibatalkan.${NC}"
                        pause
                        continue
                    fi
                    sudo sed -i "s|^SLOWDNS_UPSTREAM_ADDR=.*|SLOWDNS_UPSTREAM_ADDR=${NEW}|" "${ENV_FILE}"
                    muat_env
                    echo -e "${CYAN}Otomatis: SLOWDNS_UPSTREAM_ADDR diatur ke ${NEW} (dispatcher)${NC}"
                fi
                sudo systemctl restart "${DISPATCH_SERVICE}" && echo -e "${GREEN}slowdns-dispatch restarted.${NC}" || echo -e "${RED}Gagal restart dispatcher.${NC}"
                sudo systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart slowdns.${NC}"
                pause
                ;;
            2)
                CURRENT=$(grep '^SLOWDNS_UPSTREAM_ADDR=' "${ENV_FILE}" | cut -d= -f2-)
                NEW="$SLOWDNS_SSH_TARGET"
                if [ "$CURRENT" = "$NEW" ]; then
                    echo -e "${CYAN}Sedang menggunakan SSH langsung.${NC}"
                else
                    echo -n "Yakin menonaktifkan dispatcher? (y/N): "
                    read -r konfirm
                    if [[ ! "$konfirm" =~ ^[Yy]$ ]]; then
                        echo -e "${YELLOW}Dibatalkan.${NC}"
                        pause
                        continue
                    fi
                    sudo sed -i "s|^SLOWDNS_UPSTREAM_ADDR=.*|SLOWDNS_UPSTREAM_ADDR=${NEW}|" "${ENV_FILE}"
                    muat_env
                    echo -e "${CYAN}Otomatis: SLOWDNS_UPSTREAM_ADDR diatur ke ${NEW} (SSH langsung)${NC}"
                fi
                sudo systemctl stop "${DISPATCH_SERVICE}" && echo -e "${YELLOW}slowdns-dispatch stopped.${NC}" || echo -e "${RED}Gagal stop dispatcher.${NC}"
                sudo systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart slowdns.${NC}"
                pause
                ;;
            3)
                CURRENT=$(grep '^SLOWDNS_UPSTREAM_ADDR=' "${ENV_FILE}" | cut -d= -f2-)
                if [ "$CURRENT" = "$SLOWDNS_SSH_TARGET" ]; then
                    echo -n "Yakin mengaktifkan dispatcher dan restart slowdns? (y/N): "
                    read -r konfirm
                    if [[ ! "$konfirm" =~ ^[Yy]$ ]]; then
                        echo -e "${YELLOW}Dibatalkan.${NC}"
                        pause
                        continue
                    fi
                    sudo sed -i "s|^SLOWDNS_UPSTREAM_ADDR=.*|SLOWDNS_UPSTREAM_ADDR=${SLOWDNS_DISPATCH_LISTEN}|" "${ENV_FILE}"
                    muat_env
                    echo -e "${CYAN}Otomatis: SLOWDNS_UPSTREAM_ADDR diatur ke ${SLOWDNS_DISPATCH_LISTEN} (dispatcher)${NC}"
                    sudo systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart slowdns.${NC}"
                fi
                echo -n "Yakin restart dispatcher? (y/N): "
                read -r konfirm
                if [[ ! "$konfirm" =~ ^[Yy]$ ]]; then
                    echo -e "${YELLOW}Dibatalkan.${NC}"
                    pause
                    continue
                fi
                sudo systemctl restart "${DISPATCH_SERVICE}" && echo -e "${GREEN}slowdns-dispatch restarted.${NC}" || echo -e "${RED}Gagal restart dispatcher.${NC}"
                pause
                ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

edit_konfigurasi() {
    muat_env
    while true; do
        clear
        garis
        echo -e "${YELLOW}   EDIT KONFIGURASI slowdns.env${NC}"
        garis
        echo -e "${CYAN}-- Variabel Bawaan --${NC}"
        echo " 1. SlowDNS Domain (SLOWDNS_DOMAIN)"
        echo " 2. Upstream SSH (SLOWDNS_UPSTREAM_ADDR)"
        echo " 3. Record Type (SLOWDNS_EXTRA_ARGS)"
        echo " 4. Listener IP (SLOWDNS_UDP_ADDR)"
        echo " 5. Direct IP (SLOWDNS_DIRECT_IPV4)"
        echo " 6. Direct Interface (SLOWDNS_DIRECT_INTERFACE)"
        echo " 7. Direct Bindings (SLOWDNS_DIRECT_BINDINGS)"
        echo ""
        echo -e "${CYAN}-- Variabel Tambahan (Dispatcher) --${NC}"

        echo " 8. Dispatcher Listen (SLOWDNS_DISPATCH_LISTEN)"
        echo " 9. SSH Target (SLOWDNS_SSH_TARGET)"
        echo "10. VMess Target (SLOWDNS_VMESS_TARGET)"
        echo "11. VLESS Target (SLOWDNS_VLESS_TARGET)"
        echo "12. Trojan Target (SLOWDNS_TROJAN_TARGET)"
        echo -e "${CYAN} 0. Kembali${NC}"
        read -p "Pilih (0-12): " p || return
        case $p in
            1) edit_var "SLOWDNS_DOMAIN" "SlowDNS Domain" "${SLOWDNS_DOMAIN:-}" "Domain SlowDNS yang diakses klien. Contoh: ns4.kkkumanami.my.id" ;;
            2) edit_var "SLOWDNS_UPSTREAM_ADDR" "Upstream SSH" "${SLOWDNS_UPSTREAM_ADDR:-127.0.0.1:22}" "Target upstream yang dialihkan SlowDNS. Format HOST:PORT. Contoh: 127.0.0.1:22 (SSH) atau 127.0.0.1:10001 (VMess)" ;;
            3) pilih_record_type ;;
            4) edit_var "SLOWDNS_UDP_ADDR" "Listener IP" "${SLOWDNS_UDP_ADDR:-}" "Alamat listen SlowDNS UDP. Format IP:PORT. Contoh: 172.31.40.204:53" ;;
            5) edit_var "SLOWDNS_DIRECT_IPV4" "Direct IP (NOTRACK)" "${SLOWDNS_DIRECT_IPV4:-}" "IP VPS untuk aturan NOTRACK iptables. Jangan isi 127.0.0.1. Contoh: 172.31.40.204" ;;
            6) edit_var "SLOWDNS_DIRECT_INTERFACE" "Direct Interface (NOTRACK)" "${SLOWDNS_DIRECT_INTERFACE:-}" "Nama interface jaringan VPS. Contoh: ens5, eth0, ens3" ;;
            7) edit_var "SLOWDNS_DIRECT_BINDINGS" "Direct Bindings (NOTRACK)" "${SLOWDNS_DIRECT_BINDINGS:-}" "IP tambahan untuk NOTRACK. Format: IP,interface. Kosongkan jika tidak perlu" ;;

            8) edit_var "SLOWDNS_DISPATCH_LISTEN" "Dispatcher Listen" "${SLOWDNS_DISPATCH_LISTEN:-127.0.0.1:20022}" "Alamat listen dispatcher. Format HOST:PORT. Contoh: 127.0.0.1:20022" ;;
            9) edit_var "SLOWDNS_SSH_TARGET" "SSH Target" "${SLOWDNS_SSH_TARGET:-127.0.0.1:22}" "Target SSH untuk dispatcher. Format HOST:PORT. Contoh: 127.0.0.1:22" ;;
            10) edit_var "SLOWDNS_VMESS_TARGET" "VMess Target" "${SLOWDNS_VMESS_TARGET:-127.0.0.1:10001}" "Target VMess untuk dispatcher. Format HOST:PORT. Contoh: 127.0.0.1:10001" ;;
            11) edit_var "SLOWDNS_VLESS_TARGET" "VLESS Target" "${SLOWDNS_VLESS_TARGET:-127.0.0.1:10002}" "Target VLESS untuk dispatcher. Format HOST:PORT. Contoh: 127.0.0.1:10002" ;;
            12) edit_var "SLOWDNS_TROJAN_TARGET" "Trojan Target" "${SLOWDNS_TROJAN_TARGET:-127.0.0.1:10003}" "Target Trojan untuk dispatcher. Format HOST:PORT. Contoh: 127.0.0.1:10003" ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

validasi_host_port() {
    local val="$1"
    local host="${val%:*}"
    local port="${val##*:}"
    if [ "$host" = "$val" ] || [ -z "$host" ] || [ -z "$port" ]; then
        return 1
    fi
    if ! [[ "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
        return 1
    fi
    return 0
}

validasi_ipv4() {
    local ip="$1"
    local IFS='.'
    read -r a b c d <<< "$ip"
    if [ -z "$a" ] || [ -z "$b" ] || [ -z "$c" ] || [ -z "$d" ]; then
        return 1
    fi
    for octet in "$a" "$b" "$c" "$d"; do
        if ! [[ "$octet" =~ ^[0-9]+$ ]] || [ "$octet" -lt 0 ] || [ "$octet" -gt 255 ]; then
            return 1
        fi
    done
    return 0
}

validasi_interface() {
    local iface="$1"
    [ -d "/sys/class/net/$iface" ] && return 0 || return 1
}

validasi_domain() {
    local dom="$1"
    [[ "$dom" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ ]] && return 0 || return 1
}

edit_var() {
    local key="$1" label="$2" cur="$3" desc="$4"
    local allow_zero="${5:-}"
    local preset="${6:-}"
    local baru
    echo ""
    echo -e "${label} saat ini: ${YELLOW}${cur}${NC}"
    if [ -n "${desc}" ]; then
        echo -e "${CYAN}Fungsi: ${desc}${NC}"
    fi
    if [ -n "${preset}" ]; then
        baru="${preset}"
    else
        if [ "${allow_zero}" = "1" ]; then
            read -p "${label} baru (Enter = biarkan, 0 = nilai nol, x = batal): " baru
        else
            read -p "${label} baru (Enter = biarkan, 0 = batal): " baru
        fi
        baru="$(echo "${baru}" | xargs)"
        [ "${baru}" = "0" ] && [ "${allow_zero}" != "1" ] && { pause; return; }
        [ -z "${baru}" ] && { pause; return; }
    fi

    # Validasi nilai baru sesuai variabel
    case "$key" in
        SLOWDNS_UPSTREAM_ADDR|SLOWDNS_DISPATCH_LISTEN|SLOWDNS_SSH_TARGET|SLOWDNS_VMESS_TARGET|SLOWDNS_VLESS_TARGET|SLOWDNS_TROJAN_TARGET)
            if ! validasi_host_port "$baru"; then
                echo -e "${RED}Nilai tidak valid: $baru (format HOST:PORT, port 1-65535)${NC}"
                pause
                return
            fi
            ;;
        SLOWDNS_UDP_ADDR)
            if ! validasi_host_port "$baru"; then
                echo -e "${RED}Nilai tidak valid: $baru (format IP:PORT)${NC}"
                pause
                return
            fi
            local host="${baru%:*}"
            if ! validasi_ipv4 "$host"; then
                echo -e "${RED}IP tidak valid: $host${NC}"
                pause
                return
            fi
            ;;
        SLOWDNS_DIRECT_IPV4)
            if ! validasi_ipv4 "$baru"; then
                echo -e "${RED}IPv4 tidak valid: $baru${NC}"
                pause
                return
            fi
            if [ "$baru" = "127.0.0.1" ] || [ "$baru" = "0.0.0.0" ]; then
                echo -e "${RED}IP tidak boleh 127.0.0.1 atau 0.0.0.0${NC}"
                pause
                return
            fi
            ;;
        SLOWDNS_DIRECT_INTERFACE)
            if ! validasi_interface "$baru"; then
                echo -e "${RED}Interface tidak ada: $baru${NC}"
                pause
                return
            fi
            ;;
        SLOWDNS_DIRECT_BINDINGS)
            if [ -n "$baru" ]; then
                local IFS=','
                for pair in $baru; do
                    local ip="${pair%,*}"
                    local ifc="${pair#*,}"
                    if [ "$ip" = "$pair" ] || [ "$ifc" = "$pair" ]; then
                        echo -e "${RED}Format tidak valid: $pair (harus IP,interface)${NC}"
                        pause
                        return
                    fi
                    if ! validasi_ipv4 "$ip"; then
                        echo -e "${RED}IP tidak valid: $ip${NC}"
                        pause
                        return
                    fi
                    if ! validasi_interface "$ifc"; then
                        echo -e "${RED}Interface tidak ada: $ifc${NC}"
                        pause
                        return
                    fi
                done
            fi
            ;;
        SLOWDNS_DOMAIN)
            if ! validasi_domain "$baru"; then
                echo -e "${RED}Domain tidak valid: $baru${NC}"
                pause
                return
            fi
            ;;
    esac

    if grep -q "^${key}=" "${ENV_FILE}" 2>/dev/null; then
        sudo sed -i "s|^${key}=.*|${key}=${baru}|" "${ENV_FILE}"
    else
        echo "${key}=${baru}" | sudo tee -a "${ENV_FILE}" > /dev/null
    fi
    muat_env
    echo -e "${GREEN}${label} tersimpan: ${baru}${NC}"
    if [ "${key}" = "SLOWDNS_DISPATCH_LISTEN" ] || [ "${key}" = "SLOWDNS_SSH_TARGET" ] || [ "${key}" = "SLOWDNS_VMESS_TARGET" ] || [ "${key}" = "SLOWDNS_VLESS_TARGET" ] || [ "${key}" = "SLOWDNS_TROJAN_TARGET" ]; then
        echo -n "Restart slowdns-dispatch sekarang? (y/N): "
        read -r rst
        rst="$(echo "${rst}" | xargs)"
        if [[ ! "${rst}" =~ ^[Yy]$ ]]; then
            echo -e "${YELLOW}Dibatalkan.${NC}"
            pause
            return
        fi
        sudo systemctl restart "${DISPATCH_SERVICE}" && echo -e "${GREEN}slowdns-dispatch restarted.${NC}" || echo -e "${RED}Gagal restart dispatcher.${NC}"
    else
        echo -n "Restart slowdns sekarang? (y/N): "
        read -r rst
        rst="$(echo "${rst}" | xargs)"
        if [[ ! "${rst}" =~ ^[Yy]$ ]]; then
            echo -e "${YELLOW}Dibatalkan.${NC}"
            pause
            return
        fi
        sudo systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart.${NC}"
    fi
    pause
}

pilih_record_type() {
    muat_env
    while true; do
        clear
        echo -e "${YELLOW}   PILIH RECORD TYPE${NC}"
        garis
        echo ""
        echo -e "${CYAN}Fungsi: Menentukan tipe record DNS yang digunakan SlowDNS untuk komunikasi${NC}"
        echo ""
        echo "  1. auto   (coba otomatis tipe yang dapat terhubung)"
        echo "  2. TXT    (record TXT DNS)"
        echo "  3. NULL   (record NULL DNS)"
        echo "  4. ST     (record ST DNS)"
        echo "  5. FT     (record FT DNS)"
        echo "  6. RX     (record RX DNS)"
        echo "  7. VX     (record VX DNS)"
        echo "  0. Kembali"
        read -p "Pilih (0-7): " p || return
        case $p in
            1) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:-}" "Tipe record DNS untuk komunikasi SlowDNS" "" "-record-type auto" ;;
            2) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:-}" "Tipe record DNS untuk komunikasi SlowDNS" "" "-record-type TXT" ;;
            3) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:-}" "Tipe record DNS untuk komunikasi SlowDNS" "" "-record-type NULL" ;;
            4) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:-}" "Tipe record DNS untuk komunikasi SlowDNS" "" "-record-type ST" ;;
            5) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:-}" "Tipe record DNS untuk komunikasi SlowDNS" "" "-record-type FT" ;;
            6) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:-}" "Tipe record DNS untuk komunikasi SlowDNS" "" "-record-type RX" ;;
            7) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:-}" "Tipe record DNS untuk komunikasi SlowDNS" "" "-record-type VX" ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

lihat_public_key() {
    clear
    garis
    echo -e "${YELLOW}   PUBLIC KEY SLOWDNS${NC}"
    garis
    if [ -f "${SERVER_PUB}" ]; then
        cat "${SERVER_PUB}"
        echo ""
        echo -e "${CYAN}Salin public key di atas untuk dikonfigurasi di HTTP Custom.${NC}"
    else
        echo -e "${RED}server.pub tidak ditemukan.${NC}"
    fi
    pause
}

regenerate_public_key() {
    clear
    garis
    echo -e "${YELLOW}   REGENERATE PUBLIC KEY SLOWDNS${NC}"
    garis
    echo ""
    echo -e "${RED}Peringatan: Klien lama akan terputus dan harus memasukkan public key baru ke HTTP Custom.${NC}"
    echo ""
    read -p "Lanjutkan regenerate? (y/N): " konfirm
    konfirm="$(echo "${konfirm}" | xargs)"
    [[ ! "${konfirm}" =~ ^[Yy]$ ]] && { echo "Dibatalkan."; pause; return; }
    echo ""
    echo -e "${CYAN}Menghasilkan kunci baru...${NC}"
    "${BASE_DIR}/slowdns" -gen-key -privkey-file "${BASE_DIR}/server.key" -pubkey-file "${BASE_DIR}/server.pub" >/dev/null 2>&1
    RC=$?
    if [ "${RC}" -ne 0 ] || [ ! -s "${BASE_DIR}/server.pub" ]; then
        echo -e "${RED}Gagal generate public key.${NC}"
        pause
        return
    fi
    chmod 0600 "${BASE_DIR}/server.key" 2>/dev/null || true
    chmod 0644 "${BASE_DIR}/server.pub" 2>/dev/null || true
    echo -e "${GREEN}Public key baru berhasil dibuat.${NC}"
    echo ""
    echo "Public Key baru:"
    cat "${BASE_DIR}/server.pub"
    echo ""
    echo -e "${CYAN}Restart slowdns.service agar kunci baru diterapkan...${NC}"
    sudo systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart slowdns.${NC}"
    pause
}

lihat_log() {
    while true; do
        clear
        garis
        echo -e "${YELLOW}   LIHAT LOG${NC}"
        garis
        echo "  1. Log slowdns.service (journalctl)"
        echo "  2. Log slowdns-dispatch.service (journalctl)"
        echo "  3. Log file dispatcher (slowdns_dispatch.jsonl)"
        echo "  0. Kembali"
        read -p "Pilih (0-3): " p || return
        case $p in
            1) journalctl -u "${SERVICE}" -n 50 --no-pager 2>/dev/null; pause ;;
            2) journalctl -u "${DISPATCH_SERVICE}" -n 50 --no-pager 2>/dev/null; pause ;;
            3)
                if [ -f "${LOG_DISPATCH}" ]; then
                    ukuran=$(du -h "${LOG_DISPATCH}" 2>/dev/null | awk '{print $1}')
                    echo -e "${CYAN}Ukuran : ${ukuran}${NC}"
                    echo "---"
                    cat "${LOG_DISPATCH}" 2>/dev/null || echo -e "${RED}Gagal membaca log.${NC}"
                else
                    echo -e "${RED}File log dispatcher tidak ditemukan.${NC}"
                fi
                pause
                ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

info_notrack() {
    clear
    garis
    echo -e "${YELLOW}   INFO NOTRACK (SlowDNS)${NC}"
    garis
    echo ""
    echo -e "${CYAN}Apa itu NOTRACK?${NC}"
    echo "NOTRACK adalah aturan iptables di tabel 'raw'"
    echo "yang memberitahu kernel: jangan catat koneksi"
    echo "SlowDNS (UDP 53) ke dalam connection tracking."
    echo ""
    echo -e "${CYAN}Mengapa dibutuhkan?${NC}"
    echo "- Setiap paket DNS yang masuk/keluar biasanya"
    echo "  membuat entri conntrack. Banyak klien SlowDNS"
    echo "  bisa membuat tabel conntrack penuh dan"
    echo "  koneksi menjadi lambat atau putus (bengong)."
    echo "- Dengan NOTRACK, paket UDP 53 SlowDNS tidak"
    echo "  dicatat, beban kernel lebih ringan."
    echo ""
    echo -e "${CYAN}Variabel yang perlu diisi (menu 4 -> 5-7):${NC}"
    echo "- SLOWDNS_DIRECT_IPV4  : IP VPS (bukan 127.0.0.1)"
    echo "  contoh: 13.237.232.86 atau 172.31.40.204"
    echo "- SLOWDNS_DIRECT_INTERFACE : nama interface jaringan"
    echo "  contoh: ens5, eth0, ens3"
    echo "- SLOWDNS_DIRECT_BINDINGS : IP tambahan untuk NOTRACK"
    echo "  format: 'IP,interface IP2,interface2' (kosongkan jika tidak perlu)"
    echo ""
    echo -e "${CYAN}Cara kerja:${NC}"
    echo "Saat slowdns.service start, aturan iptables raw"
    echo "dipasang otomatis lewat ExecStartPre. Saat stop,"
    echo "aturan dihapus lewat ExecStopPost."
    echo ""
    echo -e "${CYAN}Peringatan:${NC}"
    echo "Jangan isi 127.0.0.1 atau 0.0.0.0 — NOTRACK"
    echo "butuh IP VPS yang sebenarnya (non-loopback)."
    pause
}

while true; do
    muat_env
    clear
    garis
    echo -e "${YELLOW}   MENU KONTROL SLOWDNS${NC}"
    garis
    if systemctl is-active --quiet "${SERVICE}" 2>/dev/null; then
        echo -e "  Status Service : ${GREEN}active${NC}"
    else
        echo -e "  Status Service : ${RED}inactive${NC}"
    fi
    if systemctl is-active --quiet "${DISPATCH_SERVICE}" 2>/dev/null; then
        echo -e "  Status Dispatch: ${GREEN}active${NC}"
    else
        echo -e "  Status Dispatch: ${RED}inactive${NC}"
    fi
    garis
    echo "  1. Status Layanan"
    echo "  2. Kontrol slowdns.service"
    echo "  3. Kontrol slowdns-dispatch.service"
    echo "  4. Konfigurasi (slowdns.env)"
    echo "  5. Lihat Public Key"
    echo "  6. Regenerate Public Key"
    echo "  7. Lihat Log"
    echo "  8. Info NOTRACK"
    echo -e "${CYAN} 0. Kembali${NC}"
    read -p "Pilih (0-8): " p || exit 0
    case $p in
        1) status_layanan ;;
        2) kontrol_slowdns ;;
        3) kontrol_dispatch ;;
        4) edit_konfigurasi ;;
        5) lihat_public_key ;;
        6) regenerate_public_key ;;
        7) lihat_log ;;
        8) info_notrack ;;
        0) exit 0 ;;
        *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
    esac
done