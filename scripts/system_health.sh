#!/usr/bin/env bash
#
# system_health.sh - collect host health metrics, log them, and exit with a
# monitoring-friendly status code.
#
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly VERSION="1.0.0"

LOG_FILE="health_log.txt"
OUTPUT_JSON=0
THRESH_DISK=80
THRESH_CPU=90
THRESH_MEM=85
CRITICAL_MARGIN=10
ROTATE_MAX_BYTES=$((5 * 1024 * 1024))
ROTATE_KEEP=3

usage() {
  cat <<EOF
Usage: ${SCRIPT_NAME} [OPTIONS]

Collect CPU, memory, disk, load average and top-5 processes by memory.
Appends a timestamped entry to a log file and exits with a status code.

Options:
  --json                Emit a JSON entry instead of human-readable text
  --disk <percent>      Disk usage warning threshold (default: ${THRESH_DISK})
  --cpu <percent>       CPU usage warning threshold  (default: ${THRESH_CPU})
  --mem <percent>       Memory usage warning threshold (default: ${THRESH_MEM})
  --log <path>          Log file path (default: ${LOG_FILE})
  --max-log-bytes <n>   Rotate the log above this size (default: ${ROTATE_MAX_BYTES})
  --keep <n>            Number of rotated logs to keep (default: ${ROTATE_KEEP})
  -h, --help            Show this help and exit
  -V, --version         Show version and exit

Exit codes:
  0  healthy
  1  warning  (a metric reached its threshold)
  2  critical (a metric exceeded its threshold by ${CRITICAL_MARGIN} points)

Thresholds are applied per mounted filesystem; the worst filesystem decides
the exit code.
EOF
}

log() { printf '%s\n' "$*" >&2; }
die() { log "[ERROR] $*"; exit 2; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

# ---------------------------------------------------------------- collection

cpu_usage() {
  local -a a b
  read -ra a < <(awk '/^cpu /{print $2, $3, $4, $5, $6, $7, $8}' /proc/stat)
  sleep 1
  read -ra b < <(awk '/^cpu /{print $2, $3, $4, $5, $6, $7, $8}' /proc/stat)

  local total_a=0 total_b=0 v
  for v in "${a[@]}"; do total_a=$((total_a + v)); done
  for v in "${b[@]}"; do total_b=$((total_b + v)); done

  local idle_a=$((a[3] + a[4]))
  local idle_b=$((b[3] + b[4]))
  local dt=$((total_b - total_a))
  local di=$((idle_b - idle_a))

  if (( dt <= 0 )); then
    printf '0.00'
    return
  fi
  awk -v t="${dt}" -v i="${di}" 'BEGIN { printf "%.2f", (t - i) * 100 / t }'
}

mem_usage() {
  awk '
    /^MemTotal:/     { total = $2 }
    /^MemAvailable:/ { avail = $2 }
    END {
      if (total <= 0) { print "0.00"; exit }
      printf "%.2f", (total - avail) * 100 / total
    }
  ' /proc/meminfo
}

load_avg() {
  awk '{ printf "%s %s %s", $1, $2, $3 }' /proc/loadavg
}

top_procs() {
  # pid, comm, rss_kb - top 5 by resident set size
  ps -eo pid=,comm=,rss= --sort=-rss 2>/dev/null | head -n 5
}

disk_usage() {
  # Emits "mountpoint<TAB>percent" for every real filesystem.
  df -P -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null \
    | awk 'NR > 1 && $5 ~ /^[0-9]+%$/ {
        gsub("%", "", $5);
        printf "%s\t%s\n", $6, $5
      }'
}

# ---------------------------------------------------------------- rotation

rotate_log() {
  [[ -f "${LOG_FILE}" ]] || return 0
  local size
  size=$(stat -c %s "${LOG_FILE}" 2>/dev/null || echo 0)
  (( size < ROTATE_MAX_BYTES )) && return 0

  local i
  for (( i = ROTATE_KEEP - 1; i >= 1; i-- )); do
    [[ -f "${LOG_FILE}.${i}" ]] && mv -f "${LOG_FILE}.${i}" "${LOG_FILE}.$((i + 1))"
  done
  mv -f "${LOG_FILE}" "${LOG_FILE}.1"
  : > "${LOG_FILE}"
}

# ---------------------------------------------------------------- verdict

worst_status=0
warnings=()

