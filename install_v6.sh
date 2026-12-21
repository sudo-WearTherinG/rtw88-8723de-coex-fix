#!/usr/bin/env bash
set -euo pipefail
export PATH="$PATH:/usr/sbin:/sbin"

KVER="$(uname -r)"
KFULL="$(echo "$KVER" | sed -E 's/[-+~].*$//')"
KMAJOR="$(echo "$KVER" | cut -d. -f1,2)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="/tmp/rtw88-coex-build"
RTW_DIR="${REPO_DIR}/drivers/net/wireless/realtek/rtw88"
PATCH_OUT="${SCRIPT_DIR}/rtw88-8723d-a2dp-coex-v6.patch"
UPDATES_DIR="/lib/modules/${KVER}/updates"
BUILD_DIR="/lib/modules/${KVER}/build"

ensure_source() {
    local url="https://kernel.googlesource.com/pub/scm/linux/kernel/git/stable/linux.git"
    if [[ ! -d "$REPO_DIR/.git" ]]; then
        echo "==> Downloading Linux rtw88 source for kernel ${KVER}..."
        if ! git clone --progress --depth 1 --branch "v${KFULL}" --filter=blob:none --sparse "$url" "$REPO_DIR" && \
           ! git clone --progress --depth 1 --branch "v${KMAJOR}" --filter=blob:none --sparse "$url" "$REPO_DIR"; then
            echo "ERROR: Could not fetch kernel source matching v${KFULL} or v${KMAJOR}; refusing master fallback." >&2
            exit 1
        fi
        git -C "$REPO_DIR" sparse-checkout set drivers/net/wireless/realtek/rtw88
    else
        local tag
        tag="$(git -C "$REPO_DIR" describe --tags --exact-match 2>/dev/null || true)"
        if [[ "$tag" != "v${KFULL}" ]] && [[ "$tag" != "v${KMAJOR}" ]]; then
            echo "==> Updating source tree to match running kernel ${KVER}..."
            git -C "$REPO_DIR" reset --hard HEAD -q
            if git -C "$REPO_DIR" fetch --depth 1 "$url" "refs/tags/v${KFULL}:refs/tags/v${KFULL}" 2>/dev/null; then
                git -C "$REPO_DIR" checkout -f "v${KFULL}" -q
            elif git -C "$REPO_DIR" fetch --depth 1 "$url" "refs/tags/v${KMAJOR}:refs/tags/v${KMAJOR}" 2>/dev/null; then
                git -C "$REPO_DIR" checkout -f "v${KMAJOR}" -q
            else
                echo "ERROR: Could not update ${REPO_DIR} to v${KFULL} or v${KMAJOR}." >&2
                exit 1
            fi
        fi
    fi
}

