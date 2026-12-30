#!/bin/bash
# Install immutable, checksum-verified artifacts without downloading any personal data.
set -euo pipefail
umask 077
if [[ $# != 0 && $# != 2 ]]; then
    echo "Usage: $0 [python staged-kristal-directory]" >&2
    exit 2
fi
support="$HOME/Library/Application Support/PersonOS"
runtime="$support/Runtime"
profile="$runtime/embeddings.json"
if [[ -L "$runtime" || -L "$profile" ]]; then
    echo 'Expected a local embedding configuration without symbolic links.' >&2
    exit 1
fi

# An explicit selection never requests the default artifacts, even on a configuration error.
if [[ -e "$profile" ]]; then
    python="${1:-$(command -v python3.11 || command -v python3)}"
    lib="${2:-$(dirname "$0")/../Mac/Kristal}"
    "$python" -ISB - "$lib" "$support" <<'PY'
from pathlib import Path
import sys

sys.path.insert(0, str(Path(sys.argv[1]).resolve()))
from local_embeddings import LocalEmbeddings

encoder = LocalEmbeddings(Path(sys.argv[2]))
if encoder.configuration_error or getattr(encoder, "default", False):
    raise SystemExit("Invalid or changed Runtime/embeddings.json. Check the embedding provider settings.")
if encoder.provider == "none":
    print("Text-only retrieval selected.")
elif not encoder.verify():
    raise SystemExit("Check the configured GGUF file, its SHA-256 and the local llama-server installation.")
else:
    print("Verified the configured local embedding provider.")
PY
    exit 0
fi

[[ $(uname -m) == arm64 && $(uname -s) == Darwin ]] || { echo 'The default model requires Apple silicon.' >&2; exit 1; }
dest="$runtime/qwen3-embedding-0.6b-q8-b13800"
[[ ! -L "$dest" ]] || { echo 'Unexpected model directory link.' >&2; exit 1; }
mkdir -p "$runtime"
if [[ -d "$dest" ]]; then
    for name in model.gguf llama llama/llama-server SHA256SUMS; do
        [[ ! -L "$dest/$name" ]] || { echo 'Unexpected embedding artifact link.' >&2; exit 1; }
    done
    (cd "$dest" && shasum -a 256 --quiet -c SHA256SUMS)
    exit 0
fi
work=$(mktemp -d "$runtime/.embedding.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
fetch() {
    local name=$1 url=$2 digest=$3
    if [[ -n "${PERSONOS_ARTIFACT_CACHE:-}" && -f "$PERSONOS_ARTIFACT_CACHE/$name" ]]; then
        cp "$PERSONOS_ARTIFACT_CACHE/$name" "$name"
    else
        curl --proto '=https' --proto-redir '=https' -fLSs --connect-timeout 15 --retry 2 --max-time 900 "$url" -o "$name"
    fi
    printf '%s  %s\n' "$digest" "$name" | shasum -a 256 -c -
}
fetch llama.tar.gz https://github.com/ggml-org/llama.cpp/releases/download/b13800/llama-b13800-bin-macos-arm64.tar.gz e161a1fbccdbb485384f97a6fde84aeff79f9de22802e675d36a60fc8f32c971
fetch model.gguf https://huggingface.co/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/370f27d7550e0def9b39c1f16d3fbaa13aa67728/Qwen3-Embedding-0.6B-Q8_0.gguf 06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439
mkdir -p release/llama
tar -xzf llama.tar.gz --strip-components=1 -C release/llama
mv model.gguf release/
cd release
./llama/llama-server --version
shasum -a 256 model.gguf llama/llama-server llama/*.dylib > SHA256SUMS
mv "$work/release" "$dest"
