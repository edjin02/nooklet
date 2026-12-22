import Defaults
import SwiftUI
import UniformTypeIdentifiers

struct ShelfView: View {
  enum Page { case shelf, preview, note, collection, annotate, stitch, colors, rename, actions }
  @EnvironmentObject var vm: BoringViewModel
  @Environment(\.accessibilityReduceMotion) var reduced
  @Default(.quickShareProvider) var provider: String
  @ObservedObject var store = ShelfStateViewModel.shared
  @ObservedObject var selection = ShelfSelectionModel.shared
  @StateObject var look = QuickLookService()
  @State var page = Page.shelf
  @State var all = false
  @State var group: String?
  @State var searching = false
  @State var query = ""
  @State var draft = ""
  @State var editing: ShelfItem?
  @State var symbol = "folder.fill"
  @State var tint = 0
  @State var status = ""
  @State var busy = false
  @State var host: NSView?
  var zone: Int? { vm.shelfZone?.rawValue }
  @State var holdingGallery = false
  @State var held = UUID()
  @State var stackIndex: Int?
  @State var hovered: UUID?
  @State var insertion: UUID?
  @State var swatches: [Swatch] = []
  @State var staging: [ShelfItem] = []
  @State var stitch: [ShelfItem] = []
  @State var metadata = ""
  @State var statusTask: Task<Void, Never>?
  @FocusState var input: Bool

  var motion: Animation? { reduced ? nil : .spring(response: 0.28, dampingFraction: 0.84) }
  var expanded: Bool { page != .shelf }
  var protected: Bool {
    expanded || searching || busy || look.isQuickLookOpen || selection.isDragging
  }
  var collectionID: UUID? { group.flatMap(UUID.init(uuidString:)) }
  var stacked: Bool {
    ShelfStateViewModel.shouldStack(
      count: store.items.count, all: all,
      browsing: holdingGallery || group != nil || searching || selection.isDragging)
  }
  var visible: [ShelfItem] {
    if searching {
      guard !query.isEmpty else { return store.items }
      let matching = store.collections.filter { $0.name.localizedCaseInsensitiveContains(query) }
        .map(\.id)
      return store.items.filter { item in
        item.displayName.localizedCaseInsensitiveContains(query)
          || item.URL?.absoluteString.localizedCaseInsensitiveContains(query) == true
          || item.recognized?.localizedCaseInsensitiveContains(query) == true
          || item.collections?.isDisjoint(with: matching) == false
      }
    }
    if let collectionID { return store.members(collectionID) }
    if let group {
      return store.items.filter { group == "Pinned" ? $0.isPinned : $0.category == group }
    }
    return store.items
  }
  var selected: [ShelfItem] { selection.selectedItems(in: visible) }
  var current: ShelfItem? { selected.first ?? visible.last }
  var targets: [ShelfItem] {
    if !staging.isEmpty { return staging }
    return selected.isEmpty ? Array(visible.suffix(1)) : selected
  }

