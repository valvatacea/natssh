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
    if [[ "$nama" == *"|"* ]]; then
        echo -e "${RED}Nama promo tidak boleh mengandung karakter '|'.${NC}"; return 1
    fi
    # Cek duplikat nama_promo atau id_promo
    if [ -f "${PROMO_CONF}" ]; then
        while IFS='|' read -r ex_id ex_nama _ _ _ _ _ _; do
            [ -z "$ex_id" ] && continue
            if [ "$ex_nama" = "$nama" ] || [ "$ex_id" = "$nama" ]; then
                echo -e "${RED}Nama promo '$nama' sudah ada (id: $ex_id).${NC}"; return 1
            fi
        done < "${PROMO_CONF}"
    fi

    # --- Pilih user target (pakai daftar akun dari menu.sh) ---
    local users=()
    while read u; do users+=("$u"); done < <(awk -F: '$3 > 1000 {print $1}' /etc/passwd | while read -r acc; do [ -d "/home/$acc" ] && echo "$acc"; done)
    if [ ${#users[@]} -eq 0 ]; then
        echo -e "${RED}Tidak ada akun SSH jualan.${NC}"; return 1
    fi
    echo -e "${YELLOW}--- DAFTAR AKUN SSH ---${NC}"
    local i u
    for i in "${!users[@]}"; do
        u=${users[$i]}
        echo -e "$((i+1)). ${CYAN}$u${NC}"
    done
    echo ""
    read -p "Pilih user (nomor/nama, pisah koma jika banyak, 0=batal): " pilih_user
    [ -z "$pilih_user" ] && { echo -e "${RED}User target wajib diisi.${NC}"; return 1; }
    [ "$pilih_user" == "0" ] && { echo -e "${YELLOW}Dibatalkan.${NC}"; return 0; }

    local result=""
    local item
    IFS=',' read -ra items <<< "$pilih_user"
    for item in "${items[@]}"; do
        item=$(echo "$item" | xargs)
        [ -z "$item" ] && continue

        # Terjemahkan nomor ke username
        if [[ "$item" =~ ^[0-9]+$ ]]; then
            if [ "$item" -ge 1 ] && [ "$item" -le ${#users[@]} ]; then
                item=${users[$((item-1))]}
            else
                echo -e "${RED}Gagal: nomor $item di luar daftar!${NC}"; return 1
            fi
        fi

        # Validasi user ada dalam daftar
        local found=0
        local u2
        for u2 in "${users[@]}"; do
            if [ "$u2" = "$item" ]; then
                found=1; break
            fi
        done
        if [ "$found" -eq 0 ]; then
            echo -e "${RED}Gagal: user '$item' tidak ditemukan dalam daftar!${NC}"; return 1
        fi

        # Cek duplikat dalam input
        if [ -n "$result" ]; then
            local existing_item
            IFS=',' read -ra existing_items <<< "$result"
            for existing_item in "${existing_items[@]}"; do
                existing_item=$(echo "$existing_item" | xargs)
                if [ "$existing_item" = "$item" ]; then
                    echo -e "${RED}Gagal: user '$item' sudah ditambahkan!${NC}"; return 1
                fi
            done
        fi

        if [ -z "$result" ]; then
            result="$item"
        else
            result="$result,$item"
        fi
    done
    user="$result"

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

banner_manage() {
    while true; do
        clear
        echo -e "${CYAN}=== MANAJEMEN BANNER ===${NC}"
        echo ""
        echo -e "${YELLOW}--- BANNER SAAT INI (/etc/issue.net) ---${NC}"
        cat /etc/issue.net 2>/dev/null || echo "(kosong)"
        echo ""
        echo -e "${CYAN}--- AKSI BANNER ---${NC}"
        echo "  1. Edit banner di editor (nano/vi)"
        echo "  2. Reset ke banner bawaan"
        echo "  3. Simpan banner saat ini ke slot"
        echo "  4. Daftar Banner Tersimpan (muat/hapus)"
        echo ""
        echo -e "${RED}  0. Kembali${NC}"
        echo ""
        read -p "Pilih (0-4): " b || return 0
        case $b in
            1)
                if command -v nano &>/dev/null; then
                    nano /etc/issue.net
                elif command -v vi &>/dev/null; then
                    vi /etc/issue.net
                else
                    echo -e "${RED}Tidak ada editor (nano/vi) terpasang!${NC}"
                fi
                read -p "Tekan Enter untuk kembali..." ;;
            2)
                maxlog=$(grep "^MAX_LOGIN=" "${DIR}/config/.env" 2>/dev/null | cut -d= -f2)
                if [ -z "$maxlog" ]; then
                    echo -e "${YELLOW}PERINGATAN: MAX_LOGIN tidak ditemukan di config/.env, menggunakan default 5.${NC}"
                    maxlog=5
                fi
                cat > /etc/issue.net <<BEOF
<br>
<center>
<p align="center">
<font color="cyan">╔════════════════════════╗</font><br>
<font color="yellow"><b>⚡ PREMIUM VPN SERVICE ⚡</b></font><br>
<font color="cyan">╠════════════════════════╣</font><br>
<font color="green">✅ KONEKSI BERHASIL</font><br>
<font color="orange">🌍 Server : Indonesia — Premium</font><br>
<font color="aqua">🚀 Speed : up 100 Mbps</font><br>
<font color="lime">📱 Maksimal ${maxlog} Perangkat/Akun</font><br>
<font color="orange">⚔ Auto-Kill AKTIF</font><br>
<font color="white">──────────────────</font><br>
<font color="red">⛔ Dilarang: Torrent · DDoS · Data Waster · Hack</font><br>
<font color="grey">🛡 Support : </font><font color="magenta"><a href="https://wa.me/6281223711096?text=Halo%2C%20saya%20ingin%20membeli%20layanan%20SSH%2FVPN.%20Bisa%20info%20paket%20dan%20harganya%3F" target="_blank" rel="noopener">+628****1096</a></font><br>
<font color="cyan">╚════════════════════════╝</font><br>
<font color="green"><b>═══ SELAMAT MENIKMATI ═══</b></font><br>
</p>
</center>
BEOF
                echo -e "${GREEN}Banner direset ke bawaan (limit ${maxlog} perangkat).${NC}"
                read -p "Tekan Enter untuk kembali..." ;;
            3)
                mkdir -p "${DIR}/banners"
                read -p "Nama slot (huruf/angka, 1-24): " nama
                if ! [[ "$nama" =~ ^[a-zA-Z0-9_-]{1,24}$ ]]; then
                    echo -e "${RED}Gagal: nama hanya huruf/angka/-/_ maks 24!${NC}"
                elif [ -f "${DIR}/banners/${nama}.txt" ]; then
                    read -p "Slot '${nama}' sudah ada — timpa? (y/N): " t
                    if [[ "$t" =~ ^[Yy]$ ]]; then
                        cp /etc/issue.net "${DIR}/banners/${nama}.txt"
                        echo -e "${GREEN}Banner tersimpan ke slot '${nama}'.${NC}"
                    else
                        echo -e "${YELLOW}Dibatalkan.${NC}"
                    fi
                else
                    cp /etc/issue.net "${DIR}/banners/${nama}.txt"
                    echo -e "${GREEN}Banner tersimpan ke slot '${nama}'.${NC}"
                fi
                read -p "Tekan Enter untuk kembali..." ;;
            4)
                local dir="${DIR}/banners"
                local files=()
                for f in "$dir"/*.txt; do [ -f "$f" ] && files+=("$f"); done
                if [ ${#files[@]} -eq 0 ]; then
                    echo -e "${RED}Belum ada slot tersimpan.${NC}"
                    read -p "Tekan Enter untuk kembali..."
                    continue
                fi
                while true; do
                    files=()
                    for f in "$dir"/*.txt; do [ -f "$f" ] && files+=("$f"); done
                    if [ ${#files[@]} -eq 0 ]; then
                        echo -e "${RED}Tidak ada slot tersimpan.${NC}"
                        break
                    fi
                    echo -e "${YELLOW}--- DAFTAR BANNER TERSIMPAN ---${NC}"
                    local i
                    for i in "${!files[@]}"; do
                        local nm=$(basename "${files[$i]}" .txt)
                        local tgl=$(stat -c '%y' "${files[$i]}" | cut -d. -f1)
                        echo -e "$((i+1)). ${CYAN}$nm${NC} ($tgl)"
                    done
                    read -p "Pilih slot nomor (0 = kembali): " p || return 0
                    [ -z "$p" ] || [ "$p" == "0" ] && break
                    if ! [[ "$p" =~ ^[0-9]+$ ]] || [ "$p" -lt 1 ] || [ "$p" -gt ${#files[@]} ]; then
                        echo -e "${RED}Gagal: nomor di luar daftar!${NC}"
                        continue
                    fi
                    local pilih="${files[$((p-1))]}"
                    local nm=$(basename "$pilih" .txt)
                    echo ""
                    echo -e "${CYAN}Slot: ${YELLOW}$nm${NC}"
                    echo -e "${YELLOW}--- ISI (8 baris awal) ---${NC}"
                    cat "$pilih" | head -8
                    echo ""
                    echo "  1. Muat (timpa banner aktif)"
                    echo "  2. Hapus slot ini"
                    echo "  0. Kembali ke daftar"
                    read -p "Aksi (0-2): " a || return 0
                    case $a in
                        1)
                            read -p "Yakin timpa banner aktif dengan '$nm'? (y/N): " y
                            if [[ "$y" =~ ^[Yy]$ ]]; then
                                cp "$pilih" /etc/issue.net
                                echo -e "${GREEN}Banner dimuat dari '$nm'.${NC}"
                                read -p "Tekan Enter untuk kembali..."
                            else
                                echo -e "${YELLOW}Dibatalkan.${NC}"
                                sleep 1
                            fi
                            ;;
                        2)
                            read -p "Yakin hapus slot '$nm'? (y/N): " y
                            if [[ "$y" =~ ^[Yy]$ ]]; then
                                rm -f "$pilih"
                                echo -e "${GREEN}Slot '$nm' dihapus.${NC}"
                                sleep 1
                            else
                                echo -e "${YELLOW}Dibatalkan.${NC}"
                                sleep 1
                            fi
                            ;;
                        0) break ;;
                        *) echo -e "${RED}Pilihan tidak valid!${NC}" ;;
                    esac
                done
                read -p "Tekan Enter untuk kembali..." ;;
            0) return 0 ;;
            *) echo -e "${RED}Pilihan tidak valid!${NC}"; sleep 1 ;;
        esac
    done
}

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
        echo "  6. Manajemen Banner"
        echo ""
        echo -e "${RED}  0. Kembali${NC}"
        echo ""
        read -p "Pilih (0-6): " p || return 0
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
            6) banner_manage ;;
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
