import SwiftUI
import UniformTypeIdentifiers

struct ShelfKeyboard: NSViewRepresentable {
  @Binding var host: NSView?
  var handle: (NSEvent) -> Bool
  class Listener: NSView {
    var handler: ((NSEvent) -> Bool)?
    var monitor: Any?
    override func viewWillMove(toWindow newWindow:NSWindow?) {
      if window !== newWindow { (window as? BoringNotchSkyLightWindow)?.endShelfKeyboard() }
      super.viewWillMove(toWindow:newWindow)
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
      guard let panel = window as? BoringNotchSkyLightWindow else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) {
        [weak self, weak panel] event in
        guard let self, let panel, event.window === panel else { return event }
        if event.type == .leftMouseDown, bounds.contains(convert(event.locationInWindow, from: nil))
        {
          panel.shelfKeyboard = true
          panel.makeKey()
        } else if event.type == .keyDown, panel.isKeyWindow, self.handler?(event) == true {
          return nil
        }
        return event
      }
    }
  }
  func makeNSView(context: Context) -> Listener {
    let view = Listener()
    DispatchQueue.main.async { host = view }
    return view
  }
  func updateNSView(_ view: Listener, context: Context) { view.handler = handle }
  static func dismantleNSView(_ view: Listener, coordinator: ()) {
    view.handler = nil
    (view.window as? BoringNotchSkyLightWindow)?.endShelfKeyboard()
  }
}

extension UTType {
  static let shelfReorder = UTType(exportedAs: "app.nooklet.macos.shelf-reorder")
}

// Keep this receiver mounted across the entire tucked-to-open transition.
@MainActor
struct ShelfReceiver: DropDelegate {
  static let types: [UTType] = [.fileURL, .url, .image, .plainText, .data]
  let vm: BoringViewModel
  let enabled: Bool
  var board = NSPasteboard(name: .drag)

  func validateDrop(info: DropInfo) -> Bool {
    enabled && !ShelfSelectionModel.shared.isDragging && !vm.shelfExpanded
  }

  func dropEntered(info: DropInfo) {
    vm.dragDetectorTargeting = true
    if vm.notchState == .closed || vm.coordinator.currentView != .shelf { vm.showDropShelf() }
    highlight(info)
  }

  private func highlight(_ info: DropInfo) {
    let zone = ShelfDropZone.destination(at: info.location, in: vm.shelfDropFrame)
    if vm.shelfZone != zone { vm.shelfZone = zone }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    highlight(info)
    return DropProposal(operation: .copy)
  }

  func dropExited(info: DropInfo) {
    vm.shelfZone = nil
    vm.dragDetectorTargeting = false
  }

  func performDrop(info: DropInfo) -> Bool {
    defer { dropExited(info: info) }
    guard validateDrop(info: info) else { return false }
    let providers = info.itemProviders(for: Self.types)
    // SwiftUI may advertise only the document's content type (PNG, text, etc.).
    // Finder's native pasteboard still contains the original file URLs.
    let files = board.types?.contains(.fileURL) == true ? ShelfDropService.files(on: board) : []
    guard !files.isEmpty || !providers.isEmpty else { return false }
    vm.dropEvent = true
    let destination = ShelfDropZone.destination(at: info.location, in: vm.shelfDropFrame)
    if vm.shelfDropFrame.isEmpty {
      // The user may release before the Shelf has finished appearing.
      if files.isEmpty { ShelfStateViewModel.shared.load(providers) }
      else { ShelfStateViewModel.shared.add(files) }
    } else {
      vm.shelfDrops.send((destination, files, providers))
    }
    return true
  }
}

extension ShelfView {
  func receive(_ zone: ShelfDropZone, files: [ShelfItem], providers: [NSItemProvider]) {
    if zone == .keep && !files.isEmpty { accept(files); return }
    busy = true
    Task { @MainActor in
      defer { busy = false }
      let items = files.isEmpty ? await ShelfDropService.items(from: providers) : files
      guard !items.isEmpty else { report("Couldn’t read the drop"); return }
      switch zone {
      case .keep: accept(items)
      case .share:
        await QuickShareService.shared.shareDroppedItems(items, using: shareProvider, from: host)
      case .actions:
        staging = items
        page = .actions
      }
    }
  }
}

