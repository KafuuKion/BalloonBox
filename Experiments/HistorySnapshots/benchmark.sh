#!/bin/bash
# Run the same interaction sequence in three fresh processes with matching app assets.
set -eu
if [ "$#" != 4 ]; then
    echo 'usage: bash benchmark.sh /path/to/BalloonBox v5.balloonbox.json ContactPads.usdz /tmp/new-output-directory' >&2
    exit 2
fi
binary=$1
scene=$2
prop=$3
output=$4
mkdir -p "$output"
for policy in none shared encoded; do
    "$binary" --offscreen-history-benchmark "$scene" "$prop" "$policy" "$output/$policy"
done
python3 "$(dirname "$0")/summarize.py" "$output" --binary "$binary" --configuration "${BBOX_BUILD_CONFIGURATION:-unspecified}"
