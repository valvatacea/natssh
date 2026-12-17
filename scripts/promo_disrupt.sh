#!/bin/bash
# ==============================================================================
# natssh — Promo Banner Disrupt (eksekusi via cron)
# Jalankan: * * * * * /root/natssh/scripts/promo_disrupt.sh >> /root/natssh/logs/promo.log 2>&1
# Format promo.conf: id_promo|nama_promo|user_target|banner_file|epoch_mulai|durasi_jam|interval_menit|enabled
# Marker: state/promo_lock/<id_promo> (format: unlock_epoch|last_unlock_time)
# ==============================================================================

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.."
PROMO_CONF="${DIR}/config/promo.conf"
ENV_FILE="${DIR}/config/.env"
BANNERS_DIR="${DIR}/banners"
DEFAULT_BANNER="${BANNERS_DIR}/default.txt"
STATE_DIR="${DIR}/state/promo_lock"
LOG_FILE="${DIR}/logs/promo.log"
ISSUE_NET="/etc/issue.net"

mkdir -p "${DIR}/config" "${BANNERS_DIR}" "${STATE_DIR}" "${DIR}/scripts" "${DIR}/logs"
[ -f "${PROMO_CONF}" ] || touch "${PROMO_CONF}"

# Baca SUSPEND_MINUTES dari config/.env
SUSPEND_MINUTES=15
if [ -f "${ENV_FILE}" ] && grep -q "^SUSPEND_MINUTES=" "${ENV_FILE}"; then
    SUSPEND_MINUTES=$(grep "^SUSPEND_MINUTES=" "${ENV_FILE}" | cut -d= -f2)
    SUSPEND_MINUTES=${SUSPEND_MINUTES:-15}
fi

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "${LOG_FILE}"
}

now=$(date +%s)
any_active=0

# Temp file untuk active lines yang akan di-sortir by epoch_mulai
TMP_ACTIVE=$(mktemp)
trap 'rm -f "${TMP_ACTIVE}"' EXIT

# Kumpulkan semua baris aktif (enabled=1) yang sudah waktunya
if [ -s "${PROMO_CONF}" ]; then
    while IFS='|' read -r id nama user banner epoch durasi interval enabled rest; do
        [ -z "$id" ] && continue
        [ "$enabled" != "1" ] && continue

        # Cek durasi_jam expired -> auto-disable
        if [ -n "${durasi}" ] && [ "${durasi}" -gt 0 ] 2>/dev/null; then
            expiry=$((epoch + durasi * 3600))
            if [ "${now}" -gt "${expiry}" ]; then
                sed -i "s/^${id}|.*/${id}|${nama}|${user}|${banner}|${epoch}|${durasi}|${interval}|0/" "${PROMO_CONF}"
                log "DISABLED ${id} (durasi_jam habis)"
                continue
            fi
        fi

        # Cek apakah sudah mulai
        if [ "${now}" -lt "${epoch}" ] 2>/dev/null; then
            continue
        fi

        any_active=1
        echo "${epoch}|${id}|${nama}|${user}|${banner}|${durasi}|${interval}" >> "${TMP_ACTIVE}"
    done < "${PROMO_CONF}"
fi

# Proses setiap promo aktif, diurutkan by epoch_mulai (terlama dulu)
if [ -s "${TMP_ACTIVE}" ]; then
    sort -t'|' -k1,1n "${TMP_ACTIVE}" | while IFS='|' read -r epoch id nama user banner durasi interval; do
        # Default interval = 0 (lock sekali)
        [ -z "${interval}" ] && interval=0

        MARKER_FILE="${STATE_DIR}/${id}"

        # Baca marker lock
        marker_exists=0
        marker_unlock_epoch=0
        marker_last_unlock=0
        if [ -f "${MARKER_FILE}" ]; then
            marker_exists=1
            IFS='|' read -r marker_unlock_epoch marker_last_unlock < "${MARKER_FILE}"
            [ -z "${marker_unlock_epoch}" ] && marker_unlock_epoch=0
            [ -z "${marker_last_unlock}" ] && marker_last_unlock=0
        fi

        # ===== UNLOCK PATH =====
        if [ "${marker_exists}" -eq 1 ] && [ "${now}" -ge "${marker_unlock_epoch}" ] 2>/dev/null; then
            # Kembalikan banner ke default
            if [ -f "${DEFAULT_BANNER}" ]; then
                cp "${DEFAULT_BANNER}" "${ISSUE_NET}"
            fi

            # Unlock semua user dalam id_promo
            IFS=',' read -ra USERS <<< "${user}"
            for u in "${USERS[@]}"; do
                [ -z "${u}" ] && continue
                usermod -U "${u}" 2>/dev/null
            done

            if [ "${interval}" -eq 0 ]; then
                # Lock hanya sekali -> hapus marker
                rm -f "${MARKER_FILE}"
                log "UNLOCKED ${id} (lock sekali, marker dihapus)"
            else
                # Simpan marker: unlock_epoch_masa_depan | last_unlock_time=now
                next_unlock=$((now + SUSPEND_MINUTES * 60))
                echo "${next_unlock}|${now}" > "${MARKER_FILE}"
                log "UNLOCKED ${id} (interval ${interval} menit, marker diupdate)"
            fi
            continue
        fi

        # ===== LOCK PATH =====
        # Cek apakah interval sudah terpenuhi sejak unlock terakhir
        interval_due=0
        if [ "${marker_exists}" -eq 0 ]; then
            interval_due=1
        else
            due_time=$((marker_last_unlock + interval * 60))
            if [ "${now}" -ge "${due_time}" ] 2>/dev/null; then
                interval_due=1
            fi
        fi

        if [ "${interval_due}" -eq 1 ]; then
            # Lock semua user dalam id_promo secara bersamaan
            IFS=',' read -ra USERS <<< "${user}"
            for u in "${USERS[@]}"; do
                [ -z "${u}" ] && continue
                usermod -L "${u}" 2>/dev/null
            done

            # Salin banner_file ke /etc/issue.net
            if [ -f "${BANNERS_DIR}/${banner}" ]; then
                cp "${BANNERS_DIR}/${banner}" "${ISSUE_NET}"
            fi

            # Putus semua sesi SSH aktif per user
            for u in "${USERS[@]}"; do
                [ -z "${u}" ] && continue
                pkill -u "${u}" sshd 2>/dev/null
            done

            # Simpan marker: unlock_epoch | last_unlock_time
            unlock_epoch=$((now + SUSPEND_MINUTES * 60))
            echo "${unlock_epoch}|${now}" > "${MARKER_FILE}"
            log "LOCKED ${id} (users: ${user})"
        fi
    done
fi

# ===== PASCA-LOOP =====
# Jika tidak ada promo aktif sama sekali dan default.txt ada, restore banner
if [ "${any_active}" -eq 0 ] && [ -f "${DEFAULT_BANNER}" ]; then
    cp "${DEFAULT_BANNER}" "${ISSUE_NET}"
    log "BANNER RESTORED (tidak ada promo aktif)"
fi

exit 0
