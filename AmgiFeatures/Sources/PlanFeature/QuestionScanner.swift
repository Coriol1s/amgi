//
//  QuestionScanner.swift
//  PlanFeature
//
//  Reads QBank answer-screen screenshots on the device: Vision text
//  recognition, colour checks for the green correct answer and the red mark
//  on the option you picked, and cropping of pictures (X-rays, figures).
//  Nothing leaves the phone.
//

import AppCore
import CoreGraphics
import Foundation
import ImageIO
import Photos
import UIKit
import Vision

/// Pixels of one screenshot, for colour sampling.
private struct PixelBuffer {
    let width: Int
    let height: Int
    var data: [UInt8]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        data = [UInt8](repeating: 0, count: width * height * 4)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        if !ok { return nil }
    }

    /// RGB at (x, y), y from the top.
    func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    func luminance(_ x: Int, _ y: Int) -> Double {
        let (r, g, b) = rgb(x, y)
        return (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 255
    }

    static func isGreen(_ c: (Int, Int, Int)) -> Bool { c.1 > 110 && c.1 - c.0 > 35 && c.1 - c.2 > 35 }
    static func isRed(_ c: (Int, Int, Int)) -> Bool { c.0 > 150 && c.0 - c.1 > 60 && c.0 - c.2 > 50 }
    static func isInk(_ c: (Int, Int, Int)) -> Bool { (c.0 + c.1 + c.2) / 3 < 200 }
}

struct ScannedPage: Sendable {
    var blocks: [ScanBlock]
    /// Cropped pictures, by file name.
    var images: [String: Data]
}

enum QuestionScanner {
    /// Reads one screenshot. Runs off the main thread.
    @concurrent
    static func scan(_ data: Data) async throws -> ScannedPage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let pixels = PixelBuffer(cg)
        else { throw ScanError.unreadable }
        let W = cg.width, H = cg.height

        // 1. Text.
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let observations = request.results ?? []

