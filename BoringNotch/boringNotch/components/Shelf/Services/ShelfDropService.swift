//
//  ShelfDropService.swift
//  boringNotch
//
//  Created by Alexander on 2025-09-26.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

enum ShelfDropZone: Int, CaseIterable {
  case share, keep, actions

  static func destination(at point: CGPoint, in frame: CGRect) -> Self {
    // A quick drop on the tucked notch, header or margins always keeps the files.
    guard frame.contains(point), frame.width > 0 else { return .keep }
    let fraction = (point.x - frame.minX) / frame.width
    if fraction < 1.0 / 3 { return .share }
    if fraction > 2.0 / 3 { return .actions }
    return .keep
  }
}

struct ShelfDropService {
  // Finder grants access at drop time. Capture every URL before the drag session ends.
  @MainActor static func files(on board: NSPasteboard) -> [ShelfItem] {
    let urls = board.readObjects(forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return urls.compactMap { url in
      url.accessSecurityScopedResource { source in
        createBookmark(for: source).map { ShelfItem(kind: .file(bookmark: $0)) }
      }
    }
  }

  @MainActor
  static func clipboard(_ pb: NSPasteboard, storage: TemporaryFileStorageService = .shared) async
    -> [ShelfItem]
  {
    let files = files(on: pb)
    if !files.isEmpty { return files }
    if pb.types?.contains(.URL) == true, let url = NSURL(from: pb) as URL?, !url.isFileURL,
      url.scheme != nil
    {
      return [ShelfItem(kind: .link(url: url))]
    }
    if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
      let png = await Task.detached {
        NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
      }.value
      if let png,
        let url = await storage.createTempFile(for: .data(png, suggestedName: "Screenshot.png")),
        let bookmark = createBookmark(for: url)
      {
        return [ShelfItem(kind: .file(bookmark: bookmark), isTemporary: true)]
      }
    }
    if let s = pb.string(forType: .string), !s.isEmpty {
      if let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
        !s.contains(where: \.isWhitespace)
      {
        return [ShelfItem(kind: .link(url: url))]
      }
      return [ShelfItem(kind: .text(string: s))]
    }
    return []
  }

  static func items(from providers: [NSItemProvider]) async -> [ShelfItem] {
    var results: [ShelfItem] = []

    for provider in providers {
      if let item = await processProvider(provider) {
        results.append(item)
      }
    }

    return results
  }

  private static func processProvider(_ provider: NSItemProvider) async -> ShelfItem? {
    if let actualFileURL = await provider.extractFileURL() {
      if let bookmark = createBookmark(for: actualFileURL) {
        return await ShelfItem(kind: .file(bookmark: bookmark), isTemporary: false)
      }
      return nil
    }

    if let url = await provider.extractURL() {
      if url.isFileURL {
        if let bookmark = createBookmark(for: url) {
          return await ShelfItem(kind: .file(bookmark: bookmark), isTemporary: false)
        }
      } else {
        return await ShelfItem(kind: .link(url: url), isTemporary: false)
      }
      return nil
    }

    if let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) }).first(where: {
      $0.conforms(to: .image)
    }) {
      let data: Data? = await withCheckedContinuation { continuation in
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
          continuation.resume(returning: data)
        }
      }
      var name = provider.suggestedName ?? "Image"
      if (name as NSString).pathExtension.isEmpty {
        name += "." + (type.preferredFilenameExtension ?? "png")
      }
      if let data,
        let url = await TemporaryFileStorageService.shared.createTempFile(
          for: .data(data, suggestedName: name)),
        let bookmark = createBookmark(for: url)
      {
        return await ShelfItem(kind: .file(bookmark: bookmark), isTemporary: true)
      }
    }
    if let text = await provider.extractText() {
      return await ShelfItem(kind: .text(string: text), isTemporary: false)
    }

    if let data = await provider.loadData() {
      if let tempDataURL = await TemporaryFileStorageService.shared.createTempFile(
        for: .data(data, suggestedName: provider.suggestedName)),
        let bookmark = createBookmark(for: tempDataURL)
      {
        return await ShelfItem(kind: .file(bookmark: bookmark), isTemporary: true)
      }
      return nil
    }

    if let fileURL = await provider.extractItem() {
      if let bookmark = createBookmark(for: fileURL) {
        return await ShelfItem(kind: .file(bookmark: bookmark), isTemporary: false)
      }
    }

    return nil
  }

  private static func createBookmark(for url: URL) -> Data? {
    return (try? Bookmark(url: url))?.data
  }
}
