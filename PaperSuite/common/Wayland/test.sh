#!/usr/bin/env bash
# The tests of the shared code (../tests) built for Linux. The Windows nim.cfg of ../ is skipped (its paths point at
# the WinHTTP transport and the Windows feeddaemon client); the data folders point into a temporary directory.
set -uo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export XDG_DATA_HOME="$tmp/data" APPDATA="$tmp/data"
failed=()
for t in t_scorer t_summarizer t_repo t_vault t_ingest t_topics t_cells t_openalex; do
  echo "== $t"
  if ! nim c -r --hints:off --warnings:off --skipParentCfg --skipProjCfg --threads:on --mm:orc -d:ssl -d:useMalloc \
      --path:src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src \
      --path:../../common/Linux/feeddaemonclient/src \
      --nimcache:"${XDG_CACHE_HOME:-$HOME/.cache}/nim/papersuite_wl_$t" -o:"$tmp/$t" tests/$t.nim; then
    failed+=("$t")
  fi
done
[ ${#failed[@]} -eq 0 ] && echo "all passed" || { echo "FAILED: ${failed[*]}"; exit 1; }
