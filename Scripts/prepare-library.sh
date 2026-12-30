#!/bin/bash
# The desktop and standalone inbox use identical archive and projection readers.
set -euo pipefail
dest="${1:?Pass an absolute Kristal resource directory}"
cd "$(dirname "$0")/.."

# The signed app and the optional standalone reader use the same sources.
# Only code is copied. The standalone installer owns its separate private route.
session_resources() {
    local root=$1 file
    mkdir -p "$root/Mac/Kristal" "$root/Scripts/session_memory" "$root/Scripts/stream_stats"
    cp Mac/Kristal/{story_sources,story_media,session_readings}.py "$root/Mac/Kristal/"
    cp Mac/Kristal/{archive,search_sources,search_index,local_embeddings,embedding_install}.py "$root/Mac/Kristal/"
    cp Scripts/session_memory/{worker.py,reading.py,maas.py,codex_session.py,features.py,previous.py,changes.py,project_paths.py,project_structure.py,timeline.py,retrieval.py,merge_plan.py,progress.py,l2.md} "$root/Scripts/session_memory/"
    cp Scripts/context_stats.py "$root/Scripts/"
    for file in Scripts/stream_stats/*.py; do
        [[ "${file##*/}" == test_* ]] || cp "$file" "$root/Scripts/stream_stats/"
    done
}

if [[ "${3:-}" == --standalone ]]; then
    session_resources "$dest"
    exit 0
fi

mkdir -p "$dest/timem_kristal"
cp Mac/Kristal/source_activity.py "$dest/"
cp Mac/Kristal/TiMem-LICENSE Mac/Kristal/vision-zh-Hans.json "$dest/"
cp Mac/Kristal/timem_kristal/{__init__,production}.py "$dest/timem_kristal/"
cp Mac/Kristal/{memory-routing.toml,vertical_context.py,stories.py,decision_reviews.py,story_atlas.py,story_evolution.py,reflect_evidence.py,story_reflection.py,local_reflection.py,timem_reflection.py,timem_pursuits.py,timem_directions.py,timem_discovery.py,owner_terms.py,story_index.py,story_media.py,story_sources.py,bridge.py,knowledge.py,knowledge_libraries.py,knowledge_model.py,knowledge_legacy.py,archive.py,timeline_connectors.py,sync_defaults.json,wechat_reader.py,wechat_sync.py} "$dest/"
cp Mac/Kristal/{original_search,search_index,search_sources,search_media,search_wechat,local_embeddings,embedding_install,session_readings}.py "$dest/"
cp Scripts/session_memory/retrieval.py "$dest/"
python3 -ISB Mac/Kristal/session_readings.py > "$dest/session_recipe.json"
if [[ "${3:-}" == --managed ]]; then
    sessions="$(dirname "$dest")/SessionMemory"
    session_resources "$sessions"
    cp Scripts/session_memory/managed.py "$sessions/Scripts/session_memory/"
    cp "$dest/session_recipe.json" "$sessions/Mac/Kristal/"
fi
if [[ -n "${2:-}" ]]; then
    source Scripts/retrieval-runtime.sh
    check_retrieval_runtime "$2" "$dest"
    if [[ "${3:-}" == --managed ]]; then
        "$2" -IB "$sessions/Scripts/session_memory/worker.py" --help >/dev/null
    fi
fi
