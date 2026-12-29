#!/bin/bash
set -euo pipefail
if [[ $# -ne 1 ]]; then echo "用法：$0 /path/to/Resources/Runtime" >&2; exit 2; fi
project="$(cd "$(dirname "$0")" && pwd)"
venv="${DOUKING_BUILD_VENV:-$project/.venv}"
# 从构建机已有的环境读取文件，跳过 site 初始化，避免把可编辑安装或本机 .pth 一起带走。
"$venv/bin/python" -I -S -B - "$venv" "$1" <<'PY'
import platform
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

if platform.machine() != "arm64" or sys.version_info[:2] != (3, 12) or sys.platform != "darwin":
    raise SystemExit("需要 arm64 macOS 上的 CPython 3.12")
base = Path(sys.base_prefix)
site = Path(sys.argv[1]).resolve() / "lib/python3.12/site-packages"
target = Path(sys.argv[2]).absolute()
target.parent.mkdir(parents=True, exist_ok=True)
marker = ".douking-python312"
if target.is_symlink() or (target.exists() and not (target / marker).is_file() and
                            (not target.is_dir() or any(target.iterdir()))):
    raise SystemExit(f"输出位置并非 DouKing 生成的运行环境：{target}")

# 仅处理临时副本，跳过编译头文件、调试缓存及测试。安装来源元数据可能含构建者的本机路径。
skip = shutil.ignore_patterns("__pycache__", "*.pyc", "*.pyi", ".DS_Store", "tests", "test",
                              "include", "*.a", "*.h", "*.hpp", "RECORD", "direct_url.json")
with tempfile.TemporaryDirectory(prefix=".dk-python-", dir=target.parent) as temp:
    stage = Path(temp) / "Runtime"
    lib = stage / "lib/python3.12"
    packages = lib / "site-packages"
    (stage / "bin").mkdir(parents=True)
    (stage / "lib").mkdir()
    shutil.copy(base / "bin/python3.12", stage / "bin/python3.12")
    shutil.copy(base / "lib/libpython3.12.dylib", stage / "lib")
    stdskip = shutil.ignore_patterns("site-packages", "ensurepip", "idlelib", "tkinter",
                                     "_tkinter*.so", "turtledemo", "config-*", "lib2to3")
    shutil.copytree(base / "lib/python3.12", lib,
                    ignore=lambda d, names: skip(d, names) | stdskip(d, names))
    # uv 会将动态库 ID 和构建变量改为本机安装前缀。使用包内相对 ID，运行时再按实际
    # sys.base_prefix 展开路径，以免发布包依赖构建者主目录或泄漏用户名。
    dylib = stage / "lib/libpython3.12.dylib"
    subprocess.run(["install_name_tool", "-id", "@rpath/libpython3.12.dylib", dylib], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", dylib], check=True)
    for config in lib.glob("_sysconfigdata_*.py"):
        data = config.read_text(encoding="utf-8")
        if str(base) in data:
            config.write_text(data.replace(str(base), "@DOUKING_RUNTIME@") + """
import sys as _sys
build_time_vars = {
    k: v.replace("@DOUKING_RUNTIME@", _sys.base_prefix) if isinstance(v, str) else v
    for k, v in build_time_vars.items()
}
""", encoding="utf-8")
    packages.mkdir()
    # 只携带本地 CPU 推理用到的模块和许可文本，保留 torch/lib 及 NumPy 的原始目录结构。
    for name in ("torch", "numpy", "typing_extensions"):
        src = site / name
        if src.is_dir():
            shutil.copytree(src, packages / name,
                ignore=lambda d, names: skip(d, names) | ({"share", "protoc", "protoc-3.13.0.0"} if name == "torch" else set()))
        else:
            shutil.copy(src.with_suffix(".py"), packages)
        metadata, = site.glob(f"{name}-*.dist-info")
        shutil.copytree(metadata, packages / metadata.name, ignore=skip)
    # torch 的 CPU 调度模块在初始化时也会导入同一 wheel 中的 torchgen。
    shutil.copytree(site / "torchgen", packages / "torchgen", ignore=skip)

    (stage / "launch.py").write_text("""\
import runpy
import sys
from pathlib import Path

# 配合 -I -S -B 运行，路径只取应用内的标准库、推理依赖和同级 Engine。
root = Path(__file__).resolve().parent
lib = root / "lib/python3.12"
engine = root.parent / "Engine"
if Path(sys.base_prefix).resolve() != root or not sys.flags.isolated or not sys.flags.no_site:
    raise SystemExit("需要使用应用内的独立解释器")
sys.path[:] = [str(lib), str(lib / "lib-dynload"), str(lib / "site-packages"), str(engine)]
runpy.run_path(str(engine / "decision.py"), run_name="__main__")
""", encoding="utf-8")
    (stage / marker).write_text(sys.version + "\n", encoding="utf-8")
    previous = Path(temp) / "previous"
    if target.exists():
        target.rename(previous)
    try:
        stage.rename(target)
    except OSError:
        if previous.exists():
            previous.rename(target)
        raise
PY
