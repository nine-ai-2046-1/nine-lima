#!/usr/bin/env bash
set -euo pipefail
dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "$dir/test-start-vm.sh"
bash "$dir/test-proxy-path.sh"