  var body: some View {
    VStack(spacing: 5) {
      if expanded { studio.frame(height: 305) } else { gallery }
    }
    .font(.system(size: 11, weight: .medium))
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
    .background(ShelfKeyboard(host: $host, handle: key))
    .overlay { if zone != nil { zones.allowsHitTesting(false) } }
    .overlay(alignment: .bottom) {
      if !status.isEmpty {
        Text(status).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5)
          .background(.thinMaterial, in: Capsule()).allowsHitTesting(false)
      }
    }
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named("notchDrop"))
    } action: { frame in
      vm.shelfDropFrame = frame
    }
    .onReceive(vm.shelfDrops) { destination, files, providers in
      receive(destination, files: files, providers: providers)
    }
    .animation(motion, value: page)
    .animation(motion, value: zone)
    .animation(motion, value: group)
    .animation(motion, value: stacked)
    .animation(motion, value: store.items.map(\.id))
    .quickLookPresenter(using: look)
    .onChange(of: expanded, initial: true) { vm.shelfExpanded = expanded }
    .onChange(of: selection.isDragging) {
      if !selection.isDragging {
        insertion = nil
        hovered = nil
      }
    }
    .onChange(of: protected) {
      vm.shelfActive = protected
      if protected {
        store.holds.insert(held)
      } else {
        store.holds.remove(held)
        vm.closeIfOutside()
      }
    }
    .onChange(of: selection.selectedIDs) {
      if look.isQuickLookOpen { look.updateSelection(urls: selected.compactMap(\.URL)) }
    }
    .onChange(of: hovered) {
      if hovered == nil { holdingGallery = false }
    }
    .onChange(of: store.items.count) { old, new in
      if old < 8 && new >= 8 && hovered != nil { holdingGallery = true }
      if store.items.count < 8 && !protected { all = false }
      if visible.isEmpty && collectionID == nil && !searching { group = nil }
    }
    .onDisappear {
      (host?.window as? BoringNotchSkyLightWindow)?.endShelfKeyboard()
      vm.shelfDropFrame = .zero
      vm.shelfActive = false
      vm.shelfExpanded = false
      store.holds.remove(held)
      look.hide()
      statusTask?.cancel()
      discardStaging()
    }
    .task(id: store.items.map(\.id)) {
      for item in store.items where item.recognized == nil && item.isImage {
        guard !Task.isCancelled else { break }
        if let url = item.fileURL {
          let text = await ShelfRenderer.shared.recognize(url)
          guard !Task.isCancelled else { break }
          store.edit(item) {
            $0.recognized = text
            $0.suggestion = ShelfRenderer.filename(text)
          }
        }
      }
    }
  }

  func key(_ event: NSEvent) -> Bool {
    if event.keyCode == 53 {
      if expanded {
        back()
      } else if searching {
        searching = false
        query = ""
      } else if group != nil {
        group = nil
      } else {
        vm.close()
      }
      return true
    }
    if let editor = event.window?.firstResponder as? NSTextView {
      guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
      else { return false }
      switch event.charactersIgnoringModifiers {
      case "v": editor.paste(nil)
      case "c": editor.copy(nil)
      case "a": editor.selectAll(nil)
      case "x": editor.cut(nil)
      case "z": editor.undoManager?.undo()
      default: return false
      }
      return true
    }
    guard !busy else { return false }
    if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
      switch event.charactersIgnoringModifiers {
      case "v" where !expanded: paste()
      case "z" where !store.removed.isEmpty: store.undo()
      case "f" where !expanded: search()
      default: return false
      }
      return true
    }
    guard page == .preview || page == .shelf, let current else { return false }
    if event.keyCode == 49 {
      quickLook()
      return true
    }
    if [123, 124].contains(event.keyCode), let index = visible.firstIndex(of: current) {
      selection.selectSingle(
        visible[max(0, min(visible.count - 1, index + (event.keyCode == 123 ? -1 : 1)))])
      return true
    }
    return false
  }

  func search() {
    searching.toggle()
    query = ""
    input = searching
  }
  func back() {
    guard !busy else { return }
    discardStaging()
    page = .shelf
    editing = nil
    input = false
  }
  func discardStaging() {
    let pending = staging.filter { item in
      item.isTemporary && !store.items.contains(where: { $0.id == item.id })
    }
    if !pending.isEmpty {
      Task {
        // A picker or action may still be reading an incoming image.
        try? await Task.sleep(for: .seconds(30))
        while SharingStateManager.shared.preventNotchClose {
          try? await Task.sleep(for: .seconds(1))
        }
        for item in pending
        where !store.items.contains(where: { $0.identityKey == item.identityKey }) {
          item.cleanupStoredData()
        }
      }
    }
    staging = []
  }
  func report(_ message: String) {
    status = message
    statusTask?.cancel()
    statusTask = Task {
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { status = "" }
    }
  }
  func copy(_ string: String) {
    NSPasteboard.general.clearContents()
    if NSPasteboard.general.setString(string, forType: .string) {
      report("Copied")
    }
  }
  func accept(_ batch: [ShelfItem]) {
    guard !batch.isEmpty else {
      report("Nothing supported")
      return
    }
    store.add(batch)
    let keys = Set(batch.map(\.identityKey))
    let saved = store.items.filter { keys.contains($0.identityKey) }
    if let collectionID {
      for item in saved {
        store.edit(item) { $0.collections = ($0.collections ?? []).union([collectionID]) }
      }
    } else {
      group = nil
    }
    searching = false
    query = ""
    selection.clear()
    for item in saved { selection.toggle(item) }
  }
  func generated(_ url: URL?) {
    guard let url, let data = try? Bookmark(url: url).data else {
      report("Couldn’t create file")
      return
    }
    accept([ShelfItem(kind: .file(bookmark: data), isTemporary: true)])
    back()
  }
  func paste() {
    busy = true
    Task {
      let batch = await ShelfDropService.clipboard(.general)
      busy = false
      accept(batch)
    }
  }
}
