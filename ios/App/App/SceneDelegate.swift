import UIKit
import Capacitor
import WebKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    /// 覆盖升级后首次启动清理 WKWebView 的 HTTP/磁盘缓存（保留 LocalStorage/Cookies），
    /// 避免旧版前端缓存与新版内置 www 资源冲突（对齐安卓升级清缓存策略）。
    private func clearWebCacheIfUpgraded() {
        let defaults = UserDefaults.standard
        let key = "pts_last_ios_build"
        let current = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? ""
        if current.isEmpty { return }
        let last = defaults.string(forKey: key)
        if last == current { return }
        URLCache.shared.removeAllCachedResponses()
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeDiskCache
        ]
        WKWebsiteDataStore.default().removeData(
            ofTypes: cacheTypes,
            modifiedSince: Date.distantPast
        ) {}
        defaults.set(current, forKey: key)
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        clearWebCacheIfUpgraded()

        window = UIWindow(windowScene: windowScene)
        window?.rootViewController = CAPBridgeViewController()
        window?.makeKeyAndVisible()

        SceneDelegateProxy.shared.scene(scene, willConnectTo: session, options: connectionOptions)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        SceneDelegateProxy.shared.scene(scene, openURLContexts: URLContexts)
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        SceneDelegateProxy.shared.scene(scene, continue: userActivity)
    }
}