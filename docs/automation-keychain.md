# 锁屏自动化与 Wi-Fi 凭据

Wi-Fi 密码原来保存为 WhenUnlockedThisDeviceOnly，锁屏冷启动时可能读取失败。现改为 AfterFirstUnlockThisDeviceOnly：iPhone 每次重启后先解锁一次，此后锁屏后台可读取；仍不跨设备迁移，密码不写入 UserDefaults 或日志。

升级后在解锁状态打开 App 一次，成功读取旧凭据时自动迁移。旧凭据锁屏下读不到就保留原值，等待解锁重试，不当作密码丢失。自动化连接仪表、启动 CarPlay 前若内存尚未加载凭据，会重新读取；失败日志和快捷指令错误包含 Keychain OSStatus，不再将所有读取失败都提示为需要重输密码。恢复前台只重试读取，不自动重新启动 CarPlay。

测试：升级并解锁打开 App → 确认原网络设置仍在 → 锁屏运行“连接仪表” → 需要时再运行“启动 CarPlay”。为验证冷启动，可在锁屏前结束 App 后运行快捷指令；是否允许启动及持续后台仍取决于 iOS。重启后未首次解锁不应预期成功。

Tools/SmokeTests/CarPlay/WiFiCredentialsSmoke.swift 使用内存后端验证受保护旧凭据读取失败、解锁迁移、锁屏重读、重启首次解锁限制、空密码、更新及迁移失败后重试；这不替代 iPhone 实机锁屏测试。

参考：https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlockthisdeviceonly
