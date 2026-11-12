#!/usr/bin/env bash
# The platform-neutral tests of ../Windows/tests, built for Linux (the Windows nim.cfg files are skipped: their
# paths point at the WinHTTP transport and the Windows feeddaemon client). Not here: t_daemon and t_switch (they drive
# the Windows feeddaemon.exe through its harness). The tests run in ../Windows (testdata/); their data goes to a temp dir.
set -uo pipefail
cd "$(dirname "$0")/.."
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/nim"
mkdir -p build
failed=()
for t in ${@:-t_feeds t_ingest t_remote t_nodaemon t_db t_similarity t_cluster t_layout t_searchwork t_scene t_eventlog t_aging t_text t_edges t_scale t_dpi t_pointer t_quality}; do
  flags=""
  [ "$t" = t_scale ] && flags="-d:danger"
  echo "== $t"
  if ! nim c --hints:off --warnings:off --skipParentCfg --skipProjCfg --threads:on --mm:orc -d:ssl -d:useMalloc -d:normalRot $flags \
      --path:../Windows --path:../../common/feedcore/src --path:../../common/feedcore/tests \
      --path:../../common/Linux/stdhttp/src --path:../../common/Linux/feeddaemonclient/src \
      --path:../../common/Linux/feeddaemonclient/tests \
      --nimcache:"$CACHE/myzel_wl_$t" -o:"$PWD/build/$t" ../Windows/tests/$t.nim || ! (here=$PWD; cd ../Windows && "$here/build/$t"); then
    failed+=("$t")
  fi
done
[ ${#failed[@]} -eq 0 ] && echo "all passed" || { echo "FAILED: ${failed[*]}"; exit 1; }