struct ShelfThumb: View {
  var item: ShelfItem
  var size: CGFloat
  @State private var image: NSImage?
  var body: some View {
    Group {
      if case .text(let text) = item.kind {
        Text(text).font(.system(size: max(8, size / 20))).foregroundStyle(.primary).padding(6)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .background(
            LinearGradient(
              colors: [.yellow.opacity(0.29), .orange.opacity(0.14)], startPoint: .top,
              endPoint: .bottom))
      } else if case .link(let url) = item.kind {
        VStack {
          Image(systemName: "link").font(.title3).foregroundStyle(.cyan)
          if size > 100 { Text(url.absoluteString).textSelection(.enabled) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(
          LinearGradient(
            colors: [.cyan.opacity(0.22), .indigo.opacity(0.22)], startPoint: .topLeading,
            endPoint: .bottomTrailing))
      } else {
        Image(nsImage: image ?? item.icon).resizable().scaledToFit()
      }
    }
    .frame(width: size, height: size * 0.75)
    .clipShape(RoundedRectangle(cornerRadius: 7))
    .overlay(
      RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(item.fileURL == nil ? 0.14 : 0))
    )
    .task(id: item.URL) {
      if let url = item.fileURL {
        image = await ThumbnailService.shared.thumbnail(
          for: url, size: CGSize(width: size, height: size))
      }
    }
  }
}

extension ShelfView {
  var zones: some View {
    HStack(spacing: 8) {
      ForEach(0..<3, id: \.self) { i in
        VStack(spacing: 7) {
          Image(systemName: ["square.and.arrow.up", "arrow.down", "sparkles"][i]).font(.title2)
          Text(["Share", "Keep", "Actions"][i])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
          zone == i ? Color.accentColor.opacity(0.32) : .white.opacity(0.06),
          in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(zone == i ? Color.accentColor : .clear))
        .scaleEffect(zone == i || reduced ? 1 : 0.93)
      }
    }.padding(.vertical, 3).background(.black)
  }
  var gallery: some View {
    VStack(spacing: 4) {
      if store.isEmpty && !searching && group == nil {
        VStack(spacing: 2) {
          Image(systemName: "tray.and.arrow.down").font(.title2).frame(height: 39)
          Text("Drop something here").font(.system(size: 14, weight: .semibold, design: .rounded))
          Text("Files, images, links or text").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(spacing: 8) {
          if stacked {
            stacks
          } else if visible.isEmpty {
            Text("No items").foregroundStyle(.secondary).frame(maxWidth: .infinity)
          } else {
            strip
          }
          Button {
            share(selected)
          } label: {
            VStack(spacing: 6) {
              Image(systemName: "square.and.arrow.up").font(.title3)
              Text("Share")
            }
            .frame(width: 56, height: 66).background(
              .white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
          }.help(shareProvider.id)
            .onDrop(of: [UTType.shelfReorder], isTargeted: nil) {
              _ in
              guard selection.isDragging else { return false }
              selection.internalDrop = true
              share(selected)
              return true
            }
        }.frame(maxHeight: .infinity)
      }
      toolbar.frame(height: 23)
    }
  }

  func displacement(_ index: Int, in items: [ShelfItem]) -> CGFloat {
    guard !reduced, !selection.isDragging, let hovered,
      let center = items.firstIndex(where: { $0.id == hovered })
    else { return 0 }
    switch index - center {
    case -1: return -4
    case 1: return 4
    default: return 0
    }
  }

  var strip: some View {
    let galleryItems = visible
    return ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 5) {
          ForEach(Array(galleryItems.enumerated()), id: \.element.id) { index, item in
            ShelfItemView(item: item, visible: galleryItems)
              .environmentObject(look)
              .id(item.id)
              .onHover { inside in
                if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
              }
              .offset(x: displacement(index, in: galleryItems))
              .overlay(alignment: .leading) {
                if insertion == item.id { Capsule().fill(.cyan).frame(width: 2, height: 60) }
              }
              .onDrop(
                of: [UTType.shelfReorder],
                delegate: Insertion(shelf: self, item: item))
          }
          if selection.isDragging {
            Color.clear.frame(width: 24).overlay {
              if insertion == held { Capsule().fill(.cyan).frame(width: 2, height: 60) }
            }
            .onDrop(
              of: [UTType.shelfReorder],
              delegate: Insertion(shelf: self, item: nil))
          }
        }.padding(.horizontal, 4)
      }
      .scrollIndicators(.hidden)
      .onChange(of: current?.id, initial: true) { if let id = current?.id { proxy.scrollTo(id) } }
      .animation(motion, value: hovered)
      .animation(motion, value: insertion)
    }
  }

