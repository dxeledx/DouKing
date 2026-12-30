# DouKing

**macOS 上的三人斗地主记牌与复盘工具。** 选择游戏、模拟器或投屏窗口。DouKing 识别手牌、底牌、上下家出牌与余量，分开记录叫分、叫抢、加倍和过牌。轮到本人时可选择 HyperDou-Max、HyperDou-Net 或 DouZero 计算建议。识别和推理均在本机完成。

[下载 macOS 版](https://github.com/dxeledx/DouKing/releases/latest) · [使用与复盘](docs/guide.md) · [验证记录](docs/validation.md) · [构建说明](#从源码构建) · [MIT 许可](LICENSE)

![DouKing 首页](docs/home.png)

![DouKing 从自绘示例识别 17 张手牌、两次叫分和当前建议](docs/douking.png)

*图中使用仓库附带的[自绘牌桌](Examples/opening.png)。点击首页「体验示例」即可检查识别和叫分，无需连接游戏或授予点击权限。*

## 安装

| 项目 | 要求 |
|---|---|
| 处理器 | Apple Silicon，arm64 |
| 截图与窗口识别 | macOS 14.4 或更高版本 |
| 可选的窗口点击 | macOS 15.2 或更高版本，需要系统允许发送点击，目标窗口须支持鼠标输入 |
| 模型 | 发布包已包含 HyperDou 三份权重、DouZero 两组各三席权重、Python、PyTorch、NumPy 和 Rust 规则库。安装后无需单独配置推理环境 |

1. 在 [Releases](https://github.com/dxeledx/DouKing/releases) 下载文件名以 `-macOS-arm64.zip` 结尾的应用包。需要核对文件时，在下载目录执行 `shasum -a 256 DouKing-*-macOS-arm64.zip`，与同一版本的 `SHA256SUMS.txt` 对照。
2. 解压，将 `DouKing.app` 放到固定位置。公开版使用临时签名，未经 Apple 公证。若 macOS 提示无法验证开发者，请先确认来源与校验值，再参阅 [Apple 的打开应用指南](https://support.apple.com/zh-cn/102445)。
3. 先用「导入截图」打开示例，或等「识别预热中」消失后从叫分或叫抢前开始「选择窗口」。共享范围由 macOS 系统选择器决定。

## 使用

- **手动打牌**。保持「自动操作」关闭即可。右侧显示建议、出牌记录和未出牌计数。按你实际打出的牌推进记录。识别冲突时同时展示画面余量与已记录余量。
- **自动采样**。默认开启，保存关键画面、识别结果与决策。数据保存在 `~/Library/Application Support/DouKing/Samples/`。选中的窗口可能含昵称、头像等个人信息，分享前请检查。可以随时关闭采样，导入图片不进入实局采样。
- **可选的自动操作**。在允许自动化的环境中，点顶部的点击授权状态，先用「测试点击」验证投递，再手动打开「自动操作」。默认使用后台点击，也可以选择纯定向或仅前台。切换窗口、最小化或权限失效时停止。选牌暂未生效会重读牌面。只有核实客户端仍在等同一手时，才会补发一次出牌或过牌。**急停键为 Control + Option + 句号。** 自动操作已开启时，若连续两帧核实 JJ 的蓝色「取消托管」按钮，会尝试解除托管。想让 JJ 继续托管时请关闭自动操作。
- **权限已勾选却未生效**。先检查面板里的版本、路径和点击投递状态。点「重新检测」或「重新打开本版」。仍失效时，可在权限面板明确确认后清理当前应用的旧辅助功能记录，再通过系统开关重新授权。不会修改其他应用或录屏权限。
- **适用范围**。按三人、单副 54 张、我 → 右家 → 左家轮转处理。支持程度取决于实际布局、玩法和输入方式。请遵守所在平台的规则。

## 0.10.0 续盘、战绩与模型

- 点首页或右侧的模型名切换出牌策略。界面默认使用 **HyperDou-Max · 胜率**，原得分版可随时切回。其他选项有 HyperDou-Net、DouZero 胜率版和得分版。叫分、叫抢和普通加倍都由 HyperDou 处理。
- **自动续盘**和**自动操作**单独开启。在允许使用的场次，先用「续盘设置」试识别。确认下一局可能消耗的游戏豆后再开启。内置方式识别常用结算按钮，也可录制专用图案和步骤。只有确认进入新牌局才计一次续盘。
- 点「战绩」按连线、续盘、身份或模型筛选，查看逐局输赢、已读欢乐豆变化和提交回读，也可导出 CSV。胜率只统计已确认胜负的对局。
- 牌桌上的**估算胜率**取自 DouZero WP 对本方所选动作的估值。对手行动时保留「上手估计」。欢乐风格牌桌可显示已核对的底分、倍数与余额。缺少证据时不填结算分。
- 选牌时重新核验按钮、手牌和剩余时间。自动操作遇到主模型等待过久时，独立的 DouZero WP 进程会同时计算。仅采纳同一回合先返回的合法建议，发出前仍要核对新画面。
- [续盘和战绩设置](docs/guide.md#续盘和战绩) · [模型说明](docs/guide.md#决策模型) · [实局复盘及离线评测](docs/validation.md)

## 轮次与出牌

- 欢乐风格牌桌分别检查左右两侧的金色和紫色倒计时，避开橙色头像、积分和剩牌警灯。画面上的行动者用于提示，实际操作仍须核对牌史、按钮和手牌。
- 对方刚出牌时，程序可以用真实牌列和减牌数修正刚刚推断的过牌。跨轮残留的「不出」气泡不会直接算成本轮的新动作。
- 多张选牌显示已选张数。客户端联动多选时会指出正在取消哪一张。过牌后可区分「要不起」「模型选择」和倒计时保护。
- 详见[两局回放与点击验证](docs/validation.md#091-左右家轮次和选牌回读)。

## 多窗口与漏牌恢复

| 牌桌或玩法 | 如何使用 |
|---|---|
| JJ 普通三人场 | 自动读 0–3 分、依次加倍、部分翻底前加倍界面及逐手动作 |
| 腾讯欢乐斗地主经典场 | 读叫地主、抢地主、同时加倍、头像内侧余牌和嵌入记牌器的三张底牌。自动操作只选择普通选项 |
| 模拟器和投屏 | 对称黑边自动裁去。有工具条或侧栏时，在「玩法与布局」框选整桌，按需保存具名配置。只有支持 Mac 鼠标事件的窗口才能接收点击 |
| 固定地主、不洗牌 | 可选「只接管出牌」。不洗牌限普通牌型与相同轮转，使用通用模型 |
| 单癞子 | 选择本局癞子点数，查看可组牌型、要拿的牌和替代点数。只作规则参考，关闭自动操作 |

**快速过牌后又轮到自己**时，程序先核对两张新画面，检查手牌和余量变化。能补齐整轮就保留完整历史，跨度太大时从当前要压的牌继续。无法确认的点数仍标为未知。长倒计时会给模型保留搜索时间。倒计时过短且模型或选牌没有进展时，尝试执行能通过规则校验的保护动作。

[Max](https://huggingface.co/ysyms/HyperDou) 的叫分与顺序加倍策略用于估算二选一叫抢和同时加倍。确定地主后按实际公开牌局出牌。程序不点明牌、超级加倍、购买或报名入口。未验证的特殊模式、遮挡、延迟和计时器误读仍可能导致错过操作。详见[版本验证](docs/validation.md)和[玩法说明](docs/guide.md#玩法与布局)。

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

[同牌离线评测](docs/validation.md#同牌离线评测)使用 [Tools/compare_models.py](Tools/compare_models.py) 在相同发牌上轮换座位。模拟结果不计入本机实战战绩。

## 项目与许可

| 目录 | 内容 |
|---|---|
| [Sources](Sources) | SwiftUI 界面、窗口采集、图像识别、牌局跟踪、输入核验和离线回放 |
| [Engine](Engine) | 本地决策适配、HyperDou 和 DouZero 的 Python 推理、Rust 规则库源码 |
| [Tools](Tools) | 构建准备、权重校验及本地采样索引导出 |

DouKing 自有代码以 [MIT](LICENSE) 发布。感谢 [HyperDou](https://github.com/ysyms/HyperDou)、[DouZero](https://github.com/kwai/DouZero) 及[参考实现](docs/guide.md#识别实现参考)。各组件保留自己的版权与许可，见[第三方说明](Licenses/README.md)。项目与游戏运营方及模型作者没有官方合作关系。
