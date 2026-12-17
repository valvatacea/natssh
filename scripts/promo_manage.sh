#!/bin/bash
# ==============================================================================
# natssh — Promo Banner Manage (terpisah dari menu.sh, boleh di-include nanti)
# Format promo.conf: id_promo|nama_promo|user_target|banner_file|epoch_mulai|durasi_jam|interval_menit|enabled
# ==============================================================================

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.."
PROMO_CONF="${DIR}/config/promo.conf"
BANNERS_DIR="${DIR}/banners"
STATE_DIR="${DIR}/state/promo_lock"
DEFAULT_BANNER="${BANNERS_DIR}/default.txt"

# Warna (disesuaikan dengan menu.sh kalau di-include)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# ------------------------------------------------------------------------------
# Fungsi bantu
# ------------------------------------------------------------------------------

promo_ensure_files() {
    mkdir -p "${DIR}/config" "${BANNERS_DIR}" "${STATE_DIR}" "${DIR}/scripts" "${DIR}/logs"
    [ -f "${PROMO_CONF}" ] || touch "${PROMO_CONF}"
    [ -f "${DEFAULT_BANNER}" ] || echo "Banner default belum tersedia." > "${DEFAULT_BANNER}"
}

promo_generate_id() {
    # Cari id_promo tertinggi (promo_001, promo_002, ...), tambah 1
    local max=0
    if [ -f "${PROMO_CONF}" ]; then
        while IFS='|' read -r id _ _ _ _ _ _ _; do
            [ -z "$id" ] && continue
            # Ambil angka setelah "promo_"
            local num=$(echo "$id" | sed 's/promo_//')
            if [[ "$num" =~ ^[0-9]+$ ]] && [ "$num" -gt "$max" ]; then
                max=$num
            fi
        done < "${PROMO_CONF}"
    fi
    max=$((max + 1))
    printf "promo_%03d" "$max"
}

promo_validate_id() {
    local id="$1"
    [[ "$id" =~ ^promo_[0-9]+$ ]] || return 1
    return 0
}

promo_id_exists() {
    local id="$1"
    grep -q "^${id}|" "${PROMO_CONF}" 2>/dev/null
}

promo_line_count() {
    grep -c '.' "${PROMO_CONF}" 2>/dev/null || echo 0
}

promo_count_active() {
    grep -c '|1$' "${PROMO_CONF}" 2>/dev/null || echo 0
}

# ------------------------------------------------------------------------------
# CRUD
# ------------------------------------------------------------------------------

promo_list() {
    promo_ensure_files
    clear
    echo -e "${CYAN}=== DAFTAR PROMO ===${NC}"
    echo ""
    if [ ! -s "${PROMO_CONF}" ]; then
        echo -e "${YELLOW}Belum ada promo.${NC}"
        return 0
    fi
    printf "  %-10s %-20s %-25s %-25s %-15s %-10s %-12s %-8s\n" \
        "ID PROMO" "NAMA PROMO" "USER TARGET" "BANNER FILE" "INTERVAL" "DURASI" "ENABLED" "MULAI"
    echo "  ----------------------------------------------------------------------------------------------------------------"
    while IFS='|' read -r id nama user banner epoch durasi interval enabled; do
        [ -z "$id" ] && continue
        local start_str="-"
        [ -n "$epoch" ] && start_str=$(date -d "@${epoch}" "+%d/%m %H:%M" 2>/dev/null || echo "$epoch")
        local en_str="${GREEN}AKTIF${NC}"
        [ "$enabled" != "1" ] && en_str="${RED}MATI${NC}"
        printf "  %-10s %-20s %-25s %-25s %-15s %-10s %-12s %-8s\n" \
            "$id" "$nama" "$user" "$banner" "${interval:-0}" "${durasi:-0}" "$en_str" "$start_str"
    done < "${PROMO_CONF}"
    echo ""
    echo -e "  Total: $(promo_line_count)  |  Aktif: $(promo_count_active)"
}

