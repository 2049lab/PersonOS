#!/bin/bash
# Stage the opt-in offline publisher separately from the app. Never run an inference job here.
set -euo pipefail
umask 077
runtime="$HOME/Library/Application Support/PersonOS/Runtime"
target="${1:?Pass a new staging directory under the PersonOS Runtime directory}"
python="$runtime/kristal-0.2.3/bin/python"
[[ "$(dirname "$target")" == "$runtime" && ! -e "$target" ]]
cd "$(dirname "$0")/.."
source Scripts/retrieval-runtime.sh
check_retrieval_packages "$python"
site="$target/site"
mkdir "$target" "$site" "$site/timem_kristal"
cp Mac/Kristal/TiMem-LICENSE "$site/"
copy_evidence_adapter "$site"
cp Mac/Kristal/timem_kristal/*.py "$site/timem_kristal/"
cp Mac/Kristal/{memory_*.py,model_config.py,local_reflection.py,timem_reflection.py,timem_pursuits.py,memory-routing.toml,vertical_context.py,story_media.py,story_sources.py} "$site/"
for command in run consolidate; do
    entry=memory_production
    if [[ "$command" == consolidate ]]; then entry=memory_pipeline; fi
    cat > "$target/$command" <<EOF
#!/bin/bash
set -eu
umask 077
cd "\$(dirname "\$0")"
exec env -i HOME="\$HOME" LANG=en_US.UTF-8 PATH="/usr/bin:/bin" \${PERSONOS_MODEL_CONFIG+"PERSONOS_MODEL_CONFIG=\$PERSONOS_MODEL_CONFIG"} ../kristal-0.2.3/bin/python -IBu site/$entry.py "\$@"
EOF
    chmod 700 "$target/$command"
done
(cd "$site" && "$python" -IB -c 'import sys; sys.path.insert(0, "."); import evidence_adapter, memory_pipeline, memory_production')
