#!/usr/bin/env bash
# preservation.sh <build dir> - docs/plan_hrpwm.md phase 2: a reference build, line_a exported from
# it, then three builds with other surroundings that import it. One at a time: a fit takes 5 GB.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; q="${QUARTUS_BIN:-$HOME/altera_pro/26.3/quartus/bin}"
mkdir -p "$1"; b="$(cd "$1" && pwd)"
[ -f "$b/R/taps.csv" ] || "$here/build.sh" "$b/R" 1 0      # kept when it is there already
(cd "$b/R" && "$q/quartus_cdb" trial -c trial --export_partition line_a --snapshot final --file "$b/line_a.qdb" > export.log 2>&1) || { grep Error "$b/R/export.log"; exit 1; }
sha256sum "$b/line_a.qdb"
"$here/build.sh" "$b/V1" 2 0     "$b/line_a.qdb"      # another seed
"$here/build.sh" "$b/V2" 1 500   "$b/line_a.qdb"      # some other logic
"$here/build.sh" "$b/V3" 3 15000 "$b/line_a.qdb"      # much other logic
echo ALL DONE
