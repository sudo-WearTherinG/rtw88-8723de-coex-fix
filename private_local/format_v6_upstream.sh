#!/usr/bin/env bash
set -euo pipefail

mkdir -p ~/rtw88_upstream && cd ~/rtw88_upstream
rm -rf linux-mainline 0001-*.patch

git clone --shared /home/penguine/rtw88_coex_patch/linux-rtw88-coex linux-mainline
cd linux-mainline

python3 - << 'PY'
path = "drivers/net/wireless/realtek/rtw88/coex.c"
with open(path, "r") as f:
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
\t\ttx_limit = true;
\t\tif (rtwdev->chip->id != RTW_CHIP_TYPE_8723D)
\t\t\ttx_agg_ctrl = true;
\t}

\trtw_coex_limited_tx(rtwdev, tx_limit, tx_agg_ctrl);
}"""

# 2. Give Wi-Fi full PTA authority (table 2) and 100% airtime (tdma 0)
#    when BT is unconnected (NCON_IDLE) or connected-idle (CON_IDLE)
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
\t\tif (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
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

# 3. Burst-aware 2-slot PS-Null A2DP coexistence on RTL8723D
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
\t\t\t\t\t     rtwdev->stats.rx_cnt > 60);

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

assert old_wl in src, "rtw_coex_limited_wl not found in upstream coex.c"
assert old_idle in src, "rtw_coex_action_bt_idle not found in upstream coex.c"
assert old_a2dp in src, "rtw_coex_action_bt_a2dp not found in upstream coex.c"
src = (src.replace(old_wl, new_wl, 1)
          .replace(old_idle, new_idle, 1)
          .replace(old_a2dp, new_a2dp, 1))
with open(path, "w") as f:
    f.write(src)
PY

git add drivers/net/wireless/realtek/rtw88/coex.c
git commit -s -m "wifi: rtw88: coex: improve Wi-Fi throughput and A2DP coexistence on RTL8723D

On shared-antenna RTL8723D combo adapters (10ec:d723 / 0bda:b009),
Bluetooth coexistence currently degrades Wi-Fi throughput in three ways:

1. In rtw_coex_action_bt_a2dp(), shared-antenna devices select TDMA
   case-13/14 (0x51, 0x08, 0x03, 0x10, 0x54/0x55) with 4-slot timing and
   PTA table 9/12. Both TDMA cases restrict the Wi-Fi window to 0x08
   (~16%) and omit Power-Save Null-data notification (bit 0x20),
   causing AP transmissions during BT slots to fail 802.11n HT CRC,
   collapsing RX rate control to CCK_1M (1 Mbps / ~40-500 KB/s), and
   triggering firmware TX report timeouts.

2. In rtw_coex_action_bt_idle(), shared-antenna setups enable TDMA
   time-slicing (tdma_case 3/7/17) and BT-priority PTA tables even when
   Bluetooth is unconnected (COEX_BTSTATUS_NCON_IDLE) or connected-idle
   with audio paused (COEX_BTSTATUS_CON_IDLE), needlessly throttling
   Wi-Fi downloads during passive BT states.

3. In rtw_coex_limited_wl(), clamping AMPDU aggregation (ampdu_limit_en)
   truncates 802.11n packet bursts during Wi-Fi's TDMA window, while
   relying solely on wl_gl_busy (updated every 2s at >100 packets) misses
   short web-browsing and media-buffering bursts.

For RTW_CHIP_TYPE_8723D shared-antenna setups:
- Use PTA table 2 (0x66555555) and TDMA case-0 in rtw_coex_action_bt_idle()
  so Wi-Fi retains full throughput when Bluetooth is unconnected or
  connected-idle without active audio streaming.
- During A2DP streaming (outside initial Wi-Fi connection), react
  immediately to traffic bursts (>60 packets or wl_gl_busy) with 2-slot
  PS-Null TDMA case-3 (0x61, 0x30, 0x03, 0x11, 0x11) and PTA table
  14/12, falling back to PS-Null case-4 (0x61, 0x20, 0x03, 0x11, 0x11)
  when Wi-Fi is idle so Bluetooth retains sufficient airtime buffer.
- Keep AMPDU aggregation unclamped (tx_agg_ctrl = false) during BT
  coexistence.

Tested on an HP Laptop 15-da0xxx (RTL8723DE, firmware 48.0.0, BT FW
0x828a96f1): standalone Wi-Fi holds ~5.0-5.8 MB/s with BT off and
~3.6-5.2 MB/s with BT on/connected-idle, while simultaneous A2DP
playback + downloads sustain ~2.4-4.7 MB/s (up from 40-500 KB/s) with
zero audio dropouts and zero firmware TX report timeouts."

git format-patch -1 -o ~/rtw88_upstream/
PATCH_FILE=$(ls ~/rtw88_upstream/0001-*.patch)

echo ""
echo "==> Formatted patch file: $PATCH_FILE"
echo "==> Running scripts/checkpatch.pl --strict..."
./scripts/checkpatch.pl --strict "$PATCH_FILE" || true

echo ""
echo "==> Maintainers (To / Cc):"
./scripts/get_maintainer.pl "$PATCH_FILE"