apply_patch() {
    ensure_source
    cd "$RTW_DIR"
    git reset --hard HEAD -q
    git clean -fd -q

    python3 - << 'PY'
with open("coex.c", "r") as f:
    src = f.read()

# 1. Lift 0x20 AMPDU aggregation clamp on RTL8723D
old_wl = """static void rtw_coex_limited_wl(struct rtw_dev *rtwdev)
{
\tstruct rtw_coex *coex = &rtwdev->coex;
\tstruct rtw_coex_dm *coex_dm = &coex->dm;
\tbool tx_limit = false;
\tbool tx_agg_ctrl = false;

\tif (!coex->under_5g && coex_dm->bt_status != COEX_BTSTATUS_NCON_IDLE) {
\t\ttx_limit = true;
\t\ttx_agg_ctrl = true;
\t}

\trtw_coex_limited_tx(rtwdev, tx_limit, tx_agg_ctrl);
}"""

new_wl = """static void rtw_coex_limited_wl(struct rtw_dev *rtwdev)
{
\tstruct rtw_coex *coex = &rtwdev->coex;
\tstruct rtw_coex_dm *coex_dm = &coex->dm;
\tbool tx_limit = false;
\tbool tx_agg_ctrl = false;

\tif (!coex->under_5g && coex_dm->bt_status != COEX_BTSTATUS_NCON_IDLE) {
\t\tif (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
\t\t\tif (coex_dm->bt_status == COEX_BTSTATUS_ACL_BUSY)
\t\t\t\ttx_limit = true;
\t\t} else {
\t\t\ttx_limit = true;
\t\t\ttx_agg_ctrl = true;
\t\t}
\t}

\trtw_coex_limited_tx(rtwdev, tx_limit, tx_agg_ctrl);
}"""

# 2. BT Idle (Disconnected NCON_IDLE or Connected-Paused CON_IDLE):
#    Give Wi-Fi full PTA authority (table 2: 0x66555555) + 100% airtime (tdma 0)
#    so BT sniff/keep-alive polls never preempt Wi-Fi downloads when audio is paused
old_idle = """\tif (efuse->share_ant) {
\t\t/* Shared-Ant */
\t\tif (!coex_stat->wl_gl_busy) {
\t\t\ttable_case = 10;
\t\t\ttdma_case = 3;
\t\t} else if (coex_dm->bt_status == COEX_BTSTATUS_NCON_IDLE) {
\t\t\ttable_case = 11;

\t\t\tif (coex_stat->lo_pri_rx + coex_stat->lo_pri_tx > 250)
\t\t\t\ttdma_case = 17;
\t\t\telse
\t\t\t\ttdma_case = 7;
\t\t} else {
\t\t\ttable_case = 12;
\t\t\ttdma_case = 7;
\t\t}
\t} else {"""

new_idle = """\tif (efuse->share_ant) {
\t\t/* Shared-Ant */
\t\tif (rtwdev->chip->id == RTW_CHIP_TYPE_8723D &&\n\t\t    !coex_stat->bt_hid_exist) {
\t\t\ttable_case = 2;
\t\t\ttdma_case = 0;
\t\t} else if (!coex_stat->wl_gl_busy) {
\t\t\ttable_case = 10;
\t\t\ttdma_case = 3;
\t\t} else if (coex_dm->bt_status == COEX_BTSTATUS_NCON_IDLE) {
\t\t\ttable_case = 11;

\t\t\tif (coex_stat->lo_pri_rx + coex_stat->lo_pri_tx > 250)
\t\t\t\ttdma_case = 17;
\t\t\telse
\t\t\t\ttdma_case = 7;
\t\t} else {
\t\t\ttable_case = 12;
\t\t\ttdma_case = 7;
\t\t}
\t} else {"""

# 3. Active A2DP Audio Streaming (local file or online stream):
#    - 48% Wi-Fi (case-3) + Table 14 when browsing/downloading (>60 pkts or wl_gl_busy)
#    - 32% Wi-Fi (case-4) + Table 12 when Wi-Fi is idle (protects lap-use BT audio)
old_a2dp = """\tif (efuse->share_ant) {
\t\t/* Shared-Ant */
\t\tif (coex_stat->wl_gl_busy && coex_stat->wl_noisy_level == 0)
\t\t\ttable_case = 12;
\t\telse
\t\t\ttable_case = 9;

\t\tif (coex_stat->wl_connecting || !coex_stat->wl_gl_busy)
\t\t\ttdma_case = 14;
\t\telse
\t\t\ttdma_case = 13;
\t} else {"""

new_a2dp = """\tif (efuse->share_ant) {
\t\t/* Shared-Ant */
\t\tif (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
\t\t\tbool wl_need_wifi = coex_stat->wl_gl_busy ||
\t\t\t\t\t    (rtwdev->stats.tx_cnt +
\t\t\t\t\t     rtwdev->stats.rx_cnt > 20);

\t\t\tif (wl_need_wifi && coex_stat->wl_noisy_level == 0)
\t\t\t\ttable_case = 14;
\t\t\telse
\t\t\t\ttable_case = 12;

\t\t\tif (coex_stat->wl_connecting) {
\t\t\t\ttdma_case = 14;
\t\t\t} else if (!wl_need_wifi) {
\t\t\t\tslot_type = 0;
\t\t\t\ttdma_case = 4;
\t\t\t} else {
\t\t\t\tslot_type = 0;
\t\t\t\ttdma_case = 3;
\t\t\t}
\t\t} else {
\t\t\tif (coex_stat->wl_gl_busy &&
\t\t\t    coex_stat->wl_noisy_level == 0)
\t\t\t\ttable_case = 12;
\t\t\telse
\t\t\t\ttable_case = 9;

\t\t\tif (coex_stat->wl_connecting || !coex_stat->wl_gl_busy)
\t\t\t\ttdma_case = 14;
\t\t\telse
\t\t\t\ttdma_case = 13;
\t\t}
\t} else {"""

old_inq = """\t\t} else if (coex_stat->wl_gl_busy) {
\t\t\trtw_dbg(rtwdev, RTW_DBG_COEX,
\t\t\t\t"[BTCoex], bt inq/page + wifi busy\\n");
\t\t\tif (coex_stat->bt_profile_num == 0) {"""

new_inq = """\t\t} else if (coex_stat->wl_gl_busy) {
\t\t\trtw_dbg(rtwdev, RTW_DBG_COEX,
\t\t\t\t"[BTCoex], bt inq/page + wifi busy\\n");
\t\t\tif (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
\t\t\t\ttable_case = 14;
\t\t\t\ttdma_case = 1;
\t\t\t} else if (coex_stat->bt_profile_num == 0) {"""

assert old_inq in src, "rtw_coex_action_bt_inquiry not found"
src = src.replace(old_inq, new_inq, 1)

assert old_wl in src, "rtw_coex_limited_wl not found"
assert old_idle in src, "rtw_coex_action_bt_idle not found"
assert old_a2dp in src, "rtw_coex_action_bt_a2dp not found"
src = (src.replace(old_wl, new_wl, 1)
          .replace(old_idle, new_idle, 1)
          .replace(old_a2dp, new_a2dp, 1))
with open("coex.c", "w") as f:
    f.write(src)
PY

    git diff > "$PATCH_OUT"
    echo "==> Patch exported to: $PATCH_OUT"
}

