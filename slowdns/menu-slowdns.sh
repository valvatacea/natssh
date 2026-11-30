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

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${BASE_DIR}/slowdns.env"
SERVICE="slowdns.service"
DISPATCH_SERVICE="slowdns-dispatch.service"
SERVER_PUB="${BASE_DIR}/server.pub"
SERVER_KEY="${BASE_DIR}/server.key"
LOG_DISPATCH="${BASE_DIR}/logs/slowdns_dispatch.jsonl"

muat_env() {
    if [ -f "${ENV_FILE}" ]; then
        set -a
        . "${ENV_FILE}"
        set +a
    fi
}

muat_env

garis() { echo -e "${GREEN}======================================${NC}"; }
pause()  { echo ""; read -r -p "Tekan Enter untuk kembali..." _ || true; }

status_layanan() {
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
            1) systemctl start "${SERVICE}" && echo -e "${GREEN}slowdns started.${NC}" || echo -e "${RED}Gagal start.${NC}"; pause ;;
            2) systemctl stop "${SERVICE}" && echo -e "${YELLOW}slowdns stopped.${NC}" || echo -e "${RED}Gagal stop.${NC}"; pause ;;
            3) systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart.${NC}"; pause ;;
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
            1) systemctl start "${DISPATCH_SERVICE}" && echo -e "${GREEN}dispatcher started.${NC}" || echo -e "${RED}Gagal start.${NC}"; pause ;;
            2) systemctl stop "${DISPATCH_SERVICE}" && echo -e "${YELLOW}dispatcher stopped.${NC}" || echo -e "${RED}Gagal stop.${NC}"; pause ;;
            3) systemctl restart "${DISPATCH_SERVICE}" && echo -e "${GREEN}dispatcher restarted.${NC}" || echo -e "${RED}Gagal restart.${NC}"; pause ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

edit_konfigurasi() {
    while true; do
        clear
        garis
        echo -e "${YELLOW}   EDIT KONFIGURASI slowdns.env${NC}"
        garis
        echo "  1. Edit SlowDNS Domain (SLOWDNS_DOMAIN)"
        echo "  2. Edit Upstream SSH (SLOWDNS_UPSTREAM_ADDR)"
        echo "  3. Edit Record Type (SLOWDNS_EXTRA_ARGS)"
        echo "  4. Edit Listener IP (SLOWDNS_UDP_ADDR)"
        echo "  5. Edit Dispatcher Enable (SLOWDNS_DISPATCH_ENABLED)"
        echo "  6. Edit Dispatcher Listen (SLOWDNS_DISPATCH_LISTEN)"
        echo "  7. Edit Target SSH (SLOWDNS_SSH_TARGET)"
        echo "  8. Edit Target VMess (SLOWDNS_VMESS_TARGET)"
        echo "  9. Edit Target VLESS (SLOWDNS_VLESS_TARGET)"
        echo " 10. Edit Target Trojan (SLOWDNS_TROJAN_TARGET)"
        echo "  0. Kembali"
        read -p "Pilih (0-10): " p || return
        case $p in
            1) edit_var "SLOWDNS_DOMAIN" "SlowDNS Domain" "${SLOWDNS_DOMAIN:-}" ;;
            2) edit_var "SLOWDNS_UPSTREAM_ADDR" "Upstream SSH" "${SLOWDNS_UPSTREAM_ADDR:-127.0.0.1:22}" ;;
            3) edit_var "SLOWDNS_EXTRA_ARGS" "Record Type" "${SLOWDNS_EXTRA_ARGS:--record-type auto}" ;;
            4) edit_var "SLOWDNS_UDP_ADDR" "Listener IP" "${SLOWDNS_UDP_ADDR:-}" ;;
            5) edit_var "SLOWDNS_DISPATCH_ENABLED" "Dispatcher Enable" "${SLOWDNS_DISPATCH_ENABLED:-0}" ;;
            6) edit_var "SLOWDNS_DISPATCH_LISTEN" "Dispatcher Listen" "${SLOWDNS_DISPATCH_LISTEN:-127.0.0.1:20022}" ;;
            7) edit_var "SLOWDNS_SSH_TARGET" "SSH Target" "${SLOWDNS_SSH_TARGET:-127.0.0.1:22}" ;;
            8) edit_var "SLOWDNS_VMESS_TARGET" "VMess Target" "${SLOWDNS_VMESS_TARGET:-127.0.0.1:10001}" ;;
            9) edit_var "SLOWDNS_VLESS_TARGET" "VLESS Target" "${SLOWDNS_VLESS_TARGET:-127.0.0.1:10002}" ;;
            10) edit_var "SLOWDNS_TROJAN_TARGET" "Trojan Target" "${SLOWDNS_TROJAN_TARGET:-127.0.0.1:10003}" ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

