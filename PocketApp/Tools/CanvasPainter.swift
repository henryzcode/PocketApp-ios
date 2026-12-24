import CoreGraphics
import Foundation
import UIKit

struct RenderedArtwork {
    let title: String
    let localPngPath: String
    let esp32Rgb565: Data
    let previewWidth: Int
    let previewHeight: Int
}

enum CanvasPainter {

    static func parseColor(_ hex: String?, fallback: UIColor = .white) -> UIColor {
        guard var s = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return fallback }
        if s.hasPrefix("#") { s.removeFirst() }
        guard let val = UInt64(s, radix: 16) else { return fallback }
        if s.count == 6 {
            return UIColor(
                red: CGFloat((val >> 16) & 0xFF) / 255.0,
                green: CGFloat((val >> 8) & 0xFF) / 255.0,
                blue: CGFloat(val & 0xFF) / 255.0,
                alpha: 1.0
            )
        } else if s.count == 8 {
            return UIColor(
                red: CGFloat((val >> 16) & 0xFF) / 255.0,
                green: CGFloat((val >> 8) & 0xFF) / 255.0,
                blue: CGFloat(val & 0xFF) / 255.0,
                alpha: CGFloat((val >> 24) & 0xFF) / 255.0
            )
        }
        return fallback
    }

    static func renderVectorArtwork(title: String, backgroundHex: String, shapes: [[String: Any]]) -> RenderedArtwork? {
        let size = CGSize(width: 1024, height: 1024)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            parseColor(backgroundHex, fallback: UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1)).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            for s in shapes {
                let kind = (s["type"] as? String ?? "").lowercased()
                let alpha = CGFloat((s["alpha"] as? Double) ?? 1.0)
                let color = parseColor(s["color"] as? String).withAlphaComponent(max(0, min(1, alpha)))
                let fill = (s["fill"] as? Bool) ?? true
                let strokeW = CGFloat(max(1.0, min(80.0, (s["stroke_width"] as? Double) ?? 8.0)))

                cg.saveGState()
                cg.setFillColor(color.cgColor)
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(strokeW)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)

                func num(_ k: String, _ def: Double = 0) -> CGFloat {
                    if let d = s[k] as? Double { return CGFloat(d) }
                    if let i = s[k] as? Int { return CGFloat(i) }
                    return CGFloat(def)
                }

                switch kind {
                case "circle":
                    let cx = num("x", 512), cy = num("y", 512), r = num("r", 100)
                    let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                    if fill { cg.fillEllipse(in: rect) } else { cg.strokeEllipse(in: rect) }

                case "oval":
                    let rect = CGRect(x: num("x", 200), y: num("y", 200), width: num("w", 200), height: num("h", 140))
                    if fill { cg.fillEllipse(in: rect) } else { cg.strokeEllipse(in: rect) }

                case "rect", "round_rect":
                    let rect = CGRect(x: num("x", 100), y: num("y", 100), width: num("w", 200), height: num("h", 200))
                    let rad = num("radius", kind == "round_rect" ? 24 : 0)
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: rad)
                    if fill { path.fill() } else { path.lineWidth = strokeW; path.stroke() }

                case "line":
                    cg.move(to: CGPoint(x: num("x1"), y: num("y1")))
                    cg.addLine(to: CGPoint(x: num("x2", 100), y: num("y2", 100)))
                    cg.strokePath()

                case "arc":
                    let x = num("x", 200), y = num("y", 200), w = num("w", 200), h = num("h", 200)
                    let cx = x + w / 2, cy = y + h / 2, r = min(w, h) / 2
                    let startRad = num("start_angle", 0) * .pi / 180.0
                    let endRad = (num("start_angle", 0) + num("sweep_angle", 180)) * .pi / 180.0
                    cg.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: startRad, endAngle: endRad, clockwise: false)
                    if fill { cg.fillPath() } else { cg.strokePath() }

                case "polygon", "triangle":
                    if let pts = s["points"] as? [[Any]], pts.count >= 3 {
                        for (idx, pt) in pts.enumerated() where pt.count >= 2 {
                            let px = (pt[0] as? Double) ?? Double(pt[0] as? Int ?? 0)
                            let py = (pt[1] as? Double) ?? Double(pt[1] as? Int ?? 0)
                            let p = CGPoint(x: px, y: py)
                            if idx == 0 { cg.move(to: p) } else { cg.addLine(to: p) }
                        }
                        cg.closePath()
                        if fill { cg.fillPath() } else { cg.strokePath() }
                    }

                case "text":
                    if let txt = s["text"] as? String, !txt.isEmpty {
                        let fontSize = max(16, min(200, num("size", 56)))
                        let attrs: [NSAttributedString.Key: Any] = [
                            .font: UIFont.boldSystemFont(ofSize: fontSize),
                            .foregroundColor: color
                        ]
                        let ns = txt as NSString
                        let sz = ns.size(withAttributes: attrs)
                        ns.draw(at: CGPoint(x: num("x", 512) - sz.width / 2, y: num("y", 512) - sz.height / 2), withAttributes: attrs)
                    }
                default:
                    break
                }
                cg.restoreGState()
            }
        }
        return saveImageAndBuildPreview(img, title: title)
    }

    static func decodeImageDataAndSave(_ data: Data, title: String) -> RenderedArtwork? {
        guard let img = UIImage(data: data) else { return nil }
        return saveImageAndBuildPreview(img, title: title)
    }

    static func saveImageAndBuildPreview(_ img: UIImage, title: String) -> RenderedArtwork? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("drawings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("pocket_art_\(Int(Date().timeIntervalSince1970 * 1000)).png")
        guard let png = img.pngData() else { return nil }
        try? png.write(to: fileURL, options: .atomic)

        // Save copy to iPhone Photos library asynchronously if authorized
        DispatchQueue.main.async {
            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
        }

        let previewW = 160
        let previewH = 160
        let rgb565 = imageToRgb565Le(img, width: previewW, height: previewH)
        return RenderedArtwork(
            title: title.isEmpty ? "小智画作" : title,
            localPngPath: fileURL.path,
            esp32Rgb565: rgb565,
            previewWidth: previewW,
            previewHeight: previewH
        )
    }

    private static func imageToRgb565Le(_ img: UIImage, width: Int, height: Int) -> Data {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        rgba.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                if let cgImg = img.cgImage {
                    ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
            }
        }
        var out = Data(capacity: width * height * 2)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = UInt16(rgba[i])
            let g = UInt16(rgba[i + 1])
            let b = UInt16(rgba[i + 2])
            let rgb565: UInt16 = ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3)
            out.append(UInt8(rgb565 & 0xFF))
            out.append(UInt8((rgb565 >> 8) & 0xFF))
        }
        return out
    }
}
