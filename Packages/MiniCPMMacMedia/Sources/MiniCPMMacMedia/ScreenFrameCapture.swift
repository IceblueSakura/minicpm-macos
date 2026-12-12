import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

public enum ScreenFrameCapture {
    public enum CaptureError: LocalizedError, Equatable {
        case displayUnavailable
        case permissionDenied
        case captureFailed(String)
        case encodingFailed
        case byteLimitTooSmall

        public var errorDescription: String? {
            switch self {
            case .displayUnavailable: MediaL10n.string("未找到可截取的显示器。请连接或唤醒显示器，解锁屏幕后重试。")
            case .permissionDenied: MediaL10n.string("未获屏幕录制权限。请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许 Sidelamp，然后重新打开应用。")
            case .captureFailed(let reason): MediaL10n.string("无法截取屏幕：\(reason)")
            case .encodingFailed: MediaL10n.string("无法处理截取的画面，请重新截取。")
            case .byteLimitTooSmall: MediaL10n.string("画面体积超出限制，无法发送，请尝试缩小内容区域后重试。")
            }
        }
    }

    private static let maxEdge = 1600

    /// Captures one display on demand, without creating a stream or saving a file.
    @concurrent
    public static func captureDisplayJPEG(displayID: CGDirectDisplayID = CGMainDisplayID()) async throws -> Data {
        let image: CGImage
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw CaptureError.displayUnavailable
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            let size = boundedSize(width: Int(filter.contentRect.width * scale), height: Int(filter.contentRect.height * scale),
                                   maxEdge: maxEdge)
            config.width = size.width
            config.height = size.height
            config.showsCursor = false
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch let error as CaptureError {
            throw error
        } catch let error as SCStreamError where error.code == .userDeclined {
            throw CaptureError.permissionDenied
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
        return try encodeBoundedJPEG(image)
    }

    /// Encodes into memory at a bounded resolution and byte count, or throws if the limit is impossible.
    public static func encodeBoundedJPEG(_ image: CGImage, maxBytes: Int = 4 * 1024 * 1024) throws -> Data {
        guard maxBytes > 0 else { throw CaptureError.byteLimitTooSmall }
        var edge = min(maxEdge, max(image.width, image.height))
        while true {
            let size = boundedSize(width: image.width, height: image.height, maxEdge: edge)
            let scaled: CGImage
            if size.width == image.width && size.height == image.height {
                scaled = image
            } else {
                guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                    throw CaptureError.encodingFailed
                }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
                guard let resized = context.makeImage() else { throw CaptureError.encodingFailed }
                scaled = resized
            }

            for quality in [0.9, 0.75, 0.55, 0.35, 0.18] {
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw CaptureError.encodingFailed
                }
                let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
                CGImageDestinationAddImage(destination, scaled, properties)
                guard CGImageDestinationFinalize(destination) else { throw CaptureError.encodingFailed }
                if data.length <= maxBytes { return data as Data }
            }
            guard edge > 1 else { throw CaptureError.byteLimitTooSmall }
            edge = max(1, edge * 3 / 4)
        }
    }

    private static func boundedSize(width: Int, height: Int, maxEdge: Int) -> (width: Int, height: Int) {
        let scale = min(1, Double(maxEdge) / Double(max(1, width, height)))
        return (max(1, Int(Double(width) * scale)), max(1, Int(Double(height) * scale)))
    }
}
