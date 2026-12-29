#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# 默认在本仓库建立独立环境。显式提供环境时只读依赖，不更改调用者的版本。
if [[ -z "${DOUKING_BUILD_VENV:-}" ]]; then
    if [[ ! -x .venv/bin/python ]]; then uv venv --managed-python --python 3.12.12 .venv; fi
    uv pip install --python .venv/bin/python 'numpy==2.4.2' 'torch==2.10.0' 'typing-extensions==4.15.0'
    export DOUKING_BUILD_VENV="$PWD/.venv"
fi
python="$DOUKING_BUILD_VENV/bin/python"
"$python" -I -B -c 'import sys,platform,importlib.metadata as m
assert sys.platform=="darwin" and platform.machine()=="arm64" and sys.version_info[:2]==(3,12)
for p in ("torch","numpy","typing-extensions"): print(p,m.version(p))'
"$python" -I -B Tools/weights.py
./Tools/build-rules.sh
