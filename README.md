# DashCast.Haojue · 仪表投屏

面向兼容豪爵仪表的 iPhone CarPlay 投屏实验项目。应用在 iPhone 上建立本机 CarPlay 会话，并通过亿连兼容的 Wi-Fi 通道发送 H.264 画面。

本项目基于 [thomasdye12/tds-car-kit](https://github.com/thomasdye12/tds-car-kit) 二次开发，继续使用 **GPL-3.0-or-later**。迁移来源和完整归属见 [NOTICE](NOTICE)、[LICENSE](LICENSE) 与 [第三方声明](THIRD_PARTY_NOTICES.txt)。

> 非 Apple、豪爵或亿连官方产品，未获其背书，不宣称 MFi 认证。兼容性以实际仪表、手机和 iOS 版本测试为准。

## 当前功能

- 独立连接仪表和开启 CarPlay；支持占位画面、预览和点击画面全屏。
- 兼容测试接收端及 Carbit 仪表二维码。二维码有 IP 时直接连接；无 IP 时尝试标准 mDNS 服务和系统 Wi-Fi 网关候选，握手成功才算连接。
- 按仪表请求动态调整视频分辨率，设置中显示最近成功连接的尺寸；支持左右舵、Wi-Fi 信道及实验性方角画面。
- 声音由 iPhone 当前输出设备播放，不创建虚拟 CarPlay 音频路由；目前不向亿连仪表转发音频。
- 可选静音音频保活、实时活动与 BLE 后台实验。持续运行仍受 iOS 调度、中断和设备状态影响。
- 可选首次打开 App 自动连接、仪表连接成功后自动开启 CarPlay；后台恢复不重复发起启动连接。
- 开启诊断日志后，日志保存到文件 App 的应用 `Logs` 目录；认证文件支持安装包优先、应用 `Identity` 文件夹备用。

当前发布版本为 **1.0.1（构建 86）**。无 IP 实车发现、方角画面及长期后台表现仍需要针对具体设备测试。 [下载发布版本](https://github.com/shaoqilan/DashCast.Haojue/releases/tag/v1.0.1)

## 使用

从下载签名、扫码或手动连接，到 CarPlay、按键映射、Siri 和故障排查，请查看 [完整使用文档](docs/USER_GUIDE.md)。

认证文件格式、GitHub 构建参数、安装和本地开发步骤见 [构建与安装](docs/BUILDING.md)。

## GitHub 构建

向 `main` 推送或手动运行 **Unsigned iOS IPA**，会执行协议/音频/视频检查并构建 arm64 Release IPA。手动运行可选填 `version` 和 `build_number`，留空沿用源码版本。

[打开 Actions](https://github.com/shaoqilan/DashCast.Haojue/actions/workflows/unsigned-ios.yml)。产物包含 IPA、SHA-256 校验文件及诊断资料。无需向 GitHub 配置认证材料或签名 secrets。

## 项目结构

模块目录与归类规则见 [项目模块目录](docs/PROJECT_LAYOUT.md)。副屏主题包格式、数据字段和绘图接口见 [副屏主题包](docs/THEME_ENGINE.md)。

| 目录 | 内容 |
| --- | --- |
| `App` | iPhone 界面、本机 CarPlay、亿连连接与系统桥接 |
| `Sources` | 协议、加密与媒体基础代码 |
| `Activity`、`Shared` | 实时活动扩展及共享模型 |
| `Tests`、`Tools` | 测试、项目生成与构建工具 |
| `ThirdParty` | 第三方许可 |

内部 Xcode 工程名及 Bundle ID 沿用 `TDSCarKit` / `local.tds.carkit`，应用显示名为“仪表投屏”。本地接收端、认证目录和构建历史不纳入本公共仓库。

## 许可证与来源

本项目是 tds-car-kit 的衍生作品，保留 GPL 正文与源文件中的原版权、SPDX 和来源标注。部分 AirPlay 实现参考或改编自 PlayPort、DiPlay/xcertplay；内置 BigInt 按 MIT 许可保留。具体来源见 [NOTICE](NOTICE) 和 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)。

源码许可证不授予 Apple、豪爵、Carbit 商标使用权，也不授予认证证书、私钥或厂家 SDK 授权材料的再分发权。请勿将这些材料提交到公共仓库。
