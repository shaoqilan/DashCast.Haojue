# 项目模块目录

| 目录 | 职责 |
| --- | --- |
| App/Lifecycle、App/Automation | 应用入口、标签页与快捷指令 |
| App/CarPlay | 配件认证、会话连接、媒体接收和投屏首页 |
| App/RouteGuidance | CarPlay 导航数据订阅和会话状态 |
| App/SecondaryScreen | 副屏列表、主题预览和仪表视频源切换 |
| App/ThemeEngine | 数据快照、渲染调度、脚本、原生绘图、资源和已安装主题 |
| App/Instrument | 仪表发现、连接、编码、设置和天气 |
| App/Input | 蓝牙外设、媒体按键和按键映射 |
| App/KeepAlive、App/Experiments、App/Diagnostics | 后台运行、实验功能和诊断 |
| Sources/TDSCarKitCore | 可独立编译的协议、视频模型、配对和主题包校验 |
| Activity、Shared | 实时活动扩展以及主 App 和扩展共用类型 |
| Tests/TDSCarKitCoreTests、Tools/SmokeTests | SwiftPM 单元测试与独立冒烟程序 |

新增源码归入相关模块目录，测试与被测模块保持同名目录。脚本入口保留在 Tools 根目录。移动文件后重新生成并校验 Xcode 工程。

```sh
python3 Tools/generate_project.py
python3 Tools/validate_project.py
```
