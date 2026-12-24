#!/bin/zsh
set -eu
cd "${0:A:h}"
runtime="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.1.14rc1/bin/python"
if [[ ! -x "$runtime" ]]; then
    for candidate in "/Applications/PersonOS.app" "$HOME/Applications/PersonOS.app"; do
        runtime="$candidate/Contents/Resources/Runtime/Archive/bin/python3.11"
        [[ ! -x "$runtime" ]] || break
    done
fi
if [[ ! -x "$runtime" ]]; then
    runtime="$(command -v python3.11 || command -v python3 || true)"
fi
if [[ ! -x "$runtime" ]] || ! "$runtime" -IB -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
    echo "请安装 PersonOS 体验版或 Python 3.11 及更高版本。" >&2
    exit 1
fi
exec "$runtime" -IB wechat_export.py "$@"
