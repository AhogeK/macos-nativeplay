#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec build/PS5Stream.app/Contents/MacOS/PS5Stream \
  --host "${PS5_HOST:-192.168.5.224}" \
  --hdr \
  --capture-frames "$HOME/Movies/PS5Enhancement/hdr10" \
  --capture-count 120 \
  --capture-exit \
  --seconds 120
