#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 "$ROOT/Source/FetchSources.py"
python3 -m venv "$ROOT/EngineTools"
"$ROOT/EngineTools/bin/python3" -m pip install --disable-pip-version-check cmake==3.31.6 ninja==1.11.1.4 meson==1.7.2
"$ROOT/EngineTools/bin/python3" "$ROOT/Source/BuildEngines.py"
