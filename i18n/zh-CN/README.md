# Pacific Together（太平洋驾驶联机模组）

**语言 / Language:** [English](../../README.md) | [Русский](../ru/README.md) | **简体中文**

Pacific Together 为《太平洋驾驶》（*Pacific Drive*）提供 **2–4 人在线联机合作**。与好友共用一辆旅行车，随时轮流驾驶，从车库一起出发驶入奥林匹克隔离区——既可以从序章重新开荒，也可以直接载入主机现有存档。

**预览版 0.9.8.5** · Windows · 支持 Steam 版 *Pacific Drive* v1.15.0（build 21896301）。网络协议 **14**，房间内所有玩家需使用相同版本的模组。

## 联机功能

- **轮流驾驶与共享车辆**：副驾可直接操作点火钥匙、换挡杆、车灯、雨刷和收音机；油量、电量、耐久、零件、涂装与车辆怪癖全队同步。
- **共同搜刮与修车**：共享容器、锁具、门、拾取物、废弃车辆、车库储物与各类工作台；队友的工具使用动作、制作火花和喷漆特效均可实时看到。
- **共享路线规划与图鉴**：墙面路线图的路口揭示与刷新同步；客机扫描、拾取的档案和录音也会写入主机图鉴。
- **剧情与环境同步**：支持序章与主线任务、对话、异常体与天气同步。
- **共享自定义电台音乐**：主机可将自定义 MP3、WAV 或 OGG 曲目自动分享给客机同步播放。
- **多语言与自定义热键**：安装器与游戏内界面支持 **English / Русский / 简体中文** 三语切换，所有模组热键均可在安装器的“热键配置”页自定义并检测全局热键冲突。

主机拥有世界和存档；客机可通过 **Steam 好友邀请**、**局域网自动发现** 或 **直连 IP** 加入，客机本地单人存档受到保护。

## 安装

1. 关闭游戏。下载包含 `PacificTogether.exe` 的 ZIP 压缩包并完整解压。
2. 运行 `PacificTogether.exe`，确认检测到的游戏目录后点击 **安装模组**（也可以运行解压目录中的 `install.cmd`）。
   - 首次安装新版本时，安装器会自动将存档备份到 `Documents\PacificDrive-saves-backup-<日期>.zip`（可在 **设置** 页自定义备份目录）。
   - 可以在安装器右上角切换界面与游戏内默认语言（English / Русский / 简体中文），在 **热键配置** 页自定义所有模组按键。
3. 通过 Steam 启动 *Pacific Drive*，在主菜单 **Play** 下方打开 **Multiplayer（多人联机）**。

发布包另提供不含安装器的 `-nexus.zip`（适用于 Vortex 或手动解压到游戏目录），内含对应版本的 UE4SS。

## 与好友联机

- **Steam 联机**：双方均通过 Steam 启动游戏。主机打开 **Multiplayer → 创建大厅**，保持 **Steam** 开启，选择人数上限并挑选一个存档开房；客机接受 Steam 邀请或在好友列表中选择 **加入游戏**。
- **局域网 / 直连 IP**：主机创建大厅后，客机在 **Multiplayer** 的 **局域网游戏** 中直接选择房间，或输入主机的 IPv4 地址连接。局域网发现使用 UDP `37779`，公网直连需在主机路由器转发 UDP `7777`。

## 默认操作与热键

以下模组专属热键均可在 `PacificTogether.exe` 的 **热键配置** 页修改（每个动作支持最多 2 个键位，写入 `ue4ss\Mods\PacificTogether\config.ini`，重启游戏生效）：

| 默认按键 | 功能 |
| --- | --- |
| **E**（对准车门） | 上下对应座位 |
| **E**（车内仪表盘） | 操作点火钥匙、换挡杆、车灯、雨刷、收音机 |
| **Mouse4 / Mouse5**（`ThumbMouseButton,ThumbMouseButton2`） | 标记位置或高亮描边物品/容器/工作台（可自定义） |
| **H**（近距离看队友） | 治疗队友（恢复 40% 生命值，冷却 3 分钟） |
| **E**（按住，靠近倒地队友） | 拉起倒地队友（可自定义 `revive`） |
| **R**（按住，倒地时） | 放弃等待救援（可自定义 `giveup`） |
| **J / K / L** | 动作手势：挥手 / 过来 / 指点（均可自定义） |
| **F9** | 打开救援与会话菜单（传送、重新同步、重置控制、修复卡住的剧情任务、性能模式、踢人/开关房、切换语言；可自定义） |
| **F8 / End** | 重置卡死控制（可自定义） |
| **Esc**（主机） | 为所有人暂停游戏 |

## 已知限制

- 联机模式下时间膨胀器（Chrono Dilator）禁用。
- 双方 DLC 拥有情况不一致时的 DLC 区域仍需进一步测试。
- 购物清单与固定配方仅在本地生效。

遇到问题请附上双方电脑的 `PenDriverPro\Binaries\Win64\ue4ss\UE4SS.log`、模组版本号和复现步骤提交 [Issue](https://github.com/ikeepcalm/pacific-together/issues)。

## 卸载

关闭游戏后，在 `PacificTogether.exe` 点击 **卸载**，或运行 `install.cmd -Uninstall`。卸载会移除 Pacific Together 模组目录与 `PacificTogether.pak`（以及旧版 `.pak`），保留存档与其他 UE4SS 模组。

## 致谢与开发

由 [ikeepcalm](https://github.com/ikeepcalm) 与 [Everelsu](https://github.com/Everelsu/pacific-together) 开发，基于 [RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS)。*Pacific Drive* 版权归 Ironwood Studios 所有。

[更新日志](CHANGELOG.md) · [许可证](../../LICENSE) · [编译指南](../../BUILDING.md) · [开发文档](../../docs/DEVELOPING.md) · [测试文档](../../docs/TESTING.md) · [发布流程](../../docs/RELEASING.md)
