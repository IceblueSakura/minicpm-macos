import CoreGraphics
import Foundation
import ImageIO
import MiniCPMDuplexCore
import MiniCPMMacMedia
import UniformTypeIdentifiers

/// Synthetic fixture bytes. No clipboard, screen capture, or filesystem dependency.
struct SimulatedWorkspaceMedia {
    let asset: MediaAssetRef
    let original: Data
    let thumbnail: Data?

    init(_ prepared: (asset: MediaAssetRef, data: Data)) {
        asset = prepared.asset
        original = prepared.data
        thumbnail = prepared.asset.kind == .image ? Self.thumbnail(of: prepared.data) : nil
    }

    static func image(snapshot: Bool) throws -> Self {
        let name = snapshot ? "周四入口分组.jpg" : "本周完成量.jpg"
        let jpeg = try drawJPEG(snapshot: snapshot)
        return Self(try ConversationMediaArchiver.prepareTemporaryImage(jpeg, originalFilename: name))
    }

    static func drawJPEG(snapshot: Bool) throws -> Data {
        guard let context = CGContext(data: nil, width: 960, height: 540, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ScreenFrameCapture.CaptureError.encodingFailed
        }
        context.setFillColor(red: 0.96, green: 0.95, blue: 0.91, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 960, height: 540))
        context.setFillColor(red: 0.20, green: 0.26, blue: 0.26, alpha: 1)
        context.fill(CGRect(x: 72, y: 466, width: snapshot ? 252 : 318, height: 14))
        context.setStrokeColor(red: 0.76, green: 0.77, blue: 0.72, alpha: 1)
        for y in stride(from: 84, through: 420, by: 84) {
            context.stroke(CGRect(x: 72, y: CGFloat(y), width: 816, height: 0.5))
        }
        if snapshot {
            for (row, width) in [460, 690, 280, 530].enumerated() {
                context.setFillColor(red: row == 1 ? 0.25 : 0.51, green: row == 1 ? 0.39 : 0.58,
                                     blue: row == 1 ? 0.68 : 0.60, alpha: 1)
                context.fill(CGRect(x: 94, y: 358 - row * 80, width: width, height: 43))
            }
        } else {
            for (day, height) in [116, 164, 149, 285, 159, 96, 145].enumerated() {
                context.setFillColor(red: day == 3 ? 0.24 : 0.48, green: day == 3 ? 0.44 : 0.60, blue: 0.50, alpha: 1)
                context.fill(CGRect(x: 98 + day * 112, y: 84, width: 62, height: height))
            }
        }
        guard let image = context.makeImage() else { throw ScreenFrameCapture.CaptureError.encodingFailed }
        return try ScreenFrameCapture.encodeBoundedJPEG(image)
    }

    static func pdf() throws -> Self {
        let bytes = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 480, height: 320)
        guard let consumer = CGDataConsumer(data: bytes), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw ConversationMediaArchiver.ArchiveError.invalidPDF
        }
        context.beginPDFPage(nil)
        context.setFillColor(red: 0.18, green: 0.30, blue: 0.33, alpha: 1)
        context.fill(CGRect(x: 42, y: 259, width: 222, height: 13))
        for (row, width) in [312, 262, 327, 223].enumerated() {
            context.setFillColor(red: 0.52, green: 0.62, blue: 0.61, alpha: 1)
            context.fill(CGRect(x: 52, y: 211 - row * 39, width: width, height: 12))
        }
        context.endPDFPage()
        context.closePDF()
        let data = bytes as Data
        return Self((.init(originalFilename: "每周复盘附页.pdf", kind: .document, byteCount: UInt64(data.count)), data))
    }

    private static func thumbnail(of data: Data) -> Data? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? bytes as Data : nil
    }
}
