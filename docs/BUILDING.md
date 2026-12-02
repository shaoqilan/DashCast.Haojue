# 构建与安装

## GitHub Actions

仓库：<https://github.com/shaoqilan/DashCast.Haojue>

向 `main` 推送代码会运行 **Unsigned iOS IPA**。也可在 Actions 中选择该工作流，点击 **Run workflow**。

| 参数 | 默认行为 |
| --- | --- |
| `version` | 留空使用源码版本；填写时使用 `1.0.0` 这样的三段数字 |
| `build_number` | 留空使用源码构建号；填写时必须是正整数 |

参数仅修改本次运行的工作区，主应用与实时活动扩展使用同一版本，生成的 Xcode 项目随之更新；不会提交回仓库。

构建使用 `macos-15-intel`、Xcode 26.2、Release 和 arm64 真机目标，以采用 iOS 26 原生标签栏的 Liquid Glass 外观；集成 SanshuaiPlayer 后，主应用最低系统版本为 iOS 17.0，Mac Catalyst 为 macOS 14.0。构建及测试无第三方包下载依赖；所需 Swift 源码已包含在仓库。播放器使用独立的 Swift 6 静态模块编译，宿主保留 Swift 5 模式。工作流令牌只读取仓库，不需要配置签名、证书、私钥或个人 Wi-Fi secrets。

播放器的音频响应视觉效果需要 Apple Metal 工具链。CI 在编译前运行 `xcodebuild -downloadComponent MetalToolchain`；本机 Xcode 缺少该组件时，也需先执行此命令。

工作流包含项目与公开文件检查、协议测试、音频/视频测试和未签名 IPA 构建。模拟器截图为辅助检查，失败不会替代真机验证。

成功后的产物名称为 `DashCast.Haojue-unsigned-<提交号>`，包含：

- `DashCast-Haojue.ipa`
- `DashCast-Haojue.ipa.sha256`

同时保留构建诊断和模拟器预览产物七天。下载后请按 `.sha256` 文件校验。IPA 文件名固定为 `DashCast-Haojue.ipa`，校验文件名固定为 `DashCast-Haojue.ipa.sha256`。

## 个人签名与认证文件

IPA 未签名，安装前需要自行签名；应同时处理 `TDSCarKitActivity.appex` 实时活动扩展。应用使用非公开系统接口，当前用途是个人签名实验，不以 App Store 审核为目标。

应用优先读取安装包内 `Identity`。公共 IPA 不包含认证材料，因此通常使用文件 App 中“我的 iPhone → 仪表投屏 → Identity”，与 `Logs` 同级。需要自备且有权使用的整套文件：

```text
Identity/
  certificate.p7b
  leaf.cer
  private.x963
```

放好文件后返回应用，会重新读取此前未能加载的身份；成功后在本次进程内保留。缺失、损坏或不匹配时不能启动 CarPlay，原因写入 `Logs`。更换已加载的身份后重新启动应用。卸载应用会删除其文档，请自行保留备份。

## 本地开发

在有 Xcode 26.2 的 macOS 环境中，可运行：

```sh
python3 Tools/configure_ci_build.py
bash Tools/test.sh
bash Tools/test_audio.sh
bash Tools/test_easyconn.sh
bash Tools/build_unsigned_ipa.sh
```

本地公开源码检查使用 `python3 Tools/validate_public_source.py`。构建脚本会拒绝包含认证材料的公开 IPA；不要向公共仓库添加证书、私钥、个人设置或日志。主应用显示名、Bundle ID 和安装身份沿用迁移前版本，迁移仓库不会自动更换安装身份。
