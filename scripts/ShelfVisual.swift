import SwiftUI

@testable import Nooklet

@main enum ShelfVisual {
  @MainActor static func main() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let key = UUID().uuidString
    let prefs = UserDefaults(suiteName: key)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(key)
    defer {
      try? FileManager.default.removeItem(at: root)
      prefs.removePersistentDomain(forName: key)
    }
    let model = ShelfStateViewModel(
      persistence: ShelfPersistenceService(directory: root), preferences: prefs, ownedRoot: root)
    let vm = BoringViewModel()
    let window = BoringNotchSkyLightWindow(
      contentRect: CGRect(x: 0, y: 0, width: 580, height: 120),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    precondition(!window.canBecomeKey)
    print(NSScreen.screens.map { ($0.localizedName, $0.frame) })
    for (n, page) in [
      (0, ShelfView.Page.shelf), (1, .shelf), (7, .shelf), (8, .shelf), (80, .shelf),
      (81, .preview), (82, .note), (83, .collection), (84, .actions), (85, .shelf),
    ] {
      let height: CGFloat = page == .shelf ? 120 : 305
      if n == 81 {
        let fixture = URL(fileURLWithPath: ".build/shelf-7.png")
        model.add([ShelfItem(kind: .file(bookmark: try Bookmark(url: fixture).data))])
      }
      let batch = (model.items.count..<n).map { i in
        i % 2 == 0
          ? ShelfItem(kind: .text(string: "Sample note number \(i)"))
          : ShelfItem(kind: .link(url: URL(string: "https://example.org/\(i)")!))
      }
      model.add(batch)
      let screen = NSScreen.screens[n % NSScreen.screens.count]
      window.setFrameOrigin(NSPoint(x: screen.frame.midX - 290, y: screen.frame.midY))
      vm.shelfZone = n == 85 ? .keep : nil
      let shelf = ShelfView(store: model, page: page, all: n == 85)
      let view = NSHostingView(
        rootView: shelf.environmentObject(vm).frame(width: 580, height: height).background(.black)
          .environment(\.colorScheme, .dark))
      view.frame = CGRect(x: 0, y: 0, width: 580, height: height)
      window.setContentSize(view.frame.size)
      window.contentView = view
      view.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.4))
      guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError() }
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: ".build/shelf-\(n).png"))
      print(n, view.bounds, window.screen?.localizedName ?? "no screen")
      precondition(!window.canBecomeKey)
      if n == 85 {
        let event = NSEvent.mouseEvent(
          with: .leftMouseDown, location: NSPoint(x: 430, y: 14), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        app.sendEvent(event)
        print("Shelf click allows keyboard", window.canBecomeKey)
        precondition(window.canBecomeKey)
        let usage = NSHostingView(rootView: UsageView().frame(width: 580))
        window.contentView = usage
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        precondition(!window.canBecomeKey && usage.fittingSize.height > 0)
        print("AI Usage height", usage.fittingSize.height)
        print(
          "Released keyboard", !window.canBecomeKey, "foreground unchanged",
          front == NSWorkspace.shared.frontmostApplication?.processIdentifier)
      }
    }
  }
}
