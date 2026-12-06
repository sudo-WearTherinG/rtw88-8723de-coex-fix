#!/usr/bin/env bash
set -euo pipefail

mkdir -p ~/rtw88_upstream && cd ~/rtw88_upstream
rm -rf linux-mainline

git clone --depth 1 --filter=blob:none --sparse \
  https://googlesource.com linux-mainline
cd linux-mainline
git sparse-checkout set drivers/net/wireless/realtek/rtw88 scripts MAINTAINERS

python3 - << 'PY'
path = "drivers/net/wireless/realtek/rtw88/coex.c"
with open(path, "r") as f:
    src = f.read()

old = """\tif (efuse->share_ant) {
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

new = """\tif (efuse->share_ant) {
\t\t/* Shared-Ant */
\t\tif (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
\t\t\tif (coex_stat->wl_gl_busy &&
\t\t\t    coex_stat->wl_noisy_level == 0)
\t\t\t\ttable_case = 14;
\t\t\telse
\t\t\t\ttable_case = 12;

\t\t\tif (coex_stat->wl_connecting) {
\t\t\t\ttdma_case = 14;
\t\t\t} else if (!coex_stat->wl_gl_busy) {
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

assert old in src, "Expected block not found in upstream coex.c"
src = src.replace(old, new, 1)
with open(path, "w") as f:
    f.write(src)
PY

git add drivers/net/wireless/realtek/rtw88/coex.c
git commit -s -m "wifi: rtw88: coex: fix Wi-Fi RX collapse during A2DP on RTL8723D

On shared-antenna RTL8723D combo adapters (10ec:d723 / 0bda:b009),
rtw_coex_action_bt_a2dp() currently selects TDMA case-13/14
(0x51, 0x08, 0x03, 0x10, 0x54/0x55) with 4-slot timing and PTA
table 9/12. Both TDMA cases restrict the Wi-Fi window to 0x08 and
omit Power-Save Null-data notification (bit 0x20), starving Wi-Fi RX
during active A2DP audio streaming.

On RTL8723DE (HP Laptop 15-da0xxx, firmware 48.0.0), this causes
802.11n HT frames to fail CRC, collapsing RX rate control to CCK_1M
(1 Mbps) and throughput to ~40-500 KB/s alongside firmware TX report
timeouts.

For RTW_CHIP_TYPE_8723D shared-antenna setups outside initial
connection, switch to 2-slot PS-Null TDMA case-4 (0x61, 0x20, 0x03,
0x11, 0x11) when Wi-Fi is idle and case-3 (0x61, 0x30, 0x03, 0x11,
0x11) with PTA table 14/12 when Wi-Fi traffic is active. This restores
MCS5-MCS7 RX rates (~2.0-3.4 MB/s throughput, ~48% of the 5.2 MB/s
standalone 20 MHz link ceiling) and eliminates firmware TX report
timeouts while preserving glitch-free A2DP playback."

git format-patch -1 -o ~/rtw88_upstream/
PATCH_FILE=$(ls ~/rtw88_upstream/0001-*.patch)

echo ""
echo "==> Patch file ready: $PATCH_FILE"
echo "==> Running checkpatch.pl --strict..."
./scripts/checkpatch.pl --strict "$PATCH_FILE" || true

echo ""
echo "==> Maintainers (To / Cc):"
./scripts/get_maintainer.pl "$PATCH_FILE"
