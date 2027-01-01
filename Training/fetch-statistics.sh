#!/bin/bash
# Fetch what Training/statistics.cc made for this version of the dictionary: Training/fetch-statistics.sh <output>
set -euo pipefail
read -r tag sha256 < "$(dirname "$0")/../STATISTICS"
echo "$sha256  $1" | sha256sum --check --status 2>/dev/null && exit
curl -fsSL --retry 3 -o "$1" "https://github.com/nasa9084/syrinx/releases/download/$tag/sentences.statistics"
echo "$sha256  $1" | sha256sum --check --quiet
