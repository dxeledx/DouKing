"""按固定版本准备 HyperDou 和 DouZero 的本地权重。启动应用和日常对局不会联网。"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import shutil
import sys
import tempfile
from urllib.request import urlopen

ENGINE = Path(__file__).resolve().parents[1] / "Engine"
sys.path.insert(0, str(ENGINE))
from model_files import HYPER, DOUZERO

REVISION = "df1e16ebd09de7054aa8a0fac233fa84932fc71f"
BASE = f"https://huggingface.co/ysyms/HyperDou/resolve/{REVISION}"


ZERO_REVISION = "57b3914046c2a0877016b8b8830fd07cf5b0ba08"
ZERO = f"https://huggingface.co/palemoky/douzero-baselines/resolve/{ZERO_REVISION}/checkpoints"


def source_url(name: str) -> str:
    if name in HYPER:
        return f"{BASE}/{name}"
    family, file = name.split("-", 1)
    return f"{ZERO}/{family}/{file}"


def matches(path: Path, digest: str) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest() == digest


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="只校验本地文件，不下载")
    check = parser.parse_args().check
    folder = ENGINE / "weights"
    if not check:
        folder.mkdir(exist_ok=True)
    for name, digest in {**HYPER, **DOUZERO}.items():
        dest = folder / name
        if not matches(dest, digest):
            if check or dest.exists() or dest.is_symlink():
                raise SystemExit(f"缺少权重或校验失败，请核对 {dest}")
            # 不把中断下载的文件当成模型，哈希通过后才安装。
            with tempfile.TemporaryDirectory(dir=folder) as temp:
                candidate = Path(temp) / name
                print(f"下载 {name}", flush=True)
                with urlopen(source_url(name), timeout=120) as response, candidate.open("xb") as out:
                    shutil.copyfileobj(response, out)
                if not matches(candidate, digest):
                    raise SystemExit(f"{name} 下载校验失败")
                candidate.rename(dest)
        print(f"{name} 校验通过")


if __name__ == "__main__":
    main()
