#!/bin/bash
# Run the same synthetic evidence contracts on Linux, macOS and the full Mac check.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source Scripts/retrieval-runtime.sh
if [[ $# -gt 1 || ( $# == 1 && ( "$1" != /* || ! -x "$1" ) ) ]]; then
    echo "Usage: Tests/retrieval.sh [absolute-path-to-prepared-python]" >&2
    exit 2
fi
bash Scripts/prepare-hub.sh
mkdir -p .build
if [[ $# == 1 ]]; then
    python="$1"
else
    runtime="$PWD/.build/retrieval-tests"
    base=$(command -v python3.11 || command -v python3)
    "$base" -IB -c 'import sys; sys.version_info >= (3, 11) or sys.exit("Use Python 3.11 or newer.")'
    prepare_retrieval_runtime "$runtime" "$base"
    python="$runtime/bin/python"
fi
run=$(mktemp -d "$PWD/.build/retrieval.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
mkdir -p "$run"/{library,media,home,tmp}
# No credentials, model routes, user site, local services or desktop data.
isolated=(env -i HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/"
          PERSONOS_HOME="$run/library" PERSONOS_MEDIA="$run/media" PATH=/usr/bin:/bin)
"${isolated[@]}" /bin/bash -eu -c 'source Scripts/retrieval-runtime.sh; check_retrieval_runtime "$1"' _ "$python"
for suite in Tests/test_{archive,evidence_adapter,local_retrieval,session_ranking,retrieval_quality,context_intent}.py \
             Tests/test_{embedding_providers,search_sources,search_media,search_wechat,session_recipe_compatibility}.py \
             Scripts/context_eval/test_{lab,facets,consumer}.py; do
    echo "Testing $suite"
    "${isolated[@]}" "$python" -IB "$suite"
done
