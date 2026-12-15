#!/bin/bash
# swap_by_owner.sh - who is holding swap on an Oracle database host, grouped by kind of process.
# Read-only. Run as root (sudo): reading the instances' shared memory needs it.
# Usage: sudo ./swap_by_owner.sh [top_n_per_group]

TOP=${1:-3}
PROC=${PROC_ROOT:-/proc}
[ "$(id -u)" = 0 ] || echo "Note: not root, so swapped shared memory (SGA) cannot be read." >&2

# One line per item: type (P = process, S = instance shared memory), KB in swap, pid, full command line.
collect() {
  for d in "$PROC"/[0-9]*; do
    [ -r "$d/status" ] || continue
    cmd=$(tr '\0\t\n' '   ' < "$d/cmdline" 2>/dev/null)
    # VmSwap leaves out shared memory, so read each instance's SGA once, from its PMON process.
    case "$cmd" in
      ora_pmon_*|asm_pmon_*|apx_pmon_*|mdb_pmon_*)
        shm=$(awk '/^[0-9a-f]+-[0-9a-f]+ /{f = ($6 ~ /^\/dev\/shm\/ora_/ || $6 ~ /^\/SYSV/)} f && /^Swap:/{s += $2} END{print s+0}' "$d/smaps" 2>/dev/null)
        [ "${shm:-0}" -gt 0 ] && printf 'S\t%s\t%s\t%s\n' "$shm" "${d##*/}" "$cmd" ;;
    esac
    swap=$(awk '/^VmSwap:/{print $2}' "$d/status" 2>/dev/null)
    [ -n "$swap" ] && [ "$swap" -gt 0 ] || continue
    [ -z "$cmd" ] && cmd="[$(awk '/^Name:/{print $2}' "$d/status" 2>/dev/null)]"
    printf 'P\t%s\t%s\t%s\n' "$swap" "${d##*/}" "$cmd"
  done
}

USED=$(awk '/^SwapTotal:/{t=$2} /^SwapFree:/{f=$2} END{print t-f}' "$PROC/meminfo")

collect | awk -F'\t' -v top="$TOP" -v used_kb="$USED" '
function group(c,   exe) {
  exe = c; sub(/ .*/, "", exe)                     # the program itself, without its arguments
  if (c ~ /^ora_[a-z0-9]+_/)                       return "1 Oracle background (ora_*)"
  if (c ~ /^(asm_|apx_|mdb_)/ || c ~ /^oracle(\+|-MGMTDB)/) return "4 ASM / Grid"
  if (c ~ /^oracle.*\(LOCAL=NO\)/)                 return "2 Dedicated servers, remote sessions"
  if (c ~ /^oracle.*\(LOCAL=YES\)/)                return "3 Dedicated servers, local sessions"
  if (exe ~ /\/(ohasd|ocssd|crsd|evmd|evmlogger|oraagent|orarootagent|cssdagent|cssdmonitor|octssd|gipcd|mdnsd|gpnpd|osysmond|ologgerd)(\.bin)?$/) return "4 ASM / Grid"
  if (c ~ /oracle\.ahf/)                           return "7 Monitoring and management (AHF, DCS, OEM)"   # before Grid: AHF also runs on the Grid java
  if (exe ~ /\/opmn\/bin\/ons$/ || exe ~ /\/grid\/(jdk|python)\// || c ~ /init\.ohasd/) return "4 ASM / Grid"
  if (exe ~ /\/tnslsnr$/)                          return "5 Listener"
  if (exe ~ /java$/ && c ~ /(ords\.war|\/ords\/)/) return "6 ORDS"
  if (c ~ /(\/tfa\/|emagent|agent_inst|gcagent|\/oracle\/dcs\/|dcs-agent|mysqld|oracle-cloud-agent|oci-wlp|unified-monitoring)/) return "7 Monitoring and management (AHF, DCS, OEM)"
  if (exe ~ /java$/)                               return "8 Other Java"
  return "9 Everything else (OS, shells, tools)"
}
$1 == "S" { shm += $2; sn++; split($4, w, " "); shmrow[sn] = sprintf("      %9.1f MB  %s", $2/1024, w[1]); next }
{
  g = group($4); kb = $2
  total += kb; gsum[g] += kb; gcnt[g]++
  rows[g, gcnt[g]] = sprintf("%9.1f MB  pid %-7s %s", kb/1024, $3, substr($4, 1, 110))
  rkb[g, gcnt[g]] = kb
}
END {
  if (used_kb == 0) { print "No swap is in use."; exit }
  printf "Swap in use: %.1f MB\n", used_kb/1024
  printf "  %9.1f MB  private memory of processes (listed below)\n", total/1024
  printf "  %9.1f MB  shared memory of Oracle instances (mostly SGA)\n", shm/1024
  printf "  %9.1f MB  the rest: files in tmpfs (/dev/shm, /tmp, /run) and swap cache\n\n", (used_kb - total - shm)/1024
  if (sn) { print "Instance shared memory in swap, by PMON"; for (i = 1; i <= sn; i++) print shmrow[i]; print "" }
  if (total == 0) exit
  n = 0; for (g in gsum) keys[++n] = g
  for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (keys[j] < keys[i]) { t = keys[i]; keys[i] = keys[j]; keys[j] = t }
  for (i = 1; i <= n; i++) {
    g = keys[i]
    printf "%-44s %9.1f MB  %5.1f%%  (%d processes)\n", substr(g, 3), gsum[g]/1024, 100*gsum[g]/total, gcnt[g]
    # top N in this group, largest first
    m = gcnt[g]
    for (k = 1; k <= m; k++) used[k] = 0
    for (s = 1; s <= top && s <= m; s++) {
      best = 0
      for (k = 1; k <= m; k++) if (!used[k] && (best == 0 || rkb[g, k] > rkb[g, best])) best = k
      used[best] = 1; print "      " rows[g, best]
    }
  }
}'
