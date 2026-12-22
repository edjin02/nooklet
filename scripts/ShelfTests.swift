import AppKit

@main enum ShelfTests {
  @MainActor static func main() async throws {
    let fm = FileManager.default
    let token = UUID().uuidString
    let root = fm.temporaryDirectory.appendingPathComponent(token)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let settings = UserDefaults(suiteName: token)!
    defer {
      settings.removePersistentDomain(forName: token)
      try? fm.removeItem(at: root)
    }
    let owned = root.appendingPathComponent("owned")
    let service = TemporaryFileStorageService(directory: owned)
    let persistence = ShelfPersistenceService(directory: root)
    let store = ShelfStateViewModel(
      persistence: persistence, preferences: settings, ownedRoot: owned)
    precondition(store.isEmpty)
    for n in [0, 1, 7, 8, 128] {
      precondition(
        ShelfStateViewModel.shouldStack(count: n, all: false, browsing: false) == (n >= 8))
      precondition(!ShelfStateViewModel.shouldStack(count: n, all: true, browsing: false))
      precondition(!ShelfStateViewModel.shouldStack(count: n, all: false, browsing: true))
    }
    for (name, kind) in [
      ("Screenshot 123.png", "Screenshots"), ("a.png", "Images"), ("a.pdf", "Documents"),
      ("a.xlsx", "Spreadsheets"), ("a.zip", "Archives"), ("a.unknownfixture", "Other"),
    ] {
      precondition(
        ShelfItem.category(for: root.appendingPathComponent(name)) == kind,
        name + ShelfItem.category(for: root.appendingPathComponent(name)))
    }
    let notes = (0..<128).map { ShelfItem(kind: .text(string: "note \($0)")) }
    store.add(notes)
    store.add(notes)
    precondition(store.items.count == 128)
    let selection = ShelfSelectionModel.shared
    selection.selectSingle(notes[0])
    selection.shiftSelect(to: notes[3], in: notes)
    precondition(selection.selectedIDs.count == 4)
    store.reorder([notes[2].id], before: notes[0].id, collection: nil)
    let c = ShelfCollection(name: "Work", symbol: "star", color: 1)
    let d = ShelfCollection(name: "Travel", symbol: "heart", color: 2)
    store.collections = [c, d]
    for note in notes.prefix(3) { store.edit(note) { $0.collections = [c.id, d.id] } }
    store.reorder([notes[0].id], before: notes[2].id, collection: c.id)
    precondition(
      store.members(c.id).first?.id == notes[0].id && store.members(d.id).first?.id == notes[2].id)
    let before = store.items
    store.remove(Array(notes.prefix(4)))
    store.undo()
    precondition(store.items == before)
    store.edit(notes[0]) {
      $0.pinned = true
      $0.note = true
      $0.kind = .text(string: "edited")
    }
    let dragged = Array(notes.prefix(2))
    store.finishedDrag(dragged, succeeded: true, internalDrop: true, autoRemove: true)
    store.finishedDrag(dragged, succeeded: false, internalDrop: false, autoRemove: true)
    store.finishedDrag(dragged, succeeded: true, internalDrop: false, autoRemove: false)
    precondition(store.items.count == 128)
    store.finishedDrag(dragged, succeeded: true, internalDrop: false, autoRemove: true)
    precondition(store.items.count == 127 && store.items.contains(where: { $0.id == notes[0].id }))
    store.undo()
    store.expire(now: Date().addingTimeInterval(4000))
    precondition(store.items.count == 128)
    settings.set(1, forKey: "shelfCleanup")
    store.expire(now: Date().addingTimeInterval(4000))
    precondition(store.items.count == 1 && store.items[0].isPinned)
    store.undo()
    let reopened = ShelfStateViewModel(
      persistence: persistence, preferences: settings, ownedRoot: owned)
    precondition(
      reopened.items.count == 128 && reopened.collections.count == 2
        && reopened.items[1].displayName == "edited")
    let image = root.appendingPathComponent("Screenshot Original.png")
    let ctx = CGContext(
      data: nil, width: 720, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for i in 0..<5 {
      ctx.setFillColor(red: CGFloat(i) / 5, green: 1, blue: 1, alpha: 1)
      ctx.fill(CGRect(x: i * 144, y: 0, width: 144, height: 160))
    }
    let blank = root.appendingPathComponent("blank.png")
    try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
      .write(to: blank)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    ("Project Sunrise" as NSString).draw(
      at: NSPoint(x: 30, y: 35),
      withAttributes: [.font: NSFont.boldSystemFont(ofSize: 64), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(
      using: .png, properties: [:])!
    try data.write(to: image)
    let renderer = ShelfRenderer.shared
    let palette = await renderer.palette(blank)
    precondition(palette.count == 5)
    let recognized = await renderer.recognize(image)
    print("Recognized", recognized)
    precondition(recognized.contains("Sunrise"))
    let unreadable = await renderer.recognize(blank)
    precondition(ShelfRenderer.filename(unreadable) == nil)
    precondition(ShelfRenderer.filename("Project: Sunrise / ?") == "Project-Sunrise")
    let marks = ["Box", "Arrow", "Text", "Blur"].map {
      ShelfMark(tool: $0, start: .init(x: 0.1, y: 0.2), end: .init(x: 0.6, y: 0.8), text: "Label")
    }
    let edited = await renderer.render(
      [image], vertical: true, gap: 0, marks: marks, preview: false)
    precondition(edited?.width == 720)
    for v in [true, false] {
      let result = await renderer.render(
        [image, blank], vertical: v, gap: 7, marks: [], preview: false)
      precondition(result?.width == (v ? 720 : 1447) && result?.height == (v ? 327 : 160))
    }
    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    let frame = CGRect(x: 30, y: 45, width: 580, height: 120)
    precondition(ShelfDropZone.destination(at: CGPoint(x: 320,y: 10), in: .zero) == .keep)
    precondition(ShelfDropZone.destination(at: CGPoint(x: 100,y: 10), in: frame) == .keep)
    precondition(ShelfDropZone.destination(at: CGPoint(x: 320,y: 100), in: frame) == .keep)
    precondition(ShelfDropZone.destination(at: CGPoint(x: 95,y: 100), in: frame) == .share)
    precondition(ShelfDropZone.destination(at: CGPoint(x: 500,y: 100), in: frame) == .actions)
    pb.clearContents()
    precondition(pb.writeObjects([image as NSURL,blank as NSURL]))
    let dropped = ShelfDropService.files(on:pb)
    precondition(dropped.compactMap { $0.URL?.lastPathComponent } == [image.lastPathComponent,blank.lastPathComponent])
    precondition(dropped.allSatisfy { !$0.isTemporary })
    let providers = [image,blank].map { NSItemProvider(object:$0 as NSURL) }
    let imported = await ShelfDropService.items(from:providers)
    precondition(imported.map(\.identityKey) == dropped.map(\.identityKey))
    store.add(dropped)
    store.add(imported)
    precondition(store.items.count == 130)
    print("Finder URL, provider fallback, deduplication and zone tests passed")
    for (type, expected) in [
      ("text", "Snippets"), ("url", "Links"), ("file", "Screenshots"), ("image", "Screenshots"),
    ] {
      pb.clearContents()
      switch type {
      case "text": pb.setString("Hello", forType: .string)
      case "url": pb.writeObjects([NSURL(string: "https://example.org/")!])
      case "file": pb.writeObjects([image as NSURL])
      default: pb.setData(data, forType: .png)
      }
      let batch = await ShelfDropService.clipboard(pb, storage: service)
      precondition(batch.first?.category == expected, "Paste: \(type)")
    }
    let original = try Bookmark(url: image)
    let old: [String: Any] = [
      "kind": ["type": "file", "value": original.data.base64EncodedString()],
      "id": UUID().uuidString, "isTemporary": false,
    ]
    var temp = old
    temp["id"] = UUID().uuidString
    temp["isTemporary"] = true
    try JSONSerialization.data(withJSONObject: [old, temp]).write(
      to: root.appendingPathComponent("items.json"))
    let migrated = ShelfStateViewModel(
      persistence: persistence, preferences: settings, ownedRoot: owned)
    precondition(
      migrated.items.count == 2 && migrated.items[0].kind == .file(bookmark: original.data))
    precondition(
      migrated.items[1].URL?.resolvingSymlinksInPath().path.hasPrefix(
        owned.resolvingSymlinksInPath().path) == true)
    migrated.remove(migrated.items)
    migrated.undo()
    migrated.remove(migrated.items)
    service.removeTemporaryFileIfNeeded(at: image)
    let unchanged = try Data(contentsOf: image)
    precondition(unchanged == data)
    do {
      _ = try ShelfRenderer.rename(image, to: blank)
      fatalError("Overwrote existing file")
    } catch {}
    let dest = root.appendingPathComponent("Sunrise.png")
    let updated = try ShelfRenderer.rename(image, to: dest)
    precondition(Bookmark(data: updated).resolveURL()?.lastPathComponent == "Sunrise.png")
    print("Shelf tests passed")
  }
}
