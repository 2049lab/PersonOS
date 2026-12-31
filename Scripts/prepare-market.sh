#!/bin/bash
set -euo pipefail
dest=${1:?Pass a Kristal resource directory}
cp Mac/Kristal/hub.py "$dest/"
cp Hub/scripts/catalog.py "$dest/hub_catalog.py"
cp Hub/index.json "$dest/hub-index.json"
python3 -IB Hub/scripts/package.py --output "$dest/AgentPackages" cursor trae copilot >/dev/null
