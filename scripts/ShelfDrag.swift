import SwiftUI

@testable import Nooklet

final class Fixture: NSObject, NSDraggingInfo {
  var draggingDestinationWindow: NSWindow?
  var draggingSourceOperationMask: NSDragOperation { .copy }
  var draggingLocation = CGPoint(x: 290, y: 60)
  var draggedImageLocation: CGPoint { draggingLocation }
  var draggedImage: NSImage? { nil }
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingSource: Any? { nil }
  var draggingSequenceNumber = 101
  var draggingFormation: NSDraggingFormation = .none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func resetSpringLoading() {}
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {
    for (i, item) in (draggingPasteboard.pasteboardItems ?? []).enumerated() {
      var stop: ObjCBool = false
      block(NSDraggingItem(pasteboardWriter: item), i, &stop)
      if stop.boolValue { break }
    }
  }
}
@main enum Test {
  @MainActor static func main() throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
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
    let info = Fixture()
    defer { info.draggingPasteboard.releaseGlobally() }
    let file = root.appendingPathComponent("Finder drop.txt")
    try Data("test".utf8).write(to: file)
    info.draggingPasteboard.writeObjects([file as NSURL])
    let window = NSPanel(
      contentRect: CGRect(x: 0, y: 0, width: 580, height: 120),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    info.draggingDestinationWindow = window
    let view = NSHostingView(
      rootView: ShelfView(store: model).frame(width: 580, height: 120).coordinateSpace(
        name: "notchDrop"
      ).onDrop(
        of: ShelfReceiver.types,
        delegate: ShelfReceiver(vm: vm, enabled: true, board: info.draggingPasteboard)
      ).environmentObject(vm))
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    func registered(_ v: NSView) -> [NSView] {
      (v.registeredDraggedTypes.isEmpty ? [] : [v]) + v.subviews.flatMap { registered($0) }
    }
    func drop() {
      guard
        let target = registered(view).first(where: {
          $0.registeredDraggedTypes.contains(.fileURL)
            || $0.registeredDraggedTypes.contains(.init("public.data"))
        })
      else { fatalError("Missing file drop receiver") }
      precondition(target.draggingEntered(info).contains(.copy))
      precondition(target.draggingUpdated(info).contains(.copy) && vm.shelfZone == .keep)
      precondition(target.prepareForDragOperation(info))
      precondition(target.performDragOperation(info))
      target.concludeDragOperation(info)
      RunLoop.current.run(until: Date().addingTimeInterval(0.35))
      precondition(vm.shelfZone == nil)
    }
    drop()
    precondition(
      model.items.count == 1 && model.items[0].URL?.lastPathComponent == file.lastPathComponent)
    let second = root.appendingPathComponent("Second file.csv")
    try Data("a,b".utf8).write(to: second)
    info.draggingSequenceNumber += 1
    info.draggingPasteboard.clearContents()
    info.draggingPasteboard.writeObjects([file as NSURL, second as NSURL])
    drop()
    precondition(
      model.items.count == 2 && model.items[1].URL?.lastPathComponent == second.lastPathComponent)
    precondition(model.items.allSatisfy { !$0.isTemporary })
    print("Native Shelf drop tests passed for empty and populated galleries")
  }
}
