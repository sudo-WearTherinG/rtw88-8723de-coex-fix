# Realtek RTL8723DE (`10ec:d723` / `0bda:b009`) 2.4 GHz Wi-Fi + Bluetooth Coexistence Analysis

> **Release & Testing Status:** Hardware-verified across five Linux distributions (--install, --verify, and --uninstall logs archived in `distro-tested/`).
>
> <img src="https://cdn.simpleicons.org/omarchy" height="24" valign="middle"/> `Omarchy/Arch (7.3.10)` · <img src="https://cdn.simpleicons.org/debian/D70A53" height="24" valign="middle"/> `Debian 13.8 (6.12.122)` · <img src="https://cdn.simpleicons.org/fedora/51A2DA" height="24" valign="middle"/> `Fedora 45 (7.3.9)` · <img src="https://cdn.simpleicons.org/linuxmint/86BE43" height="24" valign="middle"/> `Mint 22.3 (7.0.0-44)` · <img src="https://cdn.simpleicons.org/zorin/15A6F0" height="24" valign="middle"/> `Zorin OS 18.2 (7.0.0-44)`
>
> **Maintainer Feedback (linux-wireless):** Realtek rtw88 coexistence maintainer DeanKu reviewed the `dump_btc-rtw88.sh` diagnostic captures from this investigation, identified an unpopulated Bluetooth channel-avoidance map (`AFH Map = 0/ 0/ 0/ ch-(1)`), and confirmed Realtek is planning an upstream fix.
>
> **Scope & Upstream Status:** This patch resolves 2.4 GHz single-antenna (1x1) Wi-Fi throughput starvation and A2DP audio stuttering via TDMA window tuning (`48 ms WL-1`), PS-Null buffering (`Table 14`), PTA-only idle mode (`Table 2`), and lifting the `0x20` AMPDU clamp. An initial [PATCH] and diagnostic logs were shared on linux-wireless while Realtek prepares the upstream AFH fix; this repository remains maintained as a working out-of-tree fix (v6) and is separate from the `btusb` warm-reboot patch.

