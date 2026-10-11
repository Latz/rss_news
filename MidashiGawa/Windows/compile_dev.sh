#!/usr/bin/env bash
# Build the Midashigawa debug binary (with console output).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

nimble debug
