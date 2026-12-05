#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="${SCRIPT_DIR}/test_logs"
mkdir -p "$LOG_DIR"
STAMP="$(date +%Y%m%d_%H%M%S)"
REPORT="${LOG_DIR}/idle_10min_${STAMP}.txt"
GW_IP="$(ip route | awk '/default/ {print $3; exit}')"
GW_IP="${GW_IP:-192.168.0.1}"

sudo -v
echo "=== 10-Minute Idle Wi-Fi + BT Connected Stability Test (${STAMP}) ===" | tee "$REPORT"
echo "Start Time: $(date)" | tee -a "$REPORT"

echo "" | tee -a "$REPORT"
echo "--- [1] Initial Hardware & Coex State ---" | tee -a "$REPORT"
"${SCRIPT_DIR}/install_v6.sh" --verify | tail -n 15 | tee -a "$REPORT"

DMESG_BEFORE=$(sudo dmesg | wc -l)

echo "" | tee -a "$REPORT"
echo "--- [2] Running 600-second (10-minute) simultaneous ping (1 packet/sec)... ---" | tee -a "$REPORT"
echo "Started at $(date +%H:%M:%S) — will finish at $(date -d '+10 minutes' +%H:%M:%S)"

ping -c 600 -i 1 "$GW_IP" > "${LOG_DIR}/ping_gw.tmp" &
P1=$!
ping -c 600 -i 1 1.1.1.1 > "${LOG_DIR}/ping_cf.tmp" &
P2=$!
ping -c 600 -i 1 8.8.8.8 > "${LOG_DIR}/ping_gg.tmp" &
P3=$!

wait $P1 $P2 $P3

echo "" | tee -a "$REPORT"
echo "=== Router (${GW_IP}) Summary ===" | tee -a "$REPORT"
tail -n 3 "${LOG_DIR}/ping_gw.tmp" | tee -a "$REPORT"

echo "" | tee -a "$REPORT"
echo "=== Cloudflare (1.1.1.1) Summary ===" | tee -a "$REPORT"
tail -n 3 "${LOG_DIR}/ping_cf.tmp" | tee -a "$REPORT"

echo "" | tee -a "$REPORT"
echo "=== Google DNS (8.8.8.8) Summary ===" | tee -a "$REPORT"
tail -n 3 "${LOG_DIR}/ping_gg.tmp" | tee -a "$REPORT"

echo "" | tee -a "$REPORT"
echo "--- [3] Final Hardware & Coex State ---" | tee -a "$REPORT"
"${SCRIPT_DIR}/install_v6.sh" --verify | tail -n 15 | tee -a "$REPORT"

echo "" | tee -a "$REPORT"
echo "--- [4] New Kernel Log (sudo dmesg) Lines During Test ---" | tee -a "$REPORT"
sudo dmesg | tail -n +"$((DMESG_BEFORE + 1))" | tee -a "$REPORT" || echo "(None)" | tee -a "$REPORT"

rm -f "${LOG_DIR}/ping_gw.tmp" "${LOG_DIR}/ping_cf.tmp" "${LOG_DIR}/ping_gg.tmp"
echo "" | tee -a "$REPORT"
echo "Saved full report to: $REPORT"
