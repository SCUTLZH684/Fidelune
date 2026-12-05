#!/usr/bin/env bash
set -euo pipefail

work_dir="${1:?Pass the CI work directory}"

command -v ffmpeg >/dev/null || brew install ffmpeg
python3 -m unittest discover -s tools -v
python3 tools/generate_fixtures.py --out "$work_dir/fixtures-p1t3"
ditto -c -k --keepParent "$work_dir/fixtures-p1t3" "$work_dir/fixtures-p1t3.zip"