detect_rtw_driver() {
    # 1. Check currently loaded rtw88 driver module first
    local loaded
    loaded="$(lsmod | awk '/^rtw88_(8723d[esu]|8821c[esu]|8822[bc][esu])/ {print $1; exit}')"
    if [[ -n "$loaded" ]]; then
        echo "$loaded"
        return
    fi
    # 2. Check PCIe bus (RTL8723DE: 10ec:d723)
    if command -v lspci >/dev/null 2>&1 && lspci -nn | grep -qiE '10ec:(d723|b723)'; then
        echo "rtw88_8723de"
        return
    fi
    # 3. Check USB bus (RTL8723DU: 0bda:d723 / 0bda:b723)
    if command -v lsusb >/dev/null 2>&1 && lsusb | grep -qiE '0bda:(d723|b723)'; then
        echo "rtw88_8723du"
        return
    fi
    # 4. Check SDIO bus (RTL8723DS)
    if grep -qiE '0x024c:0xd723|0x024c:0xb723' /sys/bus/sdio/devices/*/modalias 2>/dev/null; then
        echo "rtw88_8723ds"
        return
    fi
    echo "rtw88_8723de"
}

reload_modules() {
    local target_drv
    target_drv="$(detect_rtw_driver)"
    echo "==> Detected Realtek Wi-Fi driver: ${target_drv}"
    echo "==> Reloading rtw88 modules..."
    sudo modprobe -r rtw88_8723de rtw88_8723du rtw88_8723ds rtw88_8723d rtw88_8723x rtw88_pci rtw88_usb rtw88_sdio rtw88_core 2>/dev/null || true
    sudo modprobe "$target_drv"
}

do_verify() {
    echo "==> Checking rtw88_core v6 status for kernel ${KVER}..."
    local mod_path installed_src loaded_src
    mod_path="$(modinfo -F filename rtw88_core 2>/dev/null || echo 'not found')"
    installed_src="$(modinfo -F srcversion rtw88_core 2>/dev/null || echo 'unknown')"
    loaded_src="$(cat /sys/module/rtw88_core/srcversion 2>/dev/null || echo 'not loaded')"

    local taint rc=0 c_ok="" c_warn="" c_rst=""
    if [[ -t 1 ]]; then
        c_ok='\033[1;32m'
        c_warn='\033[1;33m'
        c_rst='\033[0m'
    fi
    taint="$(cat /sys/module/rtw88_core/taint 2>/dev/null || true)"
    if [[ "$mod_path" == *"/updates/"*"rtw88_core.ko"* ]] && [[ -n "$installed_src" && "$installed_src" != "unknown" && "$installed_src" == "$loaded_src" ]]; then
        printf "%b[OK] v6 installed and active%b\n" "$c_ok" "$c_rst"
    elif [[ "$mod_path" == *"/updates/"*"rtw88_core.ko"* ]] && [[ -d /sys/module/rtw88_core ]] && [[ "$taint" == *O* ]]; then
        printf "%b[OK] v6 installed and active%b (taint: %s)\n" "$c_ok" "$c_rst" "$taint"
    else
        printf "%b[WARN] stock module active or reload needed%b\n" "$c_warn" "$c_rst"
        rc=1
    fi

    local target_drv drv_path
    target_drv="$(detect_rtw_driver)"
    drv_path="$(modinfo -F filename "$target_drv" 2>/dev/null || echo 'not found')"
    echo "Active core module : ${mod_path}"
    echo "Active chip driver : ${drv_path}"
    if [[ -n "$installed_src" && "$installed_src" != "unknown" ]]; then
        echo "Installed srcversion: ${installed_src}"
        echo "Loaded srcversion   : ${loaded_src}"
    fi

    echo ""
    echo "==> Contents of ${UPDATES_DIR}/rtw88:"
    ls -lh "${UPDATES_DIR}/rtw88"/rtw88_{core,pci,usb,sdio,8723*}.ko 2>/dev/null || ls -lh "${UPDATES_DIR}/rtw88"

    echo ""
    echo "==> Live Coexistence Status (Raw):"
    local raw_coex
    raw_coex="$(sudo sh -c 'cat /sys/kernel/debug/ieee80211/phy*/rtw88/coex_info 2>/dev/null | grep -E "BT status|Profiles|Rate|TDMA|Table"' || true)"
    echo "$raw_coex"

    echo ""
    echo "==> Human Summary:"
    local bt_state profiles tdma_line table_line link_info rx_rate signal
    bt_state="$(echo "$raw_coex" | awk -F'= ' '/BT status/ {print $2}' | cut -d'/' -f1 | xargs)"
    profiles="$(echo "$raw_coex" | awk -F'= ' '/Profiles/ {print $2}' | cut -d'(' -f1 | tr -d ',' | xargs)"
    tdma_line="$(echo "$raw_coex" | awk -F'= ' '/^TDMA / {print $2}')"
    table_line="$(echo "$raw_coex" | awk -F'= ' '/Table\// {print $2}' | cut -d'/' -f1 | xargs)"
    link_info="$(command -v iw >/dev/null 2>&1 && iw dev "$(iw dev | awk '/Interface/ {print $2; exit}')" link 2>/dev/null || true)"
    rx_rate="$(echo "$link_info" | awk -F': ' '/rx bitrate/ {print $2}')"
    signal="$(echo "$link_info" | awk -F': ' '/signal/ {print $2}')"

    echo "Wi-Fi Speed / Signal : ${rx_rate:-Not connected} (${signal:-N/A})"

    case "$bt_state" in
        non-conn)
            echo "Bluetooth State      : Disconnected / Off"
            ;;
        conn-idle)
            echo "Bluetooth State      : Connected, Audio Paused / Silent"
            ;;
        busy)
            echo "Bluetooth State      : Connected & Actively Streaming (${profiles:-Audio})"
            ;;
        *)
            echo "Bluetooth State      : ${bt_state:-Unknown}"
            ;;
    esac

    local tdma_b0 tdma_b1 wifi_pct bt_pct
    tdma_b0="$(echo "$tdma_line" | awk '{print $1}')"
    tdma_b1="$(echo "$tdma_line" | awk '{print $2}')"
    if [[ -z "$raw_coex" ]]; then
        echo "WL-1 Window          : debugfs coex_info unavailable (CONFIG_RTW88_DEBUGFS not built)"
    elif [[ "$tdma_b0" == "00" ]]; then
        echo "WL-1 Window          : TDMA Off (PTA-only)"
    elif [[ "$tdma_b1" =~ ^[0-9a-fA-F]{2}$ ]]; then
        wifi_pct=$((16#$tdma_b1))
        echo "WL-1 Window          : ${wifi_pct} ms beacon window (auto-ending BT + WL-2; HW Reg 0x${tdma_b1})"
    else
        echo "WL-1 Window          : ${tdma_line:-Unknown}"
    fi

    if [[ "$table_line" == 2* ]]; then
        echo "Priority Mode        : Wi-Fi Wins Priority (Table 2)"
    elif [[ "$table_line" == 14* ]]; then
        echo "Priority Mode        : Balanced Coexistence + Router Buffering (Table 14)"
    elif [[ "$table_line" == 12* ]]; then
        echo "Priority Mode        : Audio-Protected Coexistence (Table 12)"
    else
        echo "Priority Mode        : Table ${table_line:-Unknown}"
    fi
    return "$rc"
}

case "${1:-}" in
    --install)
        apply_patch
        make -C "$BUILD_DIR" M="$RTW_DIR" modules -j"$(nproc)"
        sudo rm -rf "${UPDATES_DIR}/rtw88" "${UPDATES_DIR}"/rtw88_core.ko*
        sudo mkdir -p "${UPDATES_DIR}/rtw88"
        sudo cp "${RTW_DIR}"/rtw88*.ko "${UPDATES_DIR}/rtw88/"
        sudo depmod -a
        reload_modules
        sleep 2
        do_verify
        echo ""
        if [[ -t 1 ]]; then
            printf '\033[1;31m[Recommended] Shut down your laptop completely, wait 30 seconds, and power it back on\n'
            printf '              so the RTL8723DE hardware clears any stale stock firmware/PTA state.\033[0m\n'
        else
            echo "[Recommended] Shut down your laptop completely, wait 30 seconds, and power it back on"
            echo "              so the RTL8723DE hardware clears any stale stock firmware/PTA state."
        fi
        ;;
    --uninstall)
        sudo rm -rf "${UPDATES_DIR}/rtw88" "${UPDATES_DIR}"/rtw88_core.ko*
        sudo depmod -a
        reload_modules
        sleep 2
        do_verify || true
        ;;
    --verify)
        do_verify
        ;;
    *)
        echo "Usage: $(basename "$0") [--install|--uninstall|--verify]"
        exit 1
        ;;
esac
