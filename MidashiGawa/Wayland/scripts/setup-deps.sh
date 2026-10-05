#!/usr/bin/env bash
# One-time dependency setup. Installs the nim-side Qt bindings (nimqt),
# then patches nimqt's vendored Verdigris (its moc replacement) up to the
# current upstream version. RSS/Atom parsing is our own in-repo code
# (src/desktopticker/feedparse.nim), not a nimble dependency.
#
# Why the patch: nimqt bundles a Verdigris copy from ~2018 that calls
# QtPrivate::qTryMetaTypeInterfaceForType<T, QtPrivate::TypeAndForceComplete<...>>,
# a 2-arg form Qt 6.9+ removed (Qt's QtPrivate namespace is not a stable API,
# so this kind of break is expected between Qt minor versions). Upstream
# Verdigris already has a QT_VERSION_CHECK(6,9,0) guarded fix; nimqt just
# hasn't picked it up. Without this patch, compiling against Qt 6.9+
# (this machine has 6.10.2) fails in wobjectimpl.h.
set -euo pipefail

nimble install -y nimqt

NIMQT_DIR=$(nimble path nimqt)
VERDIGRIS_DIR="$NIMQT_DIR/verdigris"

echo "Patching Verdigris headers in $VERDIGRIS_DIR for Qt 6.9+ compatibility..."
for f in wobjectimpl.h wobjectdefs.h wobjectcpp.h; do
    curl -sL "https://raw.githubusercontent.com/woboq/verdigris/master/src/$f" -o "$VERDIGRIS_DIR/$f"
done

# nimqt_paths.nim's `runtime_QMAKE` is an eagerly-evaluated top-level `let`
# that shells out to `qmake` on every program startup, unconditionally, even
# though our code never actually uses the run-time path-resolution branch
# (all our Qt path lookups happen at compile time). Left as-is, every compiled
# binary would refuse to start without QMAKE_PATH set in the environment.
# Turning it into a lazily-called proc means it's simply never invoked.
PATHS_FILE="$NIMQT_DIR/nimqt/nimqt_paths.nim"
if grep -q '^let runtime_QMAKE=block:' "$PATHS_FILE"; then
    echo "Patching nimqt_paths.nim to make runtime_QMAKE lazy..."
    sed -i \
        -e 's/^let runtime_QMAKE=block:/proc runtime_QMAKE(): string =/' \
        -e 's/runtime_QMAKE & /runtime_QMAKE() \& /g' \
        "$PATHS_FILE"
fi

echo "Done."
