import Foundation
import Capacitor
import UIKit
import WechatOpenSDK

/**
 * 微信小程序卡片分享插件（iOS）。
 * 与安卓 WechatSharePlugin 完全对齐：
 * JS 端 registerPlugin("WechatShare").shareMiniProgram({ userName, path, title, description, thumbBase64, webpageUrl })
 *
 * 分享到微信聊天（WXSceneSession）：
 *   - 标题 → msg.title
 *   - 摘要 → msg.description
 *   - 预览图 → mini.hdImageData（新版本封面，≤128K）+ msg.thumbData（缩略图，≤64K）
 *   - 小程序原始 ID / 页面路径 → mini.userName / mini.path
 *   - 低版本兜底网页 → mini.webpageUrl
 * 页面没传图时使用本地生成的 PlayToStar 品牌预览图，避免卡片空白。
 */
@objc(WechatSharePlugin)
public class WechatSharePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "WechatSharePlugin"
    public let jsName = "WechatShare"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "shareMiniProgram", returnType: CAPPluginReturnPromise)
    ]

    // 与 WechatAuthPlugin 保持同一 AppID / Universal Link（微信开放平台移动应用）
    private static let appId = "wxd0ef5d487ac33750"
    private static let universalLink = "https://playtostar.com/app/"

    override public func load() {
        WXApi.registerApp(Self.appId, universalLink: Self.universalLink)
    }

    @objc public func shareMiniProgram(_ call: CAPPluginCall) {
        guard WXApi.isWXAppInstalled() else {
            call.reject("未安装微信客户端")
            return
        }

        let userName = (call.getString("userName") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard userName.hasPrefix("gh_") else {
            call.reject("缺少小程序原始 ID（gh_xxx），请在开放平台绑定信息中确认后重试")
            return
        }

        let rawPath = (call.getString("path") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var miniPath: String? = nil
        if !rawPath.isEmpty {
            miniPath = rawPath.hasPrefix("/") ? rawPath : "/" + rawPath
        }

        var title = (call.getString("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = "PlayToStar 球员数据" }
        title = truncateUTF8(title, maxBytes: 500)

        var description = (call.getString("description") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if description.isEmpty { description = "球员数据 · 加点方案 · 强度榜" }
        description = truncateUTF8(description, maxBytes: 1000)

        var webpageUrl = (call.getString("webpageUrl") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !(webpageUrl.hasPrefix("https://") || webpageUrl.hasPrefix("http://")) {
            webpageUrl = "https://playtostar.com"
        }
        webpageUrl = truncateUTF8(webpageUrl, maxBytes: 1024)

        // 处理页面预览图：优先使用前端传来的页面主图；无图则用品牌兜底图
        let image = decodeImage(call.getString("thumbBase64")) ?? makeFallbackImage()
        let hdData = makeSquareJPEG(image: image, maxBytes: 120 * 1024, side: 300)
        var thumbData = makeSquareJPEG(image: image, maxBytes: 64 * 1024, side: 300)
        if thumbData == nil { thumbData = makeSquareJPEG(image: image, maxBytes: 64 * 1024, side: 180) }

        let mini = WXMiniProgramObject()
        mini.webpageUrl = webpageUrl
        mini.userName = userName
        mini.path = miniPath
        mini.withShareTicket = false
        mini.miniProgramType = WXMiniProgramType.release
        mini.hdImageData = hdData

        let msg = WXMediaMessage()
        msg.title = title
        msg.description = description
        msg.mediaObject = mini
        msg.thumbData = thumbData

        let req = SendMessageToWXReq()
        req.bText = false
        req.message = msg
        req.scene = Int32(WXSceneSession.rawValue)

        WXApi.send(req) { success in
            DispatchQueue.main.async {
                if success {
                    call.resolve(["sent": true])
                } else {
                    call.reject("唤起微信分享失败，请确认已安装微信并重试")
                }
            }
        }
    }

    // MARK: - 文本与图片工具

    /// 按 UTF-8 字节数截断，避免微信字段超限（中文按字节算）。
    private func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        if text.utf8.count <= maxBytes { return text }
        var result = ""
        var count = 0
        for ch in text {
            let n = String(ch).utf8.count
            if count + n > maxBytes { break }
            result.append(ch)
            count += n
        }
        return result
    }

    private func decodeImage(_ base64: String?) -> UIImage? {
        guard var raw = base64, !raw.isEmpty else { return nil }
        if let range = raw.range(of: ",") {
            raw = String(raw[range.upperBound...])
        }
        guard let data = Data(base64Encoded: raw, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }

    /// 居中裁切成正方形 → 缩放 → JPEG 压缩到 maxBytes 以内。
    private func makeSquareJPEG(image: UIImage, maxBytes: Int, side: CGFloat) -> Data? {
        let square = centerSquare(image)
        let normalized = imageWithOrientation(square)

        let sizes: [CGFloat] = [side, min(side, 220), min(side, 160), min(side, 120)]
        let qualities: [CGFloat] = [0.85, 0.72, 0.6, 0.45, 0.3]
        for size in sizes {
            let resized = resize(normalized, to: CGSize(width: size, height: size))
            for q in qualities {
                if let data = resized.jpegData(compressionQuality: q), data.count <= maxBytes {
                    return data
                }
            }
        }
        if let fallback = normalized.jpegData(compressionQuality: 0.2), fallback.count <= maxBytes {
            return fallback
        }
        return nil
    }

    private func centerSquare(_ image: UIImage) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        let side = min(w, h)
        if abs(w - h) < 0.5 { return image }
        let cropRect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
        guard let cg = image.cgImage else { return image }
        let scale = image.scale
        let pixelRect = CGRect(x: cropRect.origin.x * scale, y: cropRect.origin.y * scale,
                               width: cropRect.width * scale, height: cropRect.height * scale)
        guard let cropped = cg.cropping(to: pixelRect) else { return image }
        return UIImage(cgImage: cropped, scale: scale, orientation: image.imageOrientation)
    }

    private func imageWithOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private func resize(_ image: UIImage, to size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 页面没有可用配图时的品牌预览图（深蓝→青蓝渐变 + PlayToStar 字样）。
    private func makeFallbackImage() -> UIImage {
        let size = CGSize(width: 300, height: 300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(red: 0.05, green: 0.09, blue: 0.26, alpha: 1.0).cgColor,
                UIColor(red: 0.04, green: 0.42, blue: 0.56, alpha: 1.0).cgColor
            ] as CFArray
            let space = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient,
                                      start: CGPoint(x: 0, y: 0),
                                      end: CGPoint(x: 300, y: 300),
                                      options: [])
            }

            let titleStyle: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 34, weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            let title = "PlayToStar" as NSString
            let titleSize = title.size(withAttributes: titleStyle)
            title.draw(at: CGPoint(x: (300 - titleSize.width) / 2, y: 118), withAttributes: titleStyle)

            let subStyle: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 15, weight: .medium),
                .foregroundColor: UIColor(white: 1.0, alpha: 0.8)
            ]
            let sub = "球员数据 · 加点方案 · 强度榜" as NSString
            let subSize = sub.size(withAttributes: subStyle)
            sub.draw(at: CGPoint(x: (300 - subSize.width) / 2, y: 166), withAttributes: subStyle)
        }
    }
}