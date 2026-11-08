#!/bin/sh
# Runs every tests/test_*.nim and tests/t_*.nim with testament (parallel, timeouts, HTML report per project).
# Usage: tools/runtests.sh [project-dir ...]   e.g. tools/runtests.sh feeddaemon/Linux common/feedcore
# Default: all projects with a tests/ folder, except */Windows ones when not running on Windows.
# Report: <project>/testresults/ and <project>/testresults.html. Exit code != 0 if any project failed.
cd "$(dirname "$0")/.." || exit 1
if [ $# -eq 0 ]; then
  set -- $(find . -maxdepth 3 -type d -name tests -not -path '*/node_modules/*' | sed 's|^\./||; s|/tests$||' | sort)
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ;; *) set -- $(printf '%s\n' "$@" | grep -v '/Windows$') ;; esac
fi
rc=0
for d in "$@"; do
  echo "== $d"
  for p in 'tests/test_*.nim' 'tests/t_*.nim'; do
    ls "$d"/$p >/dev/null 2>&1 || continue
    testament --megatest:off --colors:off --directory:"$d" pattern "$p" || rc=1
  done
  (cd "$d" && testament --colors:off html >/dev/null 2>&1)
done
exit $rc