promo_add() {
    promo_ensure_files
    clear
    echo -e "${CYAN}=== TAMBAH PROMO ===${NC}"
    echo ""

    local nama user banner epoch durasi interval enabled id

    read -p "Nama promo: " nama
    [ -z "$nama" ] && { echo -e "${RED}Nama wajib diisi.${NC}"; return 1; }

    read -p "User target (pisah koma jika banyak): " user
    [ -z "$user" ] && { echo -e "${RED}User target wajib diisi.${NC}"; return 1; }

    # List banner tersedia
    echo ""
    echo -e "${CYAN}Banner tersedia di ${BANNERS_DIR}:${NC}"
    local i=1
    for f in "${BANNERS_DIR}"/*.txt; do
        [ -f "$f" ] && echo "  $i. $(basename "$f")" && i=$((i+1))
    done
    [ $i -eq 1 ] && echo -e "  ${YELLOW}(belum ada banner)${NC}"
    echo ""
    read -p "Nama file banner (contoh: promo_ramadan.txt): " banner
    [ -z "$banner" ] && { echo -e "${RED}Banner wajib diisi.${NC}"; return 1; }
    if [ ! -f "${BANNERS_DIR}/${banner}" ]; then
        echo -e "${RED}File banner '${banner}' tidak ditemukan di ${BANNERS_DIR}.${NC}"
        return 1
    fi

    read -p "Epoch mulai (Unix timestamp, kosong=sekarang): " epoch
    if [ -z "$epoch" ]; then
        epoch=$(date +%s)
    elif ! [[ "$epoch" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Epoch harus angka.${NC}"; return 1
    fi

    read -p "Durasi jam (0=tidak auto-mati): " durasi
    [ -z "$durasi" ] && durasi=0
    if ! [[ "$durasi" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Durasi harus angka.${NC}"; return 1
    fi

    read -p "Interval menit (0=lock sekali saja): " interval
    [ -z "$interval" ] && interval=0
    if ! [[ "$interval" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Interval harus angka.${NC}"; return 1
    fi

    id=$(promo_generate_id)
    echo ""
    echo -e "${CYAN}Ringkasan:${NC}"
    echo "  ID Promo   : $id (otomatis)"
    echo "  Nama       : $nama"
    echo "  User       : $user"
    echo "  Banner     : $banner"
    echo "  Mulai      : $(date -d "@${epoch}" "+%d/%m/%Y %H:%M" 2>/dev/null || echo "$epoch")"
    echo "  Durasi     : $durasi jam"
    echo "  Interval   : $interval menit"
    echo "  Enabled    : 1 (AKTIF)"
    echo ""
    read -p "Simpan? (y/N): " cfr
    [[ ! "$cfr" =~ ^[Yy]$ ]] && { echo -e "${YELLOW}Dibatalkan.${NC}"; return 0; }

    cp "${PROMO_CONF}" "${PROMO_CONF}.bak.$(date +%s)" 2>/dev/null
    echo "${id}|${nama}|${user}|${banner}|${epoch}|${durasi}|${interval}|1" >> "${PROMO_CONF}"
    echo -e "${GREEN}Promo '${id}' disimpan.${NC}"
}

promo_edit_toggle() {
    promo_ensure_files
    local id="$1"
    [ -z "$id" ] && { echo -e "${RED}ID promo wajib diisi.${NC}"; return 1; }
    promo_id_exists "$id" || { echo -e "${RED}ID '${id}' tidak ditemukan.${NC}"; return 1; }

    local line=$(grep "^${id}|" "${PROMO_CONF}")
    local enabled=$(echo "$line" | cut -d'|' -f8)
    local new_enabled
    if [ "$enabled" = "1" ]; then new_enabled=0; else new_enabled=1; fi

    cp "${PROMO_CONF}" "${PROMO_CONF}.bak.$(date +%s)"
    sed -i "s/^${id}|.*/${id}|$(echo "$line" | cut -d'|' -f2-7)|${new_enabled}/" "${PROMO_CONF}"
    echo -e "${GREEN}Promo '${id}' diubah enabled=${new_enabled}.${NC}"
}