flag() {
  # flag <label> <value> <threshold>
  local label="$1" value="$2" threshold="$3"
  awk -v v="${value}" -v t="${threshold}" 'BEGIN { exit !(v + 0 >= t + 0) }' || return 0
  warnings+=("${label} at ${value}% (threshold ${threshold}%)")
  if awk -v v="${value}" -v t="${threshold}" -v m="${CRITICAL_MARGIN}" \
       'BEGIN { exit !(v + 0 >= t + m) }'; then
    (( worst_status < 2 )) && worst_status=2
  else
    (( worst_status < 1 )) && worst_status=1
  fi
}

# ---------------------------------------------------------------- main

main() {
  while (( $# > 0 )); do
    case "$1" in
      --json)        OUTPUT_JSON=1; shift ;;
      --disk)        THRESH_DISK="${2:?--disk requires a value}"; shift 2 ;;
      --cpu)         THRESH_CPU="${2:?--cpu requires a value}"; shift 2 ;;
      --mem)         THRESH_MEM="${2:?--mem requires a value}"; shift 2 ;;
      --log)         LOG_FILE="${2:?--log requires a value}"; shift 2 ;;
      --max-log-bytes) ROTATE_MAX_BYTES="${2:?--max-log-bytes requires a value}"; shift 2 ;;
      --keep)        ROTATE_KEEP="${2:?--keep requires a value}"; shift 2 ;;
      -h|--help)     usage; exit 0 ;;
      -V|--version)  printf '%s %s\n' "${SCRIPT_NAME}" "${VERSION}"; exit 0 ;;
      *)             die "unknown option: $1 (try --help)" ;;
    esac
  done

  for n in "${THRESH_DISK}" "${THRESH_CPU}" "${THRESH_MEM}" "${ROTATE_MAX_BYTES}" "${ROTATE_KEEP}"; do
    [[ "${n}" =~ ^[0-9]+$ ]] || die "numeric value expected, got '${n}'"
  done

  need_cmd awk
  need_cmd df
  need_cmd ps

  local hostname_s timestamp cpu mem loads disks
  hostname_s=$(hostname -f 2>/dev/null || hostname)
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  cpu=$(cpu_usage)
  mem=$(mem_usage)
  loads=$(load_avg)
  disks=$(disk_usage)

  flag "CPU" "${cpu}" "${THRESH_CPU}"
  flag "Memory" "${mem}" "${THRESH_MEM}"
  while IFS=$'\t' read -r mount pct; do
    [[ -n "${mount:-}" ]] || continue
    flag "Disk ${mount}" "${pct}" "${THRESH_DISK}"
  done <<< "${disks}"

  rotate_log

  if (( OUTPUT_JSON == 1 )); then
    local disk_json="" sep=""
    while IFS=$'\t' read -r mount pct; do
      [[ -n "${mount:-}" ]] || continue
      disk_json+="${sep}{\"mount\":\"${mount}\",\"used_percent\":${pct}}"
      sep=","
    done <<< "${disks}"

    local procs_json="" psep=""
    while read -r pid comm rss; do
      [[ -n "${pid:-}" ]] || continue
      procs_json+="${psep}{\"pid\":${pid},\"command\":\"${comm//\"/}\",\"rss_kb\":${rss}}"
      psep=","
    done <<< "$(top_procs)"

    printf '{"timestamp":"%s","host":"%s","status":%d,"cpu_percent":%s,"memory_percent":%s,"load_average":"%s","disks":[%s],"top_processes":[%s]}\n' \
      "${timestamp}" "${hostname_s}" "${worst_status}" "${cpu}" "${mem}" "${loads}" \
      "${disk_json}" "${procs_json}" >> "${LOG_FILE}"
  else
    {
      printf '%s host=%s status=%d cpu=%s%% mem=%s%% load="%s"\n' \
        "${timestamp}" "${hostname_s}" "${worst_status}" "${cpu}" "${mem}" "${loads}"
      while IFS=$'\t' read -r mount pct; do
        [[ -n "${mount:-}" ]] || continue
        printf '  disk %-24s %s%%\n' "${mount}" "${pct}"
      done <<< "${disks}"
      printf '  top-5 by RSS:\n'
      while read -r pid comm rss; do
        [[ -n "${pid:-}" ]] || continue
        printf '    pid=%-7s rss=%-9s %s\n' "${pid}" "${rss}" "${comm}"
      done <<< "$(top_procs)"
    } >> "${LOG_FILE}"
  fi

  if (( ${#warnings[@]} > 0 )); then
    local w
    for w in "${warnings[@]}"; do
      printf '[WARNING] %s\n' "${w}" >&2
    done
  fi

  exit "${worst_status}"
}

main "$@"