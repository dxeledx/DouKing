# 组件来源和再分发说明

DouKing 自有代码采用 MIT 许可。第三方组件保留各自的许可与版权声明。完整源代码见 [dxeledx/DouKing](https://github.com/dxeledx/DouKing)。

| 组件 | 来源与许可位置 |
|---|---|
| HyperDou-Max 引擎和 Rust 规则库 | [ysyms/HyperDou 固定版本](https://github.com/ysyms/HyperDou/tree/3fb4eb91e401f375e9550fdd7de6428371aa7f7e)，MIT，见 `Engine/LICENSE`。DouKing 修改了 `max_player.py`、`pub_mmd_dls.py` 和 `player.py` 的角色及历史重放处理，并在 `Engine/src/lib.rs` 中为两个规则环境增加了同步恢复公开局面的入口。仓库保留 Rust 源码与 Cargo.lock |
| DouZero 出牌模型 | 参考 [快手 DouZero](https://github.com/kwai/DouZero) 的特征顺序及网络结构，DouKing 重新实现了公开牌史编码、三席映射与本地批量评分。六份原始权重来自 [DouZero WP 和 ADP 镜像](https://huggingface.co/palemoky/douzero-baselines/tree/57b3914046c2a0877016b8b8830fd07cf5b0ba08/checkpoints)，按固定版本校验。适用 [Apache-2.0](DouZero-Apache-2.0.txt) |
| 三份 HyperDou 权重 | [ysyms/HyperDou 模型仓库](https://huggingface.co/ysyms/HyperDou/tree/df1e16ebd09de7054aa8a0fac233fa84932fc71f)，模型卡标注 MIT。发布应用携带经 SHA-256 校验的原始权重，源码构建时单独获取 |
| Rust 1.91.1 标准库与依赖 | [标准库版权说明](rust/COPYRIGHT-library.html) 和 [依赖版权说明](rust/crates.txt)。多重可选许可的依赖优先使用 MIT，适用的附加条款已保留 |
| CPython 3.12.12 | 使用 [python-build-standalone 20260127](https://github.com/astral-sh/python-build-standalone/tree/e2fd960277ce9541dea04c17cb4fc2e51165b5d8) 的 Apple Silicon 运行时。见 [解释器及相关组件的许可](python/)，应用内另含 `Runtime/lib/python3.12/LICENSE.txt`。打包调整动态库标识和解释器运行路径，省去开发和测试文件 |
| PyTorch 2.10.0、NumPy 2.4.2、typing-extensions 4.15.0 | 发布应用内 `Contents/Resources/Runtime/lib/python3.12/site-packages/` 下各自 `*.dist-info/licenses/` 保留上游许可及第三方说明。源码仓库不打包这些 Python 发行物 |

项目独立开发，与游戏运营方及模型作者没有官方合作关系。请在有权使用的环境中测试。
