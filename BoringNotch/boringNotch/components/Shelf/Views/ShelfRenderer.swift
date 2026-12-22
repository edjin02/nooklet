import CoreImage
import CoreText
import ImageIO
import SwiftUI
import Vision

struct ShelfMark: Equatable {
  var tool: String
  var start, end: CGPoint  // Normalized, top-left coordinates
  var text: String
}

struct Swatch: Identifiable {
  let r, g, b: Int
  var id: String { String(format: "#%02X%02X%02X", r, g, b) }
  var rgb: String { "rgb(\(r), \(g), \(b))" }
  var color: Color { Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255) }
}

// Serial execution bounds peak memory when a whole group of screenshots arrives.
actor ShelfRenderer {
  static let shared = ShelfRenderer()
  private let ci = CIContext()
  func recognize(_ url: URL) -> String {
    url.accessSecurityScopedResource { source in
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .fast
      try? VNImageRequestHandler(url: source).perform([request])
      return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(
        separator: "\n") ?? ""
    }
  }
  static func filename(_ text: String) -> String? {
    let words = text.split { !$0.isLetter && !$0.isNumber }.prefix(8)
    let name = String(words.joined(separator: "-").prefix(64))
    return name.isEmpty ? nil : name
  }

  static func rename(_ source: URL, to target: URL) throws -> Data {
    try source.accessSecurityScopedResource { source in
      guard !FileManager.default.fileExists(atPath: target.path) else {
        throw CocoaError(.fileWriteFileExists)
      }
      try FileManager.default.moveItem(at: source, to: target)
      do { return try Bookmark(url: target).data } catch {
        try FileManager.default.moveItem(at: target, to: source)
        throw error
      }
    }
  }

  func metadata(_ url: URL) -> String {
    url.accessSecurityScopedResource { source in
      var parts = [source.pathExtension.uppercased()]
      if let bytes = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize {
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
      }
      if let src = CGImageSourceCreateWithURL(source as CFURL, nil),
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
        let w = props[kCGImagePropertyPixelWidth], let h = props[kCGImagePropertyPixelHeight]
      {
        parts.append("\(w) × \(h)")
      }
      return parts.joined(separator: " · ")
    }
  }

  private func image(_ url: URL, limit: Int? = nil) -> CGImage? {
    url.accessSecurityScopedResource { source in
      guard let src = CGImageSourceCreateWithURL(source as CFURL, nil) else { return nil }
      var options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
      ]
      if let limit { options[kCGImageSourceThumbnailMaxPixelSize] = limit }
      return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }
  }

  func palette(_ url: URL) -> [Swatch] {
    guard let image = image(url, limit: 100),
      let ctx = CGContext(
        data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self)
    else { return [] }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    var bins: [Int: (Int, Int, Int, Int)] = [:]
    for i in stride(from: 0, to: 16384, by: 4) where bytes[i + 3] > 127 {
      let r = Int(bytes[i])
      let g = Int(bytes[i + 1])
      let b = Int(bytes[i + 2])
      let key = (r >> 5) * 64 + (g >> 5) * 8 + (b >> 5)
      let (n, x, y, z) = bins[key] ?? (0, 0, 0, 0)
      bins[key] = (n + 1, x + r, y + g, z + b)
    }
    var result = bins.values.sorted { $0.0 > $1.0 }.prefix(5).map { n, r, g, b in
      Swatch(r: r / n, g: g / n, b: b / n)
    }
    // Flat artwork can have fewer than five distinct colors. Complete it with tonal variants.
    if let base = result.first {
      let contrast = base.r + base.g + base.b > 382 ? 0 : 255
      for i in 1...8 where result.count < 5 {
        func mix(_ channel: Int) -> Int { (channel * (10 - i) + contrast * i) / 10 }
        let shade = Swatch(r: mix(base.r), g: mix(base.g), b: mix(base.b))
        if !result.contains(where: { $0.id == shade.id }) { result.append(shade) }
      }
    }
    return result
  }

  func render(_ urls: [URL], vertical: Bool, gap: Int, marks: [ShelfMark], preview: Bool)
    -> CGImage?
  {
    var images: [CGImage] = []
    var pixels = 0
    for url in urls {
      guard !Task.isCancelled, let img = image(url, limit: preview ? 1200 : nil) else { return nil }
      pixels += img.width * img.height
      guard pixels <= 80_000_000 else { return nil }
      images.append(img)
    }
    guard !images.isEmpty else { return nil }
    let spacing = gap * (images.count - 1)
    let widths = images.map(\.width)
    let heights = images.map(\.height)
    let w = vertical ? widths.max()! : widths.reduce(spacing, +)
    let h = vertical ? heights.reduce(spacing, +) : heights.max()!
    guard w * h <= 80_000_000,
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    var offset = 0
    for img in images {
      ctx.draw(
        img,
        in: CGRect(
          x: vertical ? 0 : offset, y: vertical ? h - offset - img.height : h - img.height,
          width: img.width, height: img.height))
      offset += (vertical ? img.height : img.width) + gap
    }
    let scale = CGFloat(max(w, h)) / 600
    func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * CGFloat(w), y: (1 - p.y) * CGFloat(h)) }
    let red = CGColor(red: 1, green: 0.18, blue: 0.13, alpha: 1)
    ctx.setStrokeColor(red)
    ctx.setLineWidth(2.5 * scale)
    ctx.setLineCap(.round)
    for mark in marks {
      let a = point(mark.start)
      let b = point(mark.end)
      let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized.integral
        .intersection(CGRect(x: 0, y: 0, width: w, height: h))
      switch mark.tool {
      case "Arrow":
        let angle = atan2(b.y - a.y, b.x - a.x)
        ctx.move(to: a)
        ctx.addLine(to: b)
        for turn in [-0.5, 0.5] {
          ctx.move(to: b)
          ctx.addLine(
            to: CGPoint(
              x: b.x - 12 * scale * cos(angle + turn), y: b.y - 12 * scale * sin(angle + turn)))
        }
        ctx.strokePath()
      case "Box": ctx.stroke(rect)
      case "Text":
        let attrs: [NSAttributedString.Key: Any] = [
          .font: CTFontCreateWithName("Helvetica-Bold" as CFString, 18 * scale, nil),
          .foregroundColor: red,
        ]
        ctx.textPosition = a
        CTLineDraw(
          CTLineCreateWithAttributedString(
            NSAttributedString(string: mark.text, attributes: attrs)), ctx)
      case "Blur":
        guard !rect.isEmpty, let snapshot = ctx.makeImage() else { return nil }
        let blurred = CIImage(cgImage: snapshot).clampedToExtent().applyingGaussianBlur(
          sigma: 10 * scale)
        guard let patch = ci.createCGImage(blurred, from: rect) else { return nil }
        ctx.draw(patch, in: rect)
      default: break
      }
    }
    return ctx.makeImage()
  }

  func output(_ urls: [URL], vertical: Bool, gap: Int, marks: [ShelfMark]) async -> URL? {
    guard let result = render(urls, vertical: vertical, gap: gap, marks: marks, preview: false),
      let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
    else { return nil }
    return await TemporaryFileStorageService.shared.createTempFile(
      for: .data(data, suggestedName: urls.count > 1 ? "Stitched.png" : "Annotated.png"))
  }
}
