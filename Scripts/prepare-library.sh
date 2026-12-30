#!/bin/bash
# The desktop and standalone inbox use identical archive and projection readers.
set -euo pipefail
dest="${1:?Pass an absolute Kristal resource directory}"
cd "$(dirname "$0")/.."
source Scripts/retrieval-runtime.sh
copy_evidence_adapter "$dest"
mkdir -p "$dest/timem_kristal" "$dest/embedding_providers"
cp Mac/Kristal/embedding_providers/*.py "$dest/embedding_providers/"
cp Mac/Kristal/embeddings.example.json "$dest/"
cp Mac/Kristal/TiMem-LICENSE Mac/Kristal/vision-zh-Hans.json "$dest/"
cp -R Mac/Resources/Attribution.bundle "$dest/"
cp Mac/Kristal/timem_kristal/{__init__,production}.py "$dest/timem_kristal/"
cp Mac/Kristal/{memory-routing.toml,vertical_context.py,stories.py,decision_reviews.py,memory_conclusions.py,story_atlas.py,story_evolution.py,reflect_evidence.py,story_reflection.py,local_reflection.py,timem_reflection.py,timem_pursuits.py,timem_directions.py,timem_discovery.py,owner_terms.py,story_index.py,story_media.py,story_sources.py,bridge.py,knowledge.py,knowledge_libraries.py,knowledge_model.py,knowledge_legacy.py,archive.py,sync_defaults.json,memory_attribution.py,attribution_review.py,person_sources.py,person_profiles.py} "$dest/"

cp Hub/connectors/weflow/worker/{wechat_reader,wechat_sync}.py "$dest/"
/bin/bash Scripts/prepare-market.sh "$dest"
/bin/bash Scripts/prepare-private-hub.sh "$dest"
cp Mac/Kristal/{original_search,search_index,search_sources,search_media,search_wechat,local_embeddings,session_readings,timeline_connectors}.py "$dest/"
cp Scripts/session_memory/retrieval.py "$dest/"
python3 -ISB Mac/Kristal/session_readings.py > "$dest/session_recipe.json"
if [[ -n "${2:-}" ]]; then
    check_retrieval_runtime "$2" "$dest"
fi