  struct Stack: Identifiable {
    var id: String
    var name: String
    var items: [ShelfItem]
    var icon: String = "square.stack"
    var color: Color = .secondary
  }
  var groups: [Stack] {
    let pinned = store.items.filter(\.isPinned)
    var groups: [Stack] =
      pinned.isEmpty
      ? [] : [Stack(id: "Pinned", name: "Pinned", items: pinned, icon: "pin.fill", color: .orange)]
    let byType = Dictionary(grouping: store.items, by: \.category)
    for key in [
      "Screenshots", "Images", "Documents", "Spreadsheets", "Links", "Snippets", "Archives",
      "Other",
    ] {
      if let items = byType[key] { groups.append(Stack(id: key, name: key, items: items)) }
    }
    for c in store.collections {
      groups.append(
        Stack(
          id: c.id.uuidString, name: c.name, items: store.members(c.id), icon: c.symbol,
          color: colors[c.color]))
    }
    return groups.sorted {
      (store.stackOrder.firstIndex(of: $0.id) ?? .max)
        < (store.stackOrder.firstIndex(of: $1.id) ?? .max)
    }
  }
  var stacks: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, stack in
          VStack(spacing: 4) {
            ZStack {
              RoundedRectangle(cornerRadius: 8).fill(stack.color.opacity(0.16)).frame(
                width: 64, height: 46)
              ForEach(Array(stack.items.prefix(3).enumerated()), id: \.element.id) { i, item in
                ShelfThumb(item: item, size: 68).background(
                  .black, in: RoundedRectangle(cornerRadius: 7)
                )
                .offset(x: CGFloat(i) * 5, y: -CGFloat(i) * 4).zIndex(Double(3 - i))
              }
            }.frame(height: 63)
            HStack(spacing: 4) {
              Image(systemName: stack.icon).foregroundStyle(stack.color)
              Text(stack.name).lineLimit(1)
              Text("\(stack.items.count)").foregroundStyle(.secondary)
            }
          }.frame(width: 118).contentShape(Rectangle())
            .onTapGesture { group = stack.id }
            .gesture(
              DragGesture(minimumDistance: 6).onChanged { value in
                stackIndex = min(
                  groups.count - 1, max(0, index + Int((value.translation.width / 126).rounded())))
              }.onEnded { _ in
                defer { stackIndex = nil }
                guard let dest = stackIndex else { return }
                var order = groups.map(\.id)
                order.insert(order.remove(at: index), at: dest)
                store.stackOrder = order
              }
            )
            .overlay(alignment: .leading) {
              if stackIndex == index { Capsule().fill(.cyan).frame(width: 2, height: 60) }
            }
        }
      }.animation(motion, value: stackIndex).animation(motion, value: store.stackOrder)
    }.scrollIndicators(.hidden)
  }
}

@MainActor
private struct Insertion: DropDelegate {
  var shelf: ShelfView
  var item: ShelfItem?
  func validateDrop(info: DropInfo) -> Bool { shelf.selection.isDragging }
  func dropEntered(info: DropInfo) { shelf.insertion = item?.id ?? shelf.held }
  func dropExited(info: DropInfo) { shelf.insertion = nil }
  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
  func performDrop(info: DropInfo) -> Bool {
    guard shelf.selection.isDragging else { return false }
    shelf.insertion = nil
    shelf.selection.internalDrop = true
    shelf.store.reorder(
      shelf.selection.draggedIDs, before: item?.id, collection: shelf.collectionID)
    return true
  }
}
