#!/bin/bash
set -euo pipefail
dest=${1:?Pass a Kristal resource directory}
cp Mac/Kristal/hub.py "$dest/"
cp Hub/scripts/catalog.py "$dest/hub_catalog.py"
cp Hub/index.json "$dest/hub-index.json"
