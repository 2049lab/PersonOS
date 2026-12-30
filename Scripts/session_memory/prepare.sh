#!/bin/bash
# Stage the standalone CLI without touching a model route, scheduler or user library.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
build="${1:?Pass an absolute worker staging directory}"
source Scripts/retrieval-runtime.sh
mkdir -p "$build/Mac/Kristal" "$build/Scripts/session_memory" "$build/Scripts/stream_stats"
cp Mac/Kristal/{story_sources,story_media,model_config}.py "$build/Mac/Kristal/"
copy_evidence_adapter "$build/Mac/Kristal"
cp Scripts/session_memory/{worker.py,reading.py,maas.py,features.py,previous.py,changes.py,timeline.py,retrieval.py,merge_plan.py,l2.md} "$build/Scripts/session_memory/"
cp Scripts/context_stats.py "$build/Scripts/"
for file in Scripts/stream_stats/*.py; do
    [[ "${file##*/}" == test_* ]] || cp "$file" "$build/Scripts/stream_stats/"
done