edit_var() {
    local key="$1" label="$2" cur="$3"
    local baru
    echo ""
    echo -e "${label} saat ini: ${YELLOW}${cur}${NC}"
    read -p "${label} baru (Enter = biarkan, 0 = batal): " baru
    baru="$(echo "${baru}" | xargs)"
    [ "${baru}" = "0" ] && return
    [ -z "${baru}" ] && return

    if grep -q "^${key}=" "${ENV_FILE}" 2>/dev/null; then
        sudo sed -i "s|^${key}=.*|${key}=${baru}|" "${ENV_FILE}"
    else
        echo "${key}=${baru}" | sudo tee -a "${ENV_FILE}" > /dev/null
    fi
    muat_env
    echo -e "${GREEN}${label} tersimpan: ${baru}${NC}"
    if [ "${key}" = "SLOWDNS_UPSTREAM_ADDR" ] || [ "${key}" = "SLOWDNS_DISPATCH_ENABLED" ] || [ "${key}" = "SLOWDNS_DISPATCH_LISTEN" ]; then
        read -p "Restart service terkait sekarang? (y/N): " rst
        rst="$(echo "${rst}" | xargs)"
        if [[ "${rst}" =~ ^[Yy]$ ]]; then
            if [ "${key}" = "SLOWDNS_UPSTREAM_ADDR" ]; then
                systemctl restart "${SERVICE}" && echo -e "${GREEN}slowdns restarted.${NC}" || echo -e "${RED}Gagal restart.${NC}"
            else
                systemctl restart "${DISPATCH_SERVICE}" && echo -e "${GREEN}dispatcher restarted.${NC}" || echo -e "${RED}Gagal restart dispatcher.${NC}"
            fi
        fi
    fi
    pause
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

uninstall_reinstall() {
    while true; do
        clear
        garis
        echo -e "${YELLOW}   UNINSTALL / REINSTALL${NC}"
        garis
        echo "  1. Uninstall SlowDNS (install.sh uninstall)"
        echo "  2. Reinstall SlowDNS (install.sh install)"
        echo "  0. Kembali"
        read -p "Pilih (0-2): " p || return
        case $p in
            1)
                echo -e "${RED}Perhatian: ini akan menghapus service slowdns.${NC}"
                read -p "Lanjutkan uninstall? (y/N): " konf
                konf="$(echo "${konf}" | xargs)"
                if [[ "${konf}" =~ ^[Yy]$ ]]; then
                    cd "${BASE_DIR}" || exit 1
                    sudo bash install.sh uninstall
                    pause
                fi
                ;;
            2)
                echo -e "${RED}Perhatian: ini akan memasang ulang SlowDNS.${NC}"
                read -p "Lanjutkan reinstall? (y/N): " konf
                konf="$(echo "${konf}" | xargs)"
                if [[ "${konf}" =~ ^[Yy]$ ]]; then
                    cd "${BASE_DIR}" || exit 1
                    sudo bash install.sh install
                    pause
                fi
                ;;
            0) return ;;
            *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
        esac
    done
}

while true; do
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
    echo "  4. Edit Konfigurasi (slowdns.env)"
    echo "  5. Lihat Public Key"
    echo "  6. Lihat Log"
    echo "  7. Uninstall / Reinstall"
    echo "  0. Kembali"
    read -p "Pilih (0-7): " p || exit 0
    case $p in
        1) status_layanan ;;
        2) kontrol_slowdns ;;
        3) kontrol_dispatch ;;
        4) edit_konfigurasi ;;
        5) lihat_public_key ;;
        6) lihat_log ;;
        7) uninstall_reinstall ;;
        0) exit 0 ;;
        *) echo -e "${RED}Pilihan tidak valid.${NC}"; pause ;;
    esac
done
