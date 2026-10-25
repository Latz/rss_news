#!/usr/bin/env bash
# Build the InfoDrift release binary (smallest, GUI subsystem, no console).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

nimble build
