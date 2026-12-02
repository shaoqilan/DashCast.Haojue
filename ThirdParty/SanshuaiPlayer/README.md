# SanshuaiPlayer 音乐模块

来源：https://github.com/xiaosongji/SanshuaiPlayer  
固定提交：`43176594043d93e3edd8699f6e9fb7c106a2832d`  
上游版本：4.3.1，构建 56。源文件 SHA-256 见 `UPSTREAM.json`。

本目录独立保存播放器代码、适配层、素材和许可证，不将播放器业务代码混入宿主 App 或 TDSCarKitCore。

- `Source/`：上游 MusicPlayer 源码。原 `MusicPlayerApp.swift`、`CarPlaySceneDelegate.swift` 仅保留供核对，不加入构建。
- `Integration/`：公开入口 `SanshuaiPlayerModule`、首页返回操作、统一页面主题、HTTP 地址策略，以及从上游启动文件提取的共享运行时和运行时注册表。
- `Resources/`：实际打包资源。上游 AppIcon 转为 `SanshuaiMusicIcon.imageset`，音乐源占位封面、品牌图标、字符串和 Metal 效果均保留。
- `UpstreamTests/`：保留的上游测试参考，未加入宿主测试目标；原测试导入名仍为 `MusicPlayer`。
- `docs/`、`LICENSE`、`ASSET_LICENSES.md`、`THIRD_PARTY_NOTICES.md`：上游设计、素材来源和许可说明。

## 入口与生命周期

“应用”桌面的“音乐”使用上游原版图标，从网格左上角排列。点击调用 `SanshuaiPlayerModule.makeViewController()` 全屏进入播放器，不额外添加“音乐”标题栏。
只有播放器首页显示返回应用桌面的单层玻璃箭头；资料库、搜索、设置和内部详情页不增加桌面返回按钮，保留原生页面返回行为。尚未配置音乐源时，初始配置页提供同样的出口。
普通页面统一使用首页的暖色渐变和音乐主题列表底色；沉浸式播放舞台保留深色背景，只有背景越过安全区域，按钮和进度条遵守安全区域。
首次使用显示上游音乐源管理页，可添加本机、OpenSubsonic、Jellyfin 或 NAS 音乐源。本机及 SMB 文件通过系统文件选择器导入。
不附带服务器、账号、预置音乐或演示数据。共享运行时只创建一次，返回桌面后不销毁播放队列，音乐可继续后台播放。

当前集成是宿主内嵌播放器，不注册上游 CarPlay 应用场景或添加其 CarPlay entitlement；宿主已有的投屏链路保持原入口。

## 本地适配

1. 排除上游 `@main`，由宿主唯一 AppDelegate 启动；原 CarPlay 场景不编译，仅提取纯运行时上下文和注册通知。
2. `UnifiedPlaybackController.swift` 通过公开回调向宿主申请、释放自己的 UUID 音频会话持有者。进入音乐源/资料库不主动申请会话，实际播放或恢复时才申请；暂停、切换来源和析构时释放。换曲保留持有记录。通知回调异步进入主 actor，避免同步等待主队列。
3. 音乐实际起播时，宿主的 `musicPlayback` 持有者申请非混音主媒体会话，并通过绑定真实 AVPlayer 的 `MPNowPlayingSession` 发布信息和处理媒体按键。未播放的来源不能覆盖活动播放器的信息。音乐退出后恢复剩余持有者的混音配置；静音保活音频文件、生成算法及循环播放逻辑不变。
4. 关闭上游自动商店评分请求，避免针对嵌入宿主错误请求评分。保留上游关于页、署名、外链和手动分享入口；上游版本单独显示，不冒充宿主版本。
5. Swift 源码以 `SanshuaiPlayer` 静态库目标隔离编译。资源在宿主 main bundle 打包，兼容上游 SwiftUI、图片和默认 Metal library 的查找方式；原始 AppIcon、Info.plist、entitlements 不作为宿主资源打包。
6. 允许用户配置 HTTP 或 HTTPS 音乐源，新增、编辑、连接测试和 NAS 返回的播放链接使用同一地址策略；仍检查链接有效期，不放宽 HTTPS 证书校验。宿主 ATS 允许动态配置的 HTTP 地址，以支持用户的自托管媒体库。

## 验证

Windows 可运行 `python Tools/validate_project.py` 检查独立编译、依赖链接、资源清单和图标完整性。
实际 iOS 编译、文件导入、音乐源登录、播放、锁屏、返回重入，以及投屏＋静音保活同时运行仍需 Xcode 26.2 / iOS 17+ 设备验证。
用户请求构建时，遵循主仓库构建与公开同步约定；本次集成不自动提交、推送或触发 Actions。