        struct RawLine { var text: String; var rect: CGRect }
        var lines: [RawLine] = observations.compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string else { return nil }
            let bb = obs.boundingBox
            let rect = CGRect(x: bb.minX * CGFloat(W), y: (1 - bb.maxY) * CGFloat(H),
                              width: bb.width * CGFloat(W), height: bb.height * CGFloat(H))
            return RawLine(text: text, rect: rect)
        }

        // 2. Pictures: tall bands of non-background rows that aren't text.
        var textRow = [Bool](repeating: false, count: H)
        for line in lines {
            let y0 = max(0, Int(line.rect.minY) - 2), y1 = min(H - 1, Int(line.rect.maxY) + 2)
            if y0 <= y1 { for y in y0...y1 { textRow[y] = true } }
        }
        let stepX = max(1, W / 120)
        func inkFraction(_ y: Int) -> Double {
            var ink = 0, total = 0
            var x = 0
            while x < W { if pixels.luminance(x, y) < 0.86 { ink += 1 }; total += 1; x += stepX }
            return Double(ink) / Double(max(1, total))
        }
        var regions: [CGRect] = []
        var runStart: Int?
        var y = 0
        let minHeight = max(80, H / 16)
        func closeRun(_ end: Int) {
            guard let start = runStart else { return }
            runStart = nil
            guard end - start >= minHeight else { return }
            // Horizontal extent.
            var minX = W, maxX = 0
            var x = 0
            while x < W {
                var ink = 0, total = 0
                var yy = start
                while yy < end { if pixels.luminance(x, yy) < 0.86 { ink += 1 }; total += 1; yy += 4 }
                if Double(ink) / Double(max(1, total)) > 0.25 { minX = min(minX, x); maxX = max(maxX, x) }
                x += max(1, W / 200)
            }
            guard maxX > minX, maxX - minX > W / 5 else { return }
            // A flat-coloured bar (navigation header) is not a picture.
            var lumas: [Double] = []
            var sy = start
            while sy < end {
                var sx = minX
                while sx < maxX { lumas.append(pixels.luminance(sx, sy)); sx += max(1, (maxX - minX) / 30) }
                sy += max(1, (end - start) / 30)
            }
            let mean = lumas.reduce(0, +) / Double(max(1, lumas.count))
            let variance = lumas.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(1, lumas.count))
            guard variance > 0.004 else { return }
            regions.append(CGRect(x: minX, y: start, width: maxX - minX, height: end - start))
        }
        while y < H {
            let isPicture = !textRow[y] && inkFraction(y) > 0.3
            // Text drawn on top of a picture (labels) shouldn't split it.
            let insideRun = runStart != nil && inkFraction(y) > 0.3
            if isPicture || insideRun {
                if runStart == nil { runStart = y }
            } else {
                closeRun(y)
            }
            y += 2
        }
        closeRun(H)

        var images: [String: Data] = [:]
        var imageBlocks: [(CGRect, ScanBlock)] = []
        for region in regions {
            guard let crop = cg.cropping(to: region.integral),
                  let jpeg = UIImage(cgImage: crop).jpegData(compressionQuality: 0.82) else { continue }
            let file = "vitals-qb-\(UUID().uuidString.prefix(12)).jpg"
            images[file] = jpeg
            let textAbove = lines.contains { $0.rect.maxY < region.minY && !QBankParser.isNoise($0.text) }
            let touchesTop = !textAbove || region.minY < CGFloat(H) * 0.03
            let touchesBottom = region.maxY > CGFloat(H) * 0.97
            imageBlocks.append((region, .image(file: file, touchesTop: touchesTop, touchesBottom: touchesBottom)))
        }
        // Labels printed inside a picture belong to the picture.
        lines.removeAll { line in
            regions.contains { $0.contains(CGPoint(x: line.rect.midX, y: line.rect.midY)) }
        }

        // 3. Colours per line.
        var lineBlocks: [(CGRect, ScanBlock)] = lines.map { line in
            let r = line.rect.integral
            var green = 0, ink = 0
            var yy = max(0, Int(r.minY)), sx = 0
            while yy < min(H, Int(r.maxY)) {
                sx = max(0, Int(r.minX))
                while sx < min(W, Int(r.maxX)) {
                    let c = pixels.rgb(sx, yy)
                    if PixelBuffer.isGreen(c) { green += 1 }
                    if PixelBuffer.isInk(c) || PixelBuffer.isGreen(c) { ink += 1 }
                    sx += 2
                }
                yy += 2
            }
            // The tick or cross sits just left of the option text.
            var red = 0, area = 0
            let iconLeft = max(0, Int(r.minX - r.height * 2.2)), iconRight = min(W, Int(r.minX + r.height * 1.2))
            yy = max(0, Int(r.minY))
            while yy < min(H, Int(r.maxY)) {
                sx = iconLeft
                while sx < iconRight {
                    if PixelBuffer.isRed(pixels.rgb(sx, yy)) { red += 1 }
                    area += 1
                    sx += 2
                }
                yy += 2
            }
            let isGreen = ink > 0 && Double(green) / Double(ink) > 0.25
            let hasRed = area > 0 && Double(red) / Double(area) > 0.04
            let scan = ScanLine(text: line.text, isGreen: isGreen, hasRedMark: hasRed,
                                top: Double(r.minY), height: Double(r.height))
            return (r, .line(scan))
        }
        lineBlocks.append(contentsOf: imageBlocks)
        let ordered = lineBlocks.sorted { a, b in
            if abs(a.0.minY - b.0.minY) < 4 { return a.0.minX < b.0.minX }
            return a.0.minY < b.0.minY
        }.map(\.1)
        return ScannedPage(blocks: ordered, images: images)
    }

    enum ScanError: LocalizedError {
        case unreadable
        var errorDescription: String? { "This image couldn't be read." }
    }
}

// MARK: - Photos

enum ScreenshotLibrary {
    static let lastImportKey = "vitals.qbank.lastImport"

    static var lastImport: Date? {
        get { AppGroup.defaults.object(forKey: lastImportKey) as? Date }
        set { AppGroup.defaults.set(newValue, forKey: lastImportKey) }
    }

    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Screenshots taken after `since` (or today, the first time), oldest first.
    static func newScreenshots(since: Date?) -> [PHAsset] {
        let start = since ?? Calendar.current.startOfDay(for: Date())
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "(mediaSubtypes & %d) != 0 AND creationDate > %@",
            PHAssetMediaSubtype.photoScreenshot.rawValue, start as NSDate
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.fetchLimit = 80
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    static func data(for asset: PHAsset) async -> Data? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// Creation dates for picker results, to put screenshots in order.
    static func creationDates(for identifiers: [String]) -> [String: Date] {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) != .notDetermined else { return [:] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var dates: [String: Date] = [:]
        result.enumerateObjects { asset, _, _ in
            if let date = asset.creationDate { dates[asset.localIdentifier] = date }
        }
        return dates
    }
}
