#!/bin/bash
# Install immutable, checksum-verified artifacts without downloading any personal data.
set -euo pipefail
umask 077
[[ $(uname -m) == arm64 && $(uname -s) == Darwin ]] || { echo 'Requires Apple silicon.' >&2; exit 1; }
runtime="$HOME/Library/Application Support/PersonOS/Runtime"
dest="$runtime/qwen3-embedding-0.6b-q8-b13800"
mkdir -p "$runtime"
if [[ -d "$dest" ]]; then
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
