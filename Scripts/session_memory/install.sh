#!/bin/bash
# Install the per-user reader separately from the receiver and the signed app.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
support="$HOME/Library/Application Support/PersonOS"
runtime="$support/Runtime"
python="$runtime/kristal-0.2.3/bin/python"
label=com.personos.session-memory
plist="$HOME/Library/LaunchAgents/$label.plist"
bin="$HOME/.local/bin/personos-memory"
base="$runtime/session-memory"
domain="gui/$(id -u)"
source Scripts/retrieval-runtime.sh
prepare_retrieval_runtime "$runtime/kristal-0.2.3"
check_retrieval_runtime "$python"
mkdir -p "$base" "$HOME/Library/LaunchAgents" "$HOME/.local/bin" "$support/TiMem/sessions"
if [[ -e "$bin" || -L "$bin" ]]; then
    [[ -L "$bin" && "$(readlink "$bin")" == "$base/current/personos-memory" ]] || {
        echo 'Unrelated personos-memory installation found.' >&2
        exit 1
    }
fi
build=$(mktemp -d "$base/release.XXXXXXXX")
mkdir -p "$build/Mac/Kristal" "$build/Scripts/session_memory" "$build/Scripts/stream_stats"
cp Mac/Kristal/{story_sources,story_media,model_config,local_passages}.py "$build/Mac/Kristal/"
cp Scripts/session_memory/{worker.py,reading.py,maas.py,features.py,previous.py,changes.py,timeline.py,retrieval.py,merge_plan.py,l2.md} "$build/Scripts/session_memory/"
cp Scripts/context_stats.py "$build/Scripts/"
for file in Scripts/stream_stats/*.py; do
    [[ "${file##*/}" == test_* ]] || cp "$file" "$build/Scripts/stream_stats/"
done
nlp="${PERSONOS_NLP_PATH:-$base/current/Scripts/stream_stats}"
if [[ -d "$nlp/jieba-0.42.1.dist-info" ]]; then
    cp -R "$nlp/jieba" "$nlp/jieba-0.42.1.dist-info" "$build/Scripts/stream_stats/"
fi
"$python" -IB "$build/Scripts/session_memory/maas.py" "${1:?Pass the model ID}" "$base/current/Scripts/session_memory/route.json"
cat > "$build/personos-memory" <<'EOF'
#!/bin/bash
set -euo pipefail
umask 077
root="$HOME/Library/Application Support/PersonOS/Runtime"
exec env -i HOME="$HOME" PATH=/usr/bin:/bin LANG=en_US.UTF-8 "$root/kristal-0.2.3/bin/python" -IB "$root/session-memory/current/Scripts/session_memory/worker.py" "$@"
EOF
chmod 700 "$build/personos-memory"
"$python" -IB "$build/Scripts/session_memory/worker.py" --help >/dev/null
"$python" -IB - "$plist.new" "$label" "$base/current/personos-memory" <<'PY'
import pathlib,plistlib,sys
path,name,exe=sys.argv[1:]
pathlib.Path(path).write_bytes(plistlib.dumps(dict(
    Label=name,ProgramArguments=[exe,'run'],RunAtLoad=True,StartInterval=120,
    ProcessType='Background',LowPriorityIO=True,Nice=12,Umask=0o077)))
PY
plutil -lint "$plist.new"
# The current worker resolved its private release on startup. Let it finish
# outstanding requests when only the release, not the launch settings, changed.
reload=true
if launchctl print "$domain/$label" >/dev/null 2>&1; then
    if [[ -z "${2:-}" ]] && cmp -s "$plist.new" "$plist"; then
        reload=false
    else
        launchctl bootout "$domain/$label"
    fi
fi
ln -s "$build" "$build.active"
mv -fh "$build.active" "$base/current"
if [[ ! -L "$bin" ]]; then ln -s "$base/current/personos-memory" "$bin"; fi
mv -f "$plist.new" "$plist"
if [[ "$reload" == true ]]; then
    if [[ -n "${2:-}" ]]; then
        "$bin" adopt "$2" --labels "${3:?Pass the local review cache}"
    fi
    launchctl bootstrap "$domain" "$plist"
elif ! launchctl print "$domain/$label" | grep -q 'state = running'; then
    launchctl kickstart "$domain/$label"
fi
echo "Installed $label"
