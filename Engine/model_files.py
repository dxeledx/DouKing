"""发布包和离线推理共用的固定权重清单。运行中没有网络下载路径。"""
from __future__ import annotations

import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent / "weights"
HYPER = {
    "hyperdou_net_v1.0_bf16.pt": "1d83b2e712c660ac5bacb5602fb879327f90e38f343d007ed433382817e7a672",
    "yomi_ftt_v1.0.pt": "905db1a8ef48b16fa4822749e3807861d88f6261731b51a32ba5b24fd9d57315",
    "search_value_v1.0.pt": "df3031a1d7da58edae4a31d4ae4f9c04bc14557e4484bc246d442a54449fc3e5",
}
DOUZERO = {
    "douzero_WP-landlord.ckpt": "132e26479fcb69f457ddbf1ad32a7bdc3aa73cde80a28cc91f29a62c6075955a",
    "douzero_WP-landlord_down.ckpt": "964720faf583f4905662c94aaf73b1a97352b76ae3686fcc949beabbacdd95d1",
    "douzero_WP-landlord_up.ckpt": "b849ea518e66f088d635d3a29956da880f7b5ca89fabc5f70fc356c106ca6a15",
    "douzero_ADP-landlord.ckpt": "6f2971813495e9c509cbd4a101213c49587472942fa0f018d04c139a6a647c2d",
    "douzero_ADP-landlord_down.ckpt": "c173dbe30258f19b6392c30ab1e330b6b3090bbd9ccdc89a9b18123a6ab6e2d9",
    "douzero_ADP-landlord_up.ckpt": "7fb7c495ff095db2ddadd8f9f8fd53cad840211578dabc83bbcc8d75085f843e",
}


def checked(name: str) -> Path:
    expected = HYPER.get(name) or DOUZERO[name]
    path = ROOT / name
    if not path.is_file() or path.is_symlink():
        raise FileNotFoundError(name)
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != expected:
            raise ValueError(name)
    return path
