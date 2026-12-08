import Foundation
import NetworkExtension

enum InstrumentWiFiAccess {
    /// 系统接受配置不等于网络已连通；TCP 邀请仍负责确认仪表是否可达。
    static func request(_ settings: InstrumentSettings, completion: @escaping (Bool) -> Void) {
        #if targetEnvironment(macCatalyst)
        DispatchQueue.main.async { completion(false) }
        #else
        let configuration = settings.password.isEmpty ? NEHotspotConfiguration(ssid: settings.ssid)
            : NEHotspotConfiguration(ssid: settings.ssid, passphrase: settings.password, isWEP: false)
        configuration.joinOnce = false
        NEHotspotConfigurationManager.shared.apply(configuration) { error in
            let failure = error as NSError?
            let accepted = error == nil || (failure?.domain == NEHotspotConfigurationErrorDomain
                && failure?.code == NEHotspotConfigurationError.alreadyAssociated.rawValue)
            if let failure, !accepted {
                RuntimeDiagnostics.shared.record("Wi-Fi 自动配置未被接受：domain=\(failure.domain) code=\(failure.code)；仅记录配置请求结果，不据此判断实际连接状态。")
            }
            DispatchQueue.main.async { completion(accepted) }
        }
        #endif
    }
}
