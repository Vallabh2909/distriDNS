#!/bin/bash
# =============================================================================
# test-dns.sh
# Test CoreDNS cluster performance from anywhere in the VPC.
#
# Usage: bash test-dns.sh
# Prerequisites: dig (sudo apt install dnsutils)
# =============================================================================

set -euo pipefail

NODES=("10.0.1.10" "10.0.2.10" "10.0.3.10")
NODE_NAMES=("node-1" "node-2" "node-3")
DNS_PORT=53
QUERY_COUNT=100

# ─────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

pass()    { echo -e "${GREEN}  ✓${NC} $1"; }
fail()    { echo -e "${RED}  ✗${NC} $1"; }
info()    { echo -e "${BLUE}  →${NC} $1"; }
metric()  { echo -e "${CYAN}  ⏱${NC} $1"; }
section() {
  echo ""
  echo -e "${BOLD}${BLUE}═══════════════════════════════════════════════════${NC}"
  echo -e "${BOLD}${BLUE}  $1${NC}"
  echo -e "${BOLD}${BLUE}═══════════════════════════════════════════════════${NC}"
}

# ─────────────────────────────────────────────
# Preflight
# ─────────────────────────────────────────────
command -v dig > /dev/null 2>&1 || { echo "dig not found. Install: sudo apt install dnsutils"; exit 1; }

# ─────────────────────────────────────────────
# 1. CoreDNS Reachability
# ─────────────────────────────────────────────
section "1. CoreDNS Reachability"

for i in "${!NODES[@]}"; do
  result=$(dig +short +time=2 +tries=1 @"${NODES[$i]}" version.bind TXT CH 2>/dev/null || echo "")
  health=$(dig +short +time=2 +tries=1 @"${NODES[$i]}" health.dns.local A 2>/dev/null || echo "")

  if [ -n "$result" ] || [ -n "$health" ]; then
    pass "${NODE_NAMES[$i]} (${NODES[$i]}): reachable"
  else
    # Try a basic query to check if port is open
    resp=$(dig +time=2 +tries=1 @"${NODES[$i]}" example.com A 2>&1 || echo "")
    if echo "$resp" | grep -q "NOERROR\|SERVFAIL\|NXDOMAIN\|REFUSED"; then
      pass "${NODE_NAMES[$i]} (${NODES[$i]}): reachable ($(echo "$resp" | grep -o 'status: [A-Z]*' | head -1))"
    else
      fail "${NODE_NAMES[$i]} (${NODES[$i]}): NOT reachable"
    fi
  fi
done

# ─────────────────────────────────────────────
# 2. DNS Resolution Test
# ─────────────────────────────────────────────
section "2. DNS Resolution (query each node)"

# Test well-known domains
DOMAINS=("google.com" "aws.amazon.com" "github.com")

for domain in "${DOMAINS[@]}"; do
  echo ""
  info "Querying: ${domain}"
  for i in "${!NODES[@]}"; do
    start=$(date +%s%N)
    result=$(dig +short +time=3 +tries=1 @"${NODES[$i]}" "$domain" A 2>/dev/null | head -1)
    end=$(date +%s%N)
    ms=$(( (end - start) / 1000000 ))

    if [ -n "$result" ]; then
      pass "${NODE_NAMES[$i]}: ${result} (${ms}ms)"
    else
      fail "${NODE_NAMES[$i]}: no answer (${ms}ms)"
    fi
  done
done

# ─────────────────────────────────────────────
# 3. Per-Node Latency Benchmark
# ─────────────────────────────────────────────
section "3. Per-Node Latency (${QUERY_COUNT} queries each)"

declare -a NODE_QPS=()
declare -a NODE_AVG=()

for i in "${!NODES[@]}"; do
  info "Benchmarking ${NODE_NAMES[$i]} (${NODES[$i]})..."
  start=$(date +%s%N)

  for q in $(seq 1 $QUERY_COUNT); do
    dig +short +time=1 +tries=1 @"${NODES[$i]}" "google.com" A > /dev/null 2>&1
  done

  end=$(date +%s%N)
  total_ms=$(( (end - start) / 1000000 ))
  qps=$(( QUERY_COUNT * 1000 / total_ms ))
  avg_ms=$(( total_ms / QUERY_COUNT ))

  NODE_QPS+=("$qps")
  NODE_AVG+=("$avg_ms")
  metric "${NODE_NAMES[$i]}: ${QUERY_COUNT} queries in ${total_ms}ms → ${qps} qps (avg ${avg_ms}ms)"
done

# ─────────────────────────────────────────────
# 4. Round-Robin Cross-Node
# ─────────────────────────────────────────────
section "4. Cross-Node Round-Robin (${QUERY_COUNT} queries)"

info "Distributing queries across all 3 nodes..."
rr_start=$(date +%s%N)

for q in $(seq 1 $QUERY_COUNT); do
  idx=$(( (q - 1) % 3 ))
  dig +short +time=1 +tries=1 @"${NODES[$idx]}" "google.com" A > /dev/null 2>&1
done

rr_end=$(date +%s%N)
rr_ms=$(( (rr_end - rr_start) / 1000000 ))
rr_qps=$(( QUERY_COUNT * 1000 / rr_ms ))
rr_avg=$(( rr_ms / QUERY_COUNT ))
metric "Round-robin: ${QUERY_COUNT} in ${rr_ms}ms → ${rr_qps} qps (avg ${rr_avg}ms)"

# ─────────────────────────────────────────────
# 5. UDP vs TCP
# ─────────────────────────────────────────────
section "5. UDP vs TCP Comparison (50 queries each)"

# UDP (default)
udp_start=$(date +%s%N)
for q in $(seq 1 50); do
  dig +short +time=1 +tries=1 @"${NODES[0]}" "google.com" A > /dev/null 2>&1
done
udp_end=$(date +%s%N)
udp_ms=$(( (udp_end - udp_start) / 1000000 ))
udp_avg=$(( udp_ms / 50 ))
metric "UDP: 50 queries in ${udp_ms}ms (avg ${udp_avg}ms)"

# TCP
tcp_start=$(date +%s%N)
for q in $(seq 1 50); do
  dig +short +tcp +time=1 +tries=1 @"${NODES[0]}" "google.com" A > /dev/null 2>&1
done
tcp_end=$(date +%s%N)
tcp_ms=$(( (tcp_end - tcp_start) / 1000000 ))
tcp_avg=$(( tcp_ms / 50 ))
metric "TCP: 50 queries in ${tcp_ms}ms (avg ${tcp_avg}ms)"

# ─────────────────────────────────────────────
# Summary
# ─────────────────────────────────────────────
section "Summary"

echo ""
echo -e "${BOLD}  Node             QPS        Avg Latency${NC}"
echo -e "  ───────────────────────────────────────────"
for i in "${!NODES[@]}"; do
  echo -e "  ${NODE_NAMES[$i]} (${NODES[$i]})   ${CYAN}${NODE_QPS[$i]} qps${NC}      ${NODE_AVG[$i]}ms"
done
echo -e "  ───────────────────────────────────────────"
echo -e "  ${BOLD}Round-robin          ${CYAN}${rr_qps} qps${NC}      ${rr_avg}ms${NC}"
echo -e "  UDP (node-1)         ${CYAN}$(( 50 * 1000 / udp_ms )) qps${NC}      ${udp_avg}ms"
echo -e "  TCP (node-1)         ${CYAN}$(( 50 * 1000 / tcp_ms )) qps${NC}      ${tcp_avg}ms"
echo ""