promo_delete() {
    promo_ensure_files
    local id="$1"
    [ -z "$id" ] && { echo -e "${RED}ID promo wajib diisi.${NC}"; return 1; }
    promo_id_exists "$id" || { echo -e "${RED}ID '${id}' tidak ditemukan.${NC}"; return 1; }

    echo -e "${YELLOW}Peringatan: ini akan menghapus promo '${id}' permanen.${NC}"
    read -p "Lanjut? (y/N): " cfr
    [[ ! "$cfr" =~ ^[Yy]$ ]] && { echo -e "${YELLOW}Dibatalkan.${NC}"; return 0; }

    cp "${PROMO_CONF}" "${PROMO_CONF}.bak.$(date +%s)"
    sed -i "/^${id}|/d" "${PROMO_CONF}"
    # Hapus marker lock jika ada
    [ -f "${STATE_DIR}/${id}" ] && rm -f "${STATE_DIR}/${id}"
    echo -e "${GREEN}Promo '${id}' dihapus.${NC}"
}

promo_view() {
    promo_ensure_files
    local id="$1"
    [ -z "$id" ] && { echo -e "${RED}ID promo wajib diisi.${NC}"; return 1; }
    promo_id_exists "$id" || { echo -e "${RED}ID '${id}' tidak ditemukan.${NC}"; return 1; }

    local line=$(grep "^${id}|" "${PROMO_CONF}")
    IFS='|' read -r pid nama user banner epoch durasi interval enabled <<< "$line"

    clear
    echo -e "${CYAN}=== DETAIL PROMO ===${NC}"
    echo ""
    echo "  ID Promo   : $pid"
    echo "  Nama       : $nama"
    echo "  User       : $user"
    echo "  Jumlah user: $(echo "$user" | tr ',' '\n' | grep -c .)"
    echo "  Banner     : $banner"
    echo "  Mulai      : $(date -d "@${epoch}" "+%d/%m/%Y %H:%M" 2>/dev/null || echo "$epoch")"
    echo "  Durasi     : $durasi jam"
    echo "  Interval   : $interval menit (0=lock sekali)"
    echo "  Enabled    : $([ "$enabled" = "1" ] && echo -e "${GREEN}AKTIF${NC}" || echo -e "${RED}MATI${NC}")"
    echo ""
    echo -e "${CYAN}Marker lock:${NC}"
    if [ -f "${STATE_DIR}/${pid}" ]; then
        echo "  File: ${STATE_DIR}/${pid}"
        cat "${STATE_DIR}/${pid}"
    else
        echo "  (belum ada marker, belum pernah di-lock)"
    fi
    echo ""
}

# ------------------------------------------------------------------------------
# Menu standalone (ketika dijalankan langsung)
# ------------------------------------------------------------------------------

promo_menu() {
    while true; do
        clear
        echo -e "${CYAN}=== MANAJEMEN PROMO BANNER ===${NC}"
        echo ""
        echo "  1. Lihat daftar promo"
        echo "  2. Tambah promo"
        echo "  3. Aktifkan/Nonaktifkan promo"
        echo "  4. Hapus promo"
        echo "  5. Lihat detail promo"
        echo ""
        echo -e "${RED}  0. Kembali${NC}"
        echo ""
        read -p "Pilih (0-5): " p || return 0
        case $p in
            1) promo_list; read -p "Tekan Enter untuk kembali..." ;;
            2) promo_add; read -p "Tekan Enter untuk kembali..." ;;
            3)
                read -p "Masukkan ID promo: " id
                promo_edit_toggle "$id"
                read -p "Tekan Enter untuk kembali..."
                ;;
            4)
                read -p "Masukkan ID promo: " id
                promo_delete "$id"
                read -p "Tekan Enter untuk kembali..."
                ;;
            5)
                read -p "Masukkan ID promo: " id
                promo_view "$id"
                read -p "Tekan Enter untuk kembali..."
                ;;
            0) return 0 ;;
            *) echo -e "${RED}Pilihan tidak valid!${NC}"; sleep 1 ;;
        esac
    done
}

# ------------------------------------------------------------------------------
# Entry point
# ------------------------------------------------------------------------------

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    # Dijalankan langsung (standalone)
    promo_ensure_files
    promo_menu
else
    # Di-source (include) dari menu.sh atau skrip lain — fungsi tersedia, tidak jalan otomatis
    :
fi
