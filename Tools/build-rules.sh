#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python="${DOUKING_BUILD_VENV:-$PWD/.venv}/bin/python"
[[ -x "$python" ]] || { echo "请先准备 Python 3.12 环境，详见 README" >&2; exit 1; }
command -v cargo >/dev/null || { echo "请先安装带 cargo 的 Rust 工具链" >&2; exit 1; }
"$python" -I -B -c 'import sys,platform; assert sys.platform=="darwin" and platform.machine()=="arm64" and sys.version_info[:2]==(3,12)'
export PYO3_PYTHON="$python" MACOSX_DEPLOYMENT_TARGET=14.4
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.build/rules}"
# PyO3 扩展由随包解释器加载。用参数分隔符保留有空格的路径，并去掉构建机的源文件绝对路径。
flags=(-C link-arg=-undefined -C link-arg=dynamic_lookup
       "--remap-path-prefix=$HOME=home" "--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo"
       "--remap-path-prefix=$CARGO_TARGET_DIR=target" "--remap-path-prefix=$PWD=DouKing")
export CARGO_ENCODED_RUSTFLAGS="$(IFS=$'\x1f'; echo "${flags[*]}")"
cargo build --manifest-path Engine/Cargo.toml --release --locked --features pyo3/extension-module
mkdir -p .build
stage="$(mktemp -d "$PWD/.build/module.XXXXXX")"
trap 'if [[ -d "$stage" ]]; then /usr/bin/trash "$stage"; fi' EXIT
file="$stage/doudizhu_rs.so"
cp "$CARGO_TARGET_DIR/release/libdoudizhu_rs.dylib" "$file"
install_name_tool -id '@rpath/doudizhu_rs.so' "$file"
codesign --force --sign - "$file"
codesign --verify --strict "$file"
"$python" -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import doudizhu_rs' "$stage"
mv "$file" Engine/doudizhu_rs.so
