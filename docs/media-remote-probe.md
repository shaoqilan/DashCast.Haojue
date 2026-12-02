# MediaRemote 媒体命令接收试验

在“试验”页点击“开启测试”，操作豪爵手把或耳机的媒体控制键。可以先由其他音乐 App 播放，再返回本页或切换到其他标签页观察。停止测试会注销回调，再次打开 App 默认不开启。页面显示接收时间、命令名、十进制/十六进制编号及 options 参数，最多保留 100 条，每条参数最多 4096 个字符；“清空记录”不停止测试。诊断文件只记录状态、命令编号和名称，参数仅在页面中显示。

当前测试仅动态注册 `MRMediaRemoteAddAsyncCommandHandlerBlock`，使用 `MRMediaRemoteRemoveCommandHandlerBlock` 注销。没有设置 Now Playing、声明支持命令、激活音频会话或发送媒体命令。App 已有的公开媒体命令监听保持原样。注册标识非空只代表客户端回调注册成功，不代表已获准全局监听，也不代表音乐 App 收到的命令会被复制给本 App；没有记录不能据此认定设备没有发送。

回调未执行媒体操作，按 WebKit 枚举向系统返回 `CommandFailed=2`，不将“记录成功”标为“命令执行成功”。该返回值不保证系统会继续转发给其他播放器。测试不尝试抢占当前播放器；实际路由行为需要真机验证。命令枚举不覆盖原始 AVRCP 全部操作，尤其不能保证收到音量加减或设备的原始按下/释放事件。若 options 中有来源信息会按实际内容展示，不自行推断发送设备。

加载或缺少符号时显示失败状态，不直接链接私有框架。注册与注销在独立串行队列执行，事件异步返回主线程；停止时增加代次，丢弃旧注册排队的事件。每个回调均立即完成系统回执，不等待界面更新。后台运行受 iOS 调度约束，本试验不额外开启后台保活。

接口 ABI 与命令枚举参考 Apple WebKit 源码：

- [RemoteCommandListenerCocoa.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/platform/cocoa/RemoteCommandListenerCocoa.mm)
- [MediaRemoteSPI.h](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/PAL/pal/spi/mac/MediaRemoteSPI.h)

本项目只参考函数声明与命令值，自行实现探测和界面。普通自签 App 在具体 iOS 版本上的接口权限及全局接收能力尚待验证。
