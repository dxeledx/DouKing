# DouKing

**macOS 上的三人斗地主记牌与复盘工具。** 选择一个游戏或投屏窗口，DouKing 会识别本家手牌、底牌、上下家出牌与余量，记录叫分和过牌，并在轮到本人时调用 HyperDou-Max。识别和推理均在本机完成。

[下载 macOS 版](https://github.com/dxeledx/DouKing/releases/latest) · [使用与复盘](docs/guide.md) · [验证记录](docs/validation.md) · [构建说明](#从源码构建) · [MIT 许可](LICENSE)

![DouKing 0.8.3 首页](docs/home.png)

![DouKing 从自绘示例识别 17 张手牌、两次叫分和当前建议](docs/douking.png)

*图中使用仓库附带的[自绘牌桌](Examples/opening.png)。点击首页「体验示例」即可检查识别和叫分，无需连接游戏或授予点击权限。*

## 安装

| 项目 | 要求 |
|---|---|
| 处理器 | Apple Silicon，arm64 |
| 截图与窗口识别 | macOS 14.4 或更高版本 |
| 可选的窗口点击 | macOS 15.2 或更高版本，需要系统允许发送点击，目标窗口须支持鼠标输入 |
| 模型 | 发布包已包含 HyperDou-Max 三份权重、Python、PyTorch、NumPy 和 Rust 规则库。安装后无需单独配置推理环境 |

1. 在 [Releases](https://github.com/dxeledx/DouKing/releases) 下载文件名以 `-macOS-arm64.zip` 结尾的应用包。需要核对文件时，在下载目录执行 `shasum -a 256 DouKing-*-macOS-arm64.zip`，与同一版本的 `SHA256SUMS.txt` 对照。
2. 解压，将 `DouKing.app` 放到固定位置。公开版使用临时签名，未经 Apple 公证。若 macOS 提示无法验证开发者，请先确认来源与校验值，再参阅 [Apple 的打开应用指南](https://support.apple.com/zh-cn/102445)。
3. 先用「导入截图」打开示例，或等「识别预热中」消失后从叫分前开始「选择窗口」。共享范围由 macOS 系统选择器决定。

## 使用

- **手动打牌**。保持「自动操作」关闭即可。右侧显示建议、出牌记录和未出牌计数。按你实际打出的牌推进记录。识别冲突时同时展示画面余量与已记录余量。
- **自动采样**。默认开启，保存关键画面、识别结果与决策。数据保存在 `~/Library/Application Support/DouKing/Samples/`。选中的窗口可能含昵称、头像等个人信息，分享前请检查。可以随时关闭采样，导入图片不进入实局采样。
- **可选的自动操作**。在允许自动化的环境中，点顶部的点击授权状态，先用「测试点击」验证投递，再手动打开「自动操作」。默认使用后台点击，也可以选择纯定向或仅前台。切换窗口、最小化或权限失效时停止。选牌暂未生效会重读牌面。只有核实客户端仍在等同一手时，才会补发一次出牌或过牌。**急停键为 Control + Option + 句号。** 自动操作已开启时，若连续两帧核实 JJ 的蓝色「取消托管」按钮，会尝试解除托管。想让 JJ 继续托管时请关闭自动操作。
- **权限已勾选却未生效**。先检查面板里的版本、路径和点击投递状态。点「重新检测」或「重新打开本版」。仍失效时，可在权限面板明确确认后清理当前应用的旧辅助功能记录，再通过系统开关重新授权。不会修改其他应用或录屏权限。
- **范围**。主要针对 JJ 三人单副牌普通叫分场，支持 0–3 分、常规加倍和部分亮底前加倍界面。不同皮肤、遮挡、延迟、抢地主、癞子等可能影响结果。漏牌后可从当前领出或跟牌恢复决策，前序不全时的建议带有估计成分。请遵守所用平台的规则。

## 0.8.3

- **连接和计时。** 收到有效窗口画面后才进入连线状态。短暂空帧会立即作废旧坐标，恢复后重新核对。闹钟读数不清时会独立检查表盘数字和颜色。
- **解决选好牌却没有提交的问题。** 点击一张王后，客户端可能同时抬起两张。现在按画面核对整组牌，目标完全相符且按钮可用就提交。仍未选中时允许有限重试，迟到的选牌结果仍能生效。
- **补齐跨行出牌。** 按实际字距读取第二行及后续的牌，核对三带一的主体和附件。分开处理头像旁的积分与余牌数，排除变灰底牌下方的花色。
- **增加倒计时保护。** 识别出本家剩余时间时显示秒数。自动操作开启且模型或选牌迟迟没有进展时，可使用已核实的合法动作。跟牌目标一直被遮挡且按钮明确可用时，可能选择不出。生效条件见[使用说明](docs/guide.md#小程序识别与恢复)。
- **核实点击结果。** 仅当两张新画面都能证明同一手牌仍在等候、计时继续下降时，才会补发一次出牌或过牌。叫分和加倍不补发。

## 从源码构建

使用 Apple Silicon Mac、Xcode Command Line Tools、[uv](https://docs.astral.sh/uv/) 和 [Rust](https://www.rust-lang.org/tools/install)。本次构建使用 CPython 3.12.12、Rust 1.91.1、PyTorch 2.10.0、NumPy 2.4.2 和 typing-extensions 4.15.0。

```bash
git clone https://github.com/dxeledx/DouKing.git
cd DouKing
./Tools/prepare.sh
./build.sh --release
```

准备脚本在仓库内创建 `.venv`，安装 Python 依赖，获取并校验固定版本的模型权重，再按 `Engine/Cargo.lock` 编译规则扩展。已有独立的 uv Python 3.12 环境时，可使用 `DOUKING_BUILD_VENV` 指定其绝对路径，脚本不会向这个环境安装依赖。

| 命令 | 产物 |
|---|---|
| `./build.sh --release` | 在 `dist/` 生成公开版 ZIP，应用标识为 `io.github.dxeledx.douking`。无需开发证书，不替换本机应用。更换构建后 macOS 可能要求重新授权 |
| `./build.sh` | 在仓库根目录构建本机版 `DouKing.app`，标识为 `local.douking.reader`。需要有效的 Apple Development 证书，多个身份时可设置 `DOUKING_SIGN_IDENTITY`。不兼容的签名不会覆盖原版 |

两个版本独立授权。工程内的 DouKing.app 若是明确指向 `/Applications/DouKing.app` 的软链，本机签名更新会保留软链并替换实际安装位置。在同一台机器上长期使用时，建议固定一种版本和安装路径。系统最终决定是否保留授权。

## 离线验证

将下方路径换成安装好的应用路径。回放按文件名顺序读取采样图片，不发送鼠标事件，也不会写入对局记录。

```bash
BIN="/Applications/DouKing.app/Contents/MacOS/DouKing"
"$BIN" --read Examples/opening.png
"$BIN" --replay Examples
"$BIN" --check-control
```

示例手牌应为 `2 2 A J J J 10 9 9 9 8 7 7 6 5 4 4`。终端诊断的授权归属可能受启动方式影响，实际自动操作以应用里「权限」的检查结果为准。完整采样格式、回放命令和局面校正见[使用说明](docs/guide.md)。

## 项目与许可

| 目录 | 内容 |
|---|---|
| [Sources](Sources) | SwiftUI 界面、窗口采集、图像识别、牌局跟踪、输入核验和离线回放 |
| [Engine](Engine) | 本地决策适配、HyperDou Python 源码和 Rust 规则库源码 |
| [Tools](Tools) | 构建准备、权重校验及本地采样索引导出 |

DouKing 自有代码以 [MIT](LICENSE) 发布。感谢 [HyperDou](https://github.com/ysyms/HyperDou)、[模型权重](https://huggingface.co/ysyms/HyperDou)及[参考实现](docs/guide.md#识别实现参考)。各组件保留自己的版权与许可，见[第三方说明](Licenses/README.md)。项目与游戏运营方及模型作者没有官方合作关系。
