#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
public=0
case "${1:-}" in
    --release) public=1 ;;
    "") ;;
    *) echo '用法：./build.sh [--release]' >&2; exit 2 ;;
esac
if (( $# > 1 )); then echo '构建参数过多' >&2; exit 2; fi
if [[ -z "${DOUKING_BUILD_VENV:-}" && ! -x .venv/bin/python && -x ../AutoDou/.venv/bin/python ]]; then
    export DOUKING_BUILD_VENV="$PWD/../AutoDou/.venv"
fi
# macOS 用指定要求（DR）识别更新，临时签名会把单次构建的哈希写进 DR。
# 默认构建只使用钥匙串已有的开发签名。公开包单独生成，绝不能覆盖本机签名版。
identity="${DOUKING_SIGN_IDENTITY:-}"
if (( public )); then
    identity="-"
elif [[ -z "$identity" ]]; then
    candidates="$(/usr/bin/security find-identity -v -p codesigning | /usr/bin/awk '/"Apple Development: / {print $2}')"
    if [[ -z "$candidates" || "$candidates" == *$'\n'* ]]; then
        echo "请用 DOUKING_SIGN_IDENTITY 指定本机用于 DouKing 的有效 Apple 开发证书" >&2
        exit 1
    fi
    identity="$candidates"
fi
if [[ "$identity" == "-" && "$public" == 0 ]]; then
    echo "临时签名无法保持更新身份，已保留原版应用" >&2
    exit 1
fi
python="${DOUKING_BUILD_VENV:-$PWD/.venv}/bin/python"
if [[ ! -x "$python" || ! -f Engine/doudizhu_rs.so ]]; then
    echo "请先执行 ./Tools/prepare.sh 准备 Python 与 Rust 引擎" >&2
    exit 1
fi
"$python" -I -B Tools/weights.py --check
get_requirement() {
    /usr/bin/codesign -d -r- "$1" 2>&1 | /usr/bin/sed -n 's/^designated => //p'
}
# 先构建独立副本并校验签名，编译失败时保留现有的可运行版本。
stage="$(mktemp -d "$PWD/.douking.XXXXXX")"
trap 'if [[ -d "$stage" ]]; then /usr/bin/trash "$stage"; fi' EXIT
app="$stage/DouKing.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res/Engine"
cp Info.plist "$app/Contents/"
if (( public )); then
    /usr/bin/plutil -replace CFBundleIdentifier -string io.github.dxeledx.douking "$app/Contents/Info.plist"
fi
cp Resources/DouKing.icns Examples/opening.png "$res/"
cp LICENSE "$res/"
cp -R Licenses "$res/"
xcrun swiftc -O -j 2 -swift-version 5 -target arm64-apple-macos14.4 Sources/*.swift -o "$app/Contents/MacOS/DouKing"
cp Engine/{decision.py,douzero.py,model_files.py,doudizhu_rs.so,LICENSE} "$res/Engine/"
mkdir "$res/Engine/hyperdou"
cp Engine/hyperdou/*.py "$res/Engine/hyperdou/"
mkdir "$res/Engine/weights"
cp Engine/weights/{hyperdou_net_v1.0_bf16,search_value_v1.0,yomi_ftt_v1.0}.pt "$res/Engine/weights/"
cp Engine/weights/douzero_{WP,ADP}-{landlord,landlord_down,landlord_up}.ckpt "$res/Engine/weights/"
./bundle-engine.sh "$res/Runtime"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
if (( public )); then
    # 与本地安装版的签名和标识分开，发布时不包含个人开发证书或 Finder 附加属性。
    codesign --verify -R='identifier "io.github.dxeledx.douking"' "$app"
    version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
    archive="DouKing-v$version-macOS-arm64.zip"
    mkdir -p dist
    /usr/bin/ditto -c -k --keepParent --norsrc --noextattr --noqtn "$app" "$stage/$archive"
    mv "$stage/$archive" "dist/$archive"
    mv "$app" "$stage/Public.bundle-backup"
    (cd dist && shasum -a 256 "$archive")
    exit 0
fi
identity_rule='identifier "local.douking.reader" and anchor apple generic'
codesign --verify -R="$identity_rule" "$app"
new_dr="$(get_requirement "$app")"
if [[ -z "$new_dr" || "$new_dr" == *cdhash* ]]; then
    echo "新版本缺少稳定签名，停止替换" >&2
    exit 1
fi
# 安装到「应用程序」后可在工程内保留同名软链。更新应替换实际安装位置，
# 不能把软链改回第二份同名应用，否则系统设置和 Dock 可能指向不同副本。
target="$PWD/DouKing.app"
if [[ -L "$target" ]]; then
    if [[ "$(readlink "$target")" != "/Applications/DouKing.app" ]]; then
        echo "无法确认 DouKing.app 所指的安装位置，已保留原版" >&2
        exit 1
    fi
    target="/Applications/DouKing.app"
fi
if [[ -d "$target" ]]; then
    # 原临时签名只允许一次迁移。签名失效、应用损坏或标识不符时不覆盖旧版。
    codesign --verify --strict -R='identifier "local.douking.reader"' "$target"
    old_info="$(/usr/bin/codesign -dv "$target" 2>&1)"
    if ! grep -q '^Signature=adhoc$' <<<"$old_info"; then
        codesign --verify -R="$identity_rule" "$target"
        # 双向验证可以发现换团队、错用证书或意外改变标识的问题。失败时保留原来的可执行文件。
        old_dr="$(get_requirement "$target")"
        if [[ -z "$old_dr" ]] || ! codesign --verify -R="$old_dr" "$app" ||
            ! codesign --verify -R="$new_dr" "$target"; then
            echo "签名与已安装的 DouKing 不兼容，已保留原版" >&2
            exit 1
        fi
    fi
fi
# 将旧副本保留到废纸篓，以便必要时恢复。
if [[ -e "$target" ]]; then mv "$target" "$stage/Previous.bundle-backup"; fi
if ! mv "$app" "$target"; then
    if [[ -d "$stage/Previous.bundle-backup" ]]; then mv "$stage/Previous.bundle-backup" "$target"; fi
    exit 1
fi
du -sh "$target"