> [!NOTE]
> **Web Documentation**  
> [Interactive Analysis & Benchmarks](https://sudo-wearthering.github.io/rtw88-8723de-coex-fix/index.html) · [Step-by-Step Manual Patch Guide](https://sudo-wearthering.github.io/rtw88-8723de-coex-fix/apply_yourself_guide.html)

> [!TIP]
> **Companion Project (`bluetooth/btusb.c`):** Wi-Fi & Bluetooth disappearing after a warm reboot? On RTL8723DE cards, rebooting while Bluetooth is active can cause both radios to vanish (`failed to poll offset=0x5` / USB error `-71`). Use the companion `btusb.c` shutdown patch:  
> [linux-rtl8723de-driver-patch](https://github.com/sudo-WearTherinG/linux-rtl8723de-driver-patch) · [Web Guide](https://sudo-wearthering.github.io/linux-rtl8723de-driver-patch/index.html)

## Quickstart (Any Linux Distro & Kernel)

### Prerequisites
Install your distro's kernel headers, `git`, `make`, `gcc`, and `python3` (e.g. `sudo pacman -S linux-headers base-devel git python` on Arch/Omarchy, or `sudo apt install linux-headers-$(uname -r) build-essential git python3` on Debian/Ubuntu).

### Install, Verify, or Uninstall
```bash
chmod +x install_v6.sh
./install_v6.sh --install    # Fetches matching kernel source, builds & loads patched rtw88_core
./install_v6.sh --verify     # Shows live hardware TDMA split, priority table, and human summary
./install_v6.sh --uninstall  # Reverts cleanly to the stock distro kernel module
```

> **Recommended After Installing:** Shut down your laptop completely, wait **30 seconds**, and power it back on so the RTL8723DE combo chip clears any stale firmware/PTA state from the stock driver.

---

## 1. Hardware & Test Platform
- **Adapter:** Realtek RTL8723DE M.2 Combo (`10ec:d723` PCIe Wi-Fi + `0bda:b009` USB Bluetooth 4.2), 1x1 SISO 2.4 GHz single shared antenna (`Mech/ RFE = Shared/ 0`, `REG_BB_SEL_BTG` `0x948 = 0x99000080` / AUX path).
- **Platform:** HP Laptop `15-da0xxx` (`15-da0325TU`, Board `84A6`, PCI Subsystem `103c:8319`), Arch-based Omarchy Linux (`7.2.15-4-omarchy`), Wi-Fi FW `48.0.0`, BT FW `0x828a96f1`.
- **Companion Fix:** Stacked cleanly on top of the `btusb.c` warm-reboot shutdown/autosuspend patch (`linux-rtl8723de-driver-patch`).

---


> **Upstream correction (Ping-Ke Shih / `linux-wireless`):** Byte 1 (`0x08` = `8 ms`, `0x20` = `32 ms`, `0x30` = `48 ms`, `0x45` = `69 ms`) is the `WL-1` beacon-catch window in a ~`100 ms` cycle (`WL-1 -> auto-ending BT -> WL-2`), not Wi-Fi's total percentage. Longer `WL-1` helped here, but can delay BT and lag A2DP elsewhere.

### Hardware Compatibility & Supported Realtek Cards

| Status | Chip Models | Notes |
| :--- | :--- | :--- |
| **Verified** | **RTL8723DE** (`10ec:d723` / `0bda:b009`, PCIe) | Physically tested on Omarchy, Debian 13, and Fedora 45 across idle, A2DP audio, and downloads. |
| **Expected (Untested)** | **RTL8723DS** (SDIO), **RTL8723DU** (USB) | Shares `RTW_CHIP_TYPE_8723D`, `1x1` shared antenna, `tdma_sant_8723d` tables, and `install_v6.sh` auto-detect. |
| **Unchanged (`rtw88`)** | **RTL8821CE**, **RTL8822BE**, **RTL8822CE**, **RTL8814AE** | Uses different TDMA tables or `2x2` dual antennas; intentionally skipped by the `RTW_CHIP_TYPE_8723D` chip-ID guard. |
| **Not Applicable** | **RTL8851BE**, **RTL8852AE/BE/CE**, **RTL8922AE**, **RTL8723AE/BE**, **RTL8821AE** | Uses `rtw89` or legacy `rtlwifi` drivers instead of `rtw88`. |

## 2. Root-Cause Findings in `drivers/net/wireless/realtek/rtw88/coex.c`

### Finding A: Starved TDMA Slice & Missing PS-Null Buffering (`rtw_coex_action_bt_a2dp`)
- In stock `coex.c`, when `efuse->share_ant` is true and A2DP audio streams, `rtw_coex_action_bt_a2dp()` selects `TDMA case-13/14` (`51 08 03 10 54/55`) with `Table 9/12`.
- Byte 1 (`0x08`) restricts Wi-Fi to the minimum possible airtime slice (**8 ms WL-1 beacon window (auto-ending BT + WL-2)**, live HW Reg `0x08`), while Byte 0 (`0x51`, bit `0x20` = 0) omits 802.11 Power-Save `Null` frame notification before switching the shared antenna to Bluetooth.
- As a result, the AP continues transmitting 802.11n HT frames during Bluetooth's slot, causing massive HT CRC errors, collapsing RX rate control to `CCK_1M` (1 Mbps / ~40–500 KB/s), and triggering `failed to get tx report from firmware`.
- **Verified in `v1`:** Switching `RTW_CHIP_TYPE_8723D` to 2-slot PS-Null TDMA (`case-4` `61 20 03 11 11` idle / `case-3` `61 30 03 11 11` busy) + `Table 14/12` restored `MCS5–MCS7` RX rates, eliminated firmware TX timeouts, and raised simultaneous A2DP + download throughput to **1.8–3.4 MB/s** with zero audio dropouts.

### Finding B: AMPDU Aggregation & Rate-Fallback Clamping (`rtw_coex_limited_tx`)
Comparing `/sys/kernel/debug/ieee80211/phy0/rtw88/coex_info` between **Bluetooth OFF** and **Bluetooth ON** revealed a second throughput limiter in `rtw_coex_limited_wl()` (`coex.c:96-110`):

| Register / Field | Bluetooth OFF | Bluetooth ON (Stock `coex.c`) | Effect on Throughput |
| :--- | :--- | :--- | :--- |
| `0x434` (`REG_DARFRCH`) | `0x7050302` | `0x4030201` | Forces aggressive rate fallback on first retry |
| `0x42a` (`REG_RETRY_LIMIT`) | `0x3030` | `0x0808` | Cuts max TX retries from 48 down to 8 |
| `0x456` (`REG_AMPDU_MAX_TIME_V1`) | Unclamped | `0x20` | Truncates 802.11n AMPDU aggregation bursts (`ampdu_limit_en = true`) |
| `0x45e[3]` (`BIT_EN_GNT_BT_AWAKE`) | `0x0` | `0x1` | Enables queue lifetime packet drops (`REG_LIFETIME_EN`) |

Even when TDMA time-slicing was disabled (`case-0`), `rtw_coex_limited_wl()` continued clamping `REG_AMPDU_MAX_TIME_V1` to `0x20` and `REG_RETRY_LIMIT` to `0x0808` whenever `bt_status != COEX_BTSTATUS_NCON_IDLE`, capping throughput at ~2.0–2.4 MB/s instead of the card's 6.2 MB/s (50 Mbps) potential.

---

## 3. Empirical Test Log

| Build / Configuration | TDMA / PTA | Wi-Fi RX Rate | Download Speed (w/ TWS A2DP) | TWS Audio Quality | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Stock Kernel (`7.2.15`)** | `case-13/14` (`51 08...`), `Table 9` | `CCK_1M` (1 Mbps) | **40–500 KB/s** | Choppy / FW timeouts | `failed to get tx report from firmware` |
| **Test 0: Antenna Pin Swap (`0x948` `0x80`->`0x200`)** | Reverted | Dead | **0 KB/s** | Dead | Proved HP `103c:8319` is physically wired to AUX (`0x80`) |
| **v1: `case-3` (48 ms WL-1 PS-Null) + `Table 14`** | `61 30 03 11 11`, `Table 14` | `MCS5–MCS7` | **1.8–3.4 MB/s** | Smooth, zero drops | Zero `dmesg` errors; saved in `v1_patches/` |
| **v1: `case-2` (58 ms WL-1 PS-Null) + `Table 14`** | `61 3a 03 11 11`, `Table 14` | `MCS6` | **2.0–3.4 MB/s** | Smooth (`retry/pop = 1/3`) | Slightly higher BT retry count |
| **v1: `case-0` (100% Wi-Fi / No TDMA) + `Table 14`** | `00 00 00 00 00`, `Table 14` | `MCS5–MCS6` | **1.5–2.4 MB/s** | Working | Still capped by `rtw_coex_limited_tx` AMPDU/retry clamp |
| **v2 (Next): `v1` + Unclamped AMPDU / Retry Tuning** | `case-3` + `ampdu_limit_en = false` | *Testing next* | *Testing next* | *Testing next* | Testing whether lifting `0x20` AMPDU clamp unlocks full 50 Mbps |

### 4. Baseline Ceiling & Airtime Math (`BT OFF` vs. `v1` vs. `v2`)
- **BT OFF Baseline (`Fedora-KDE-Desktop-Live-45-1.4.x86_64.iso`):** **5.0–5.3 MB/s** (~42 Mbps on 50 Mbps ISP plan, 100% antenna airtime).
- **Physics of Single-Antenna Time-Division (`2G1PORT`):** Under `v1` (`TDMA case-3`, `61 30 03 11 11`), `0x30` sets a **48 ms `WL-1` slot** (not a 48% cap; BT still auto-ends and yields `WL-2`):
  - Earlier estimate assumed a fixed 48% cap; actual speed depends on how fast BT yields into `WL-2`.
- **`v2` (`tx_agg_ctrl = false`) Result:** Measured **~2.0 MB/s** (`MCS3–MCS4`, `pop = 9–11`), confirming that `v1` already saturates the 48 ms WL-1 time slice and `rtw_coex_limited_wl()` does not need to be altered upstream.
- **Conclusion:** **`v1` (`v1_patches/install_advanced.sh` / `rtw88-8723d-a2dp-coex.patch`)** is the minimal, surgical upstream fix (touching only `rtw_coex_action_bt_a2dp()` for `RTW_CHIP_TYPE_8723D`).

### 5. `mac80211` Link & PHY Rate Verification (`iw dev wlo1 link`)
- **Link Rate:** `rx bitrate: 65.0 MBit/s MCS 7`, `tx bitrate: 72.2 MBit/s MCS 7 short GI` (`freq: 2412.0`, `signal: -45 dBm`, `tx retries: 0`, `tx failed: 0`, `beacon loss: 0`).
- **Conclusion:** Hardware is operating at full 20 MHz 1x1 `MCS 7` PHY ceiling with zero MAC-layer retries; `v1` (`rtw88-8723d-a2dp-coex.patch`) is complete and ready for multi-day daily-driver validation prior to `linux-wireless` submission.

### 6. `v2` High-Speed CDN Verification (`iso.omarchy.org`)
- **Test URL:** `https://iso.omarchy.org/omarchy-4.6.0-x86.iso
- **Active Build:** `v2` (`install_v2.sh` — `TDMA case-3` `61 30 03 11 11` + `Table 14` + `tx_agg_ctrl = false` unclamped AMPDU)
- **Measured Speed:** **4.5–6.0 MB/s** (~36–48 Mbps, saturating the 50 Mbps / 6.25 MB/s ISP line).
- **Updated Conclusion:** Lifting `tx_agg_ctrl` (`ampdu_limit_en = false`) alongside PS-Null TDMA `case-3` on `RTW_CHIP_TYPE_8723D` unlocks full ~50 Mbps line-rate throughput on fast edge CDNs.

### 7. `v2` Simultaneous A2DP + High-Speed CDN Verification (`iso.omarchy.org`)
- **Test URL:** `https://omarchy.org`
- **Active Build:** `v2` (`install_v2.sh` — `TDMA case-3` `61 30 03 11 11` + `Table 14` + `tx_agg_ctrl = false`)
- **Measured Speed (BT ON + TWS A2DP Streaming):** **2.4–3.0 MB/s sustained** (starting at 1.4 MB/s, dipping briefly to 1.9 MB/s, peaking at 2.9–3.0 MB/s).
- **Airtime Efficiency:** `2.8 MB/s ÷ 5.8 MB/s (BT-OFF baseline) = 48.3%`, ratio against BT-OFF baseline (`0x30` is a 48 ms `WL-1` window, not a fixed 48% share).

# (`iso.omarchy.org` + TWS A2DP Streaming)
- **Active Build:** Stock `rtw88_core.ko.zst` (`DE232D7C09CB58A219551C8`) after `./install_v2.sh --uninstall`
- **Measured Speed (BT ON + TWS A2DP Streaming, HTTP/2 TCP):** **1.6–2.2 MB/s sustained** (started at 1.7 MB/s, peaked at 2.3 MB/s).
- **Net Improvement of `v2` over Stock (Same CDN, Same Signal, Same HTTP/2 Stack):** **+36% to +50% sustained throughput gain** (`2.4–3.0 MB/s` vs `1.6–2.2 MB/s`), eliminating the `0x08` Wi-Fi window starvation, missing PS-Null buffering, and `0x20` AMPDU burst clamping.
- **Stock Driver (BT OFF Baseline on `iso.omarchy.org`):** **5.1 MB/s sustained**, matching `v2` BT-OFF (`5.0–5.8 MB/s`) and confirming zero standalone Wi-Fi regression.

### 9. Cold-Boot Persistence & Multi-Gigabyte Stress Check (`mmatechnical.com` 10 GB ISO)
- **Boot Verification:** Both `rtw88_core.ko` (`v2`, `28BC09A24F26496B2DC6A05`) and `btusb.ko` loaded automatically from `/lib/modules/7.2.15-4-omarchy/updates/` at `12.2s` with `fw version 0x828a96f1` and zero firmware errors in `dmesg`.
- **10 GB Download Stress Test (`mmatechnical.com`):** Started at **5.0 MB/s** and sustained **3.0–3.5 MB/s** (`MCS7` TX/RX) with clean coexistence state.

### 10. Reproducible 30-Second `curl` Benchmark (`v2`)
- **BT Disconnected (`100%` Wi-Fi):** `5.07 MB/s` average (`4.89 MB/s` steady).
- **BT Connected + TWS A2DP Audio Streaming (`case-3`, `48 ms` `WL-1`):** `57,253,892 bytes` in `30.00s` = **`1.82 MB/s` (`1,908,451 B/s`) average, `1.95 MB/s` steady** — zero audio dropouts and zero firmware TX timeouts.

---

## 11. `v3` Smart Dynamic Coexistence (`install_v3.sh` / `rtw88-8723d-a2dp-coex-v3.patch`)
### Root-Cause Discovery in `main.c` (`rtw_watch_dog_work`) & `coex.c` (`rtw_coex_action_bt_idle`)
1. **Unconnected Bluetooth Throttling (`COEX_BTSTATUS_NCON_IDLE`):** In stock `rtw_coex_action_bt_idle()`, when Bluetooth is powered ON with **no device connected**, the driver still applies TDMA time-slicing (`tdma_case = 3/7/17`) and `Table 10/11`, unnecessarily slicing Wi-Fi airtime.
2. **2-Second / 100-Packet Watchdog Lag (`main.c:243`):** `rtw_watch_dog_work()` only updates `RTW_FLAG_BUSY_TRAFFIC` (`wl_gl_busy`) every 2 seconds and requires `tx_cnt > 100 || rx_cnt > 100`. Short webpage navigation bursts and YouTube audio chunks (15–80 packets) never triggered `wl_gl_busy`, leaving A2DP in idle timing during web browsing.

### `v3` Airtime Split Matrix (`RTW_CHIP_TYPE_8723D`)

| State | WL-1 Slot | BT Slot | TDMA / PTA Profile |
| :--- | :--- | :--- | :--- |
| **BT OFF (`bt_disabled`)** | **100%** | **0%** | `case-0` (`00 00...`), `Table 2` |
| **BT ON, Disconnected (`NCON_IDLE`)** | **100%** | **0%** | `case-0` (`00 00...`), `Table 2` |
| **A2DP Streaming + Wi-Fi Active (`>10` pkts or `wl_gl_busy`)** | **48 ms** | Auto-end | `case-3` (`61 30 03 11 11`), `Table 14`, unclamped AMPDU |
| **A2DP Streaming + Wi-Fi Idle (`<=10` pkts)** | **32 ms** | Auto-end | `case-4` (`61 20 03 11 11`), `Table 12` |
| **TWS Connected, Audio Paused (`CON_IDLE`) + Wi-Fi Active (`>10` pkts)** | **58 ms** | Auto-end | `case-2` (`61 3a 03 11 11`), `Table 14` |
| **TWS Connected, Audio Paused (`CON_IDLE`) + Wi-Fi Idle (`<=10` pkts)** | **32 ms** | Auto-end | `case-4` (`61 20 03 11 11`), `Table 12` |

---

## 12. `v6` Final Smart Coexistence (`install_v6.sh` / `rtw88-8723d-a2dp-coex-v6.patch`)
### Key Improvements in `v6` (`srcversion: AB30FCBA3CA5D1C9C946A5B`)
1. **Unconnected & Paused-Audio Wi-Fi Authority (`rtw_coex_action_bt_idle`):**
   - Sets **`table_case = 2` (`0x66555555`)** and **`tdma_case = 0`** for `RTW_CHIP_TYPE_8723D` whenever Bluetooth is disconnected (`COEX_BTSTATUS_NCON_IDLE`) or connected with audio paused (`COEX_BTSTATUS_CON_IDLE`).
   - Prevents Bluetooth sniff/keep-alive polls from preempting Wi-Fi TCP packet trains (which occurred under `Table 14` `0xaaaa5aaa`), restoring **3.6–5.2 MB/s** download throughput even while TWS earbuds remain paired and connected.
2. **Instant Burst-Aware A2DP Coexistence (`rtw_coex_action_bt_a2dp`):**
   - Triggers **`table_case = 14` + 2-slot PS-Null `tdma_case = 3` (`61 30 03 11 11`, 48 ms WL-1)** immediately when `coex_stat->wl_gl_busy` or `rtwdev->stats.tx_cnt + rtwdev->stats.rx_cnt > 20` (page loads, media chunks, downloads).
   - Drops smoothly to **`table_case = 12` + PS-Null `tdma_case = 4` (`61 20 03 11 11`, 32 ms WL-1)** during idle/background keepalives (`<= 20` packets), preventing lap-distance RF attenuation from causing A2DP audio dropouts.
3. **Bluetooth UI Discovery Protection (`rtw_coex_action_bt_inquiry`):**
   - Uses **`table_case = 14` + 2-slot PS-Null `tdma_case = 1` (`61 45 03 11 11`, 69 ms WL-1 window)** when Bluetooth discovery runs while Wi-Fi is busy, preventing packet drops while a Bluetooth settings window is open, while preserving stock `bt_relink` (`16% / 84%` for 2s) so TWS earbuds connect reliably.
4. **Unclamped 802.11n AMPDU Aggregation (`rtw_coex_limited_wl`):**
   - Keeps `tx_agg_ctrl = false` (`ampdu_limit_en = false`) on `RTW_CHIP_TYPE_8723D`, removing the `0x20` `REG_AMPDU_MAX_TIME_V1` burst truncation during coexistence.

### Final `v6` Airtime & Benchmark Summary

| Real-World State | Driver State | WL-1 / Mode | TDMA & PTA Table | Measured Throughput & Audio |
| :--- | :--- | :--- | :--- | :--- |
| **Bluetooth OFF** | `bt_disabled` | **100% / 0%** | `case-0`, `Table 2` | **5.07–5.8 MB/s**, zero regression |
| **Bluetooth ON, Disconnected** | `NCON_IDLE` | **100% / 0%** | `case-0`, `Table 2` | **3.7–5.2 MB/s**, full Wi-Fi authority |
| **TWS Connected, Audio Paused** | `CON_IDLE` | **100% PTA / Keep-alive** | `case-0`, `Table 2` | **3.6–5.2 MB/s**, earbuds stay connected |
| **Bluetooth UI Open / Scanning** | `bt_inquiry` + `wl_gl_busy` | **69 ms WL-1** | `case-1` (`61 45...`), `Table 14` | Fast downloads while scanning; `16% / 84%` 2s relink handshake preserved |
| **TWS Playing Audio + Browsing/Download** | `A2DP` + `> 20` pkts / `wl_gl_busy` | **48 ms WL-1** | `case-3` (`61 30...`), `Table 14` | **2.4–4.7 MB/s**, smooth audio, zero FW timeouts |
| **TWS Playing Audio + Wi-Fi Idle** | `A2DP` + `<= 20` pkts | **32 ms WL-1** | `case-4` (`61 20...`), `Table 12` | Glitch-free lap-use playback (`0` retries) |

### Final Verified Kernel Patch (`drivers/net/wireless/realtek/rtw88/coex.c`)

```diff
diff --git i/drivers/net/wireless/realtek/rtw88/coex.c w/drivers/net/wireless/realtek/rtw88/coex.c
index 37c336d..3d12c95 100644
--- i/drivers/net/wireless/realtek/rtw88/coex.c
+++ w/drivers/net/wireless/realtek/rtw88/coex.c
@@ -102,8 +102,13 @@ static void rtw_coex_limited_wl(struct rtw_dev *rtwdev)
 	bool tx_agg_ctrl = false;
 
 	if (!coex->under_5g && coex_dm->bt_status != COEX_BTSTATUS_NCON_IDLE) {
-		tx_limit = true;
-		tx_agg_ctrl = true;
+		if (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
+			if (coex_dm->bt_status == COEX_BTSTATUS_ACL_BUSY)
+				tx_limit = true;
+		} else {
+			tx_limit = true;
+			tx_agg_ctrl = true;
+		}
 	}
 
 	rtw_coex_limited_tx(rtwdev, tx_limit, tx_agg_ctrl);
@@ -1747,7 +1752,11 @@ static void rtw_coex_action_bt_idle(struct rtw_dev *rtwdev)
 
 	if (efuse->share_ant) {
 		/* Shared-Ant */
-		if (!coex_stat->wl_gl_busy) {
+		if (rtwdev->chip->id == RTW_CHIP_TYPE_8723D &&
+		    !coex_stat->bt_hid_exist) {
+			table_case = 2;
+			tdma_case = 0;
+		} else if (!coex_stat->wl_gl_busy) {
 			table_case = 10;
 			tdma_case = 3;
 		} else if (coex_dm->bt_status == COEX_BTSTATUS_NCON_IDLE) {
@@ -1817,7 +1826,10 @@ static void rtw_coex_action_bt_inquiry(struct rtw_dev *rtwdev)
 		} else if (coex_stat->wl_gl_busy) {
 			rtw_dbg(rtwdev, RTW_DBG_COEX,
 				"[BTCoex], bt inq/page + wifi busy\n");
-			if (coex_stat->bt_profile_num == 0) {
+			if (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
+				table_case = 14;
+				tdma_case = 1;
+			} else if (coex_stat->bt_profile_num == 0) {
 				table_case = 12;
 				tdma_case = 18;
 			} else if (coex_stat->bt_profile_num == 1 &&
@@ -2069,15 +2081,37 @@ static void rtw_coex_action_bt_a2dp(struct rtw_dev *rtwdev)
 
 	if (efuse->share_ant) {
 		/* Shared-Ant */
-		if (coex_stat->wl_gl_busy && coex_stat->wl_noisy_level == 0)
-			table_case = 12;
-		else
-			table_case = 9;
+		if (rtwdev->chip->id == RTW_CHIP_TYPE_8723D) {
+			bool wl_need_wifi = coex_stat->wl_gl_busy ||
+					    (rtwdev->stats.tx_cnt +
+					     rtwdev->stats.rx_cnt > 20);
 
-		if (coex_stat->wl_connecting || !coex_stat->wl_gl_busy)
-			tdma_case = 14;
-		else
-			tdma_case = 13;
+			if (wl_need_wifi && coex_stat->wl_noisy_level == 0)
+				table_case = 14;
+			else
+				table_case = 12;
+
+			if (coex_stat->wl_connecting) {
+				tdma_case = 14;
+			} else if (!wl_need_wifi) {
+				slot_type = 0;
+				tdma_case = 4;
+			} else {
+				slot_type = 0;
+				tdma_case = 3;
+			}
+		} else {
+			if (coex_stat->wl_gl_busy &&
+			    coex_stat->wl_noisy_level == 0)
+				table_case = 12;
+			else
+				table_case = 9;
+
+			if (coex_stat->wl_connecting || !coex_stat->wl_gl_busy)
+				tdma_case = 14;
+			else
+				tdma_case = 13;
+		}
 	} else {
 		/* Non-Shared-Ant */
 		table_case = 112;
```

### Real-World Buffering Behavior (Stock vs. `v6`)

On stock `coex.c`, a video buffer stall often spiraled into a wedged link: Wi-Fi stayed "connected" while unusable until you toggled or reconnected it, then broke again on the next burst.

With `v6`, occasional 2–3 second buffering (midday ISP dips, CDN slowdowns, or seeks) still happens, **but the link recovers on its own** instead of collapsing:

- **Stock:** `8 ms` `WL-1` without `PS-Null` plus `0x20` AMPDU clamping let missed bursts snowball into rate collapse and firmware TX timeouts.
- **`v6`:** `PS-Null` buffering, the `> 20`-packet ramp from `case-4` (`32 ms` `WL-1`) to `case-3` (`48 ms` `WL-1`), and unclamped AMPDU let the queue drain on the next watchdog cycle (~2s) once bandwidth returns.
- **Not a magic ISP fix:** `v6` removes driver starvation; it cannot speed up a congested server or skip sharing one 2.4 GHz antenna during active A2DP.

---

## 13. 10-Minute Idle Coexistence Stability Benchmark (Stock Cold Boot vs. `v6`)
To verify long-duration link stability when Bluetooth is connected (`conn-idle` / audio paused) with no active downloads or browser traffic, 600 consecutive 1-second ICMP pings (`1,800` total packets across `192.168.0.1`, `1.1.1.1`, and `8.8.8.8`) were executed via `test_10min_idle.sh` on both a cold-booted stock kernel (`DE232D7C09CB58A219551C8`) and the active `v6` kernel (`AB30FCBA3CA5D1C9C946A5B`).

### Side-by-Side 10-Minute Benchmark Comparison

| Metric (600s / 600 Packets per Endpoint) | Stock Kernel (`DE232D7C09CB58A219551C8`) | `v6` Patched Kernel (`AB30FCBA3CA5D1C9C946A5B`) | Observation |
| :--- | :--- | :--- | :--- |
| **Hardware State (`conn-idle`)** | `TDMA case-3` (`48 ms` `WL-1`), `Table 10(10)` | **`TDMA case-0` (no TDMA), `Table 2(2)`** | Stock still runs TDMA when audio is paused |
| **Wi-Fi Link Rate** | `65.0 MBit/s MCS 7` | **`65.0 MBit/s MCS 7`** | Full 802.11n link rate sustained |
| **Router (`192.168.0.1`) Latency** | `79.77 ms` avg (`5845.4 ms` max, `431.3 ms` mdev) | **`46.08–76.95 ms` avg (`1979.8–3361.5 ms` max, `179.6–233.2 ms` mdev)** | **42–66% lower max tail latency** |
| **Cloudflare (`1.1.1.1`) Latency** | `87.98 ms` avg (`5845.5 ms` max, `433.4 ms` mdev) | **`47.75–84.77 ms` avg (`2047.6–3338.5 ms` max, `180.9–237.9 ms` mdev)** | **43–65% lower max tail latency** |
| **Google DNS (`8.8.8.8`) Latency** | `85.94 ms` avg (`5845.2 ms` max, `430.8 ms` mdev) | **`52.86–66.06 ms` avg (`1983.5–3376.2 ms` max, `187.7–223.6 ms` mdev)** | **42–66% lower max tail latency** |
| **Kernel Log (`dmesg`) Errors** | Zero `rtw88` errors (UFW IGMP blocks only) | **Zero `rtw88` errors (UFW IGMP blocks only)** | Complete stability across 10+ minutes |

### Additional Real-World Observations
1. **Periodic Multi-Second Latency Spikes During Idle:** Even with `iw dev wlo1 get power_save` confirmed `off`, brief ~2–3 second latency spikes occur roughly every 2–3 minutes when the system is completely idle due to NetworkManager's periodic background multi-channel Wi-Fi scan (`rtw_coex_action_wl_linkscan`), which temporarily leaves channel 1 to scan channels 2–13.
2. **PipeWire A2DP Suspend Delay on Pause:** When pausing media playback in a browser, PipeWire keeps the Bluetooth A2DP sink active for ~3–5 seconds before suspending to `conn-idle`; once suspended, `v6` immediately restores `TDMA case-0` (`100%` Wi-Fi) and download throughput climbs back to full line speed (`3.6–5.2 MB/s`).
3. **Archived Test Logs & Tooling (`~/Work/rtw88-8723de-coex-fix/`):**
   - `install_v6.sh` (`--install`, `--uninstall`, `--verify` with live hardware register percentage calculation and `Human Summary`)
   - `test_10min_idle.sh` & `test_logs/` (archived raw reports for stock cold boot and `v6`)
   - `0001-wifi-rtw88-coex-improve-Wi-Fi-throughput-and-A2DP-co.patch` (`scripts/checkpatch.pl --strict`: **0 errors, 0 warnings, 0 checks**)

### 14. Live Stock Register Proof During Active A2DP (`8 ms WL-1 beacon window (auto-ending BT + WL-2)`)
## 14. Live Stock Register Proof During Active A2DP (8 ms WL-1 beacon window (auto-ending BT + WL-2))

Running `./install_v6.sh --verify` on the stock kernel (`DE232D7C09CB58A219551C8`) while streaming A2DP audio directly confirmed the hardware register starvation:

```text
BT status/ rssi/ retry/ pop  = busy/ -46dBm/ 0/ 0
Profiles                    = A2DP, (multi-link 0)
TDMA                        = 51 08 03 10 54 (case-13)
Table/ 0x6c0/ 0x6c4/ 0x6c8   = 12(12)/ 0x66555555/ 0x5a5a5aaa/ 0xf0ffffff
Antenna Split               : 8 ms WL-1 beacon window (auto-ending BT + WL-2) (Live HW Reg 0x08)
```

With `v6` active (`AB30FCBA3CA5D1C9C946A5B`), `RTW_CHIP_TYPE_8723D` switches to **`61 30 03 11 11` (`case-3`, `48 ms` `WL-1` + PS-Null)** during active transfers and **`61 20 03 11 11` (`case-4`, `32 ms` `WL-1` + PS-Null)** when Wi-Fi is idle.

---

## 15. Visual Proof (Stock Starvation vs. `v6` Full Line Speed)

### Before (`Stock Kernel`): 8 ms `WL-1`, No PS-Null During Active A2DP Audio
![Stock Kernel 8 ms WL-1 Starvation](screenshots/stock-a2dp-8pct-wifi-starvation.png)

### After (`v6` Patch): Full `5.0–6.5 MB/s` Line-Rate Throughput Restored
![v6 Patched Full Speed Download](screenshots/v6-patched-full-speed-download.png)
