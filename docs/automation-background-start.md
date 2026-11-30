# 自动化后台冷启动诊断

2026-11-30 的 build52 日志：仪表邀请、mDNS、反向业务、控制、视频连接已成功；CarPlay 鉴权和控制握手已完成并收到视频。静音保活连续出现 NSOSStatusErrorDomain 561015905（cannotStartPlaying），日志在约十秒后中断，没有正常断线或进程终止原因。另一份新 PID 日志仅记录初始化，不能单凭运行日志确定闪退原因。

修正明确的后台风险：H264Surface 默认不渲染，控制台按 App 活动状态及手动 PiP 状态决定是否启用显示层；willResignActive 后保持停用，直到 didBecomeActive，避免状态转换期间收到帧又重新激活。仪表转码分支在显示层禁用时继续接收样本。Core Image 缩放/合成固定 useSoftwareRenderer=true，避免后台默认 GPU 提交，VideoToolbox 编解码及 800x384 Baseline 协议不变。

系统在非前台拒绝开始播放（561015905）或打断其它播放（560557684）时，停止每两秒反复申请，记录等待前台；恢复前台只重试当前会话的静音播放器，不自动重新开启已停止的 CarPlay，也不重建仪表连接。这不保证完全后台冷启动能获得音频播放资格或持续执行。

新增自动化入口 app/scene/protected-data 状态及预览策略日志。需要实际 iPhone 验证前台预览、手动 PiP、锁屏自动化和 CPU 转码表现。闪退原因仍需对应时间的系统 .ips（必要时 JetsamEvent）确认，不能将音频失败或 GPU 风险直接等同于崩溃根因。

参考：https://developer.apple.com/documentation/metal/preparing-your-metal-app-to-run-in-the-background
参考：https://developer.apple.com/documentation/coreaudiotypes/avaudiosession/errorcode/cannotstartplaying


## 网络等待诊断补充（2026-11-30，build54）

新日志仅补充观测，不改变快捷指令的异步派发行为或 Wi-Fi 就绪判定：

- 发起连接时记录 app 状态、受保护数据状态和系统剩余后台时间。
- 等待开始、路径变化、就绪、取消、超时时记录 Wi-Fi NWPath 状态/IPv4 能力、接口及网关；额外记录 en0/bridge 的 IPv4 和 UP 标记。
- 同时输出墙钟经过时间和 uptime 剩余时间；回调间隔超过五秒单独记录，提示可能挂起或队列阻塞，不据此认定原因。
- 路径就绪不代表 SSID 匹配；不读取 SSID、密码或设备标识。系统 Hotspot 错误仍只记录 domain/code。
- 连接快捷指令返回 connecting 时明确记录“连接请求已派发”，不再用“完成”暗示握手成功。

2026-11-30 05:40:36Z 的 build53 日志没有仪表邀请或握手，只在 Wi-Fi 等待中；两次 30 秒等待分别延迟约十分钟和一小时十四分钟才超时。用户无法确认当时实际 Wi-Fi，因此仍需手动确认网络后的锁屏对照测试。


后续改动已把连接Intent改为真实结果等待，并加入共享有限重试及独立后台任务；以 [自动化连接说明](automation-connection.md) 为准。build54 的派发返回与旧等待行为仅作为历史诊断记录。
