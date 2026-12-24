#!/usr/bin/env bash
# build.sh <build dir> [seed] [filler] [line_a.qdb] - one trial build and its taps.csv
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; q="${QUARTUS_BIN:-$HOME/altera_pro/26.3/quartus/bin}"
dir="$(mkdir -p "$1" && cd "$1" && pwd)"
"$q/quartus_sh" -t "$here/make_project.tcl" "$dir" "${2:-1}" "${3:-0}" "${4:-}" > "$dir/project.log"
cd "$dir"
for step in syn fit sta; do
    "$q/quartus_$step" trial > "$step.log" 2>&1 || { grep -E "^ *Error" "$step.log"; exit 1; }
done
"$q/quartus_sta" -t "$here/../read_taps.tcl" trial trial taps.csv u_line_a line_a u_line_b line_b > taps.log 2>&1 || { grep Error taps.log; exit 1; }
echo "$dir: $(grep -E '^; fast_clock ' output_files/trial.sta.rpt | sed -n 2,3p | tr -s ' ' | tr '\n' '|')"
