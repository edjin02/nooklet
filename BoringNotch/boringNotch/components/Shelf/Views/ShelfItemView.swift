//
//  ShelfItemView.swift
//  boringNotch
//
//  Created by Alexander on 2025-09-24.
//

import AppKit
import Defaults
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ShelfItemView: View {
  let item: ShelfItem
  @ObservedObject var selection = ShelfSelectionModel.shared
  @StateObject private var viewModel: ShelfItemViewModel
  @EnvironmentObject private var quickLookService: QuickLookService
  let visible: [ShelfItem]
  @State private var cachedPreviewImage: NSImage?
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var hovering = false
  @State private var proximity: CGFloat = 0

  private var isSelected: Bool { viewModel.isSelected }

  init(item: ShelfItem, visible: [ShelfItem]) {
    self.visible = visible
    self.item = item
    _viewModel = StateObject(wrappedValue: ShelfItemViewModel(item: item))
  }

  var body: some View {
    ZStack {

      VStack(alignment: .center, spacing: 2) {
        iconView
        textView
      }
      .frame(width: 79)
      .padding(.vertical, 3)
      .padding(.horizontal, 5)
      .background(backgroundView)
      .contentShape(Rectangle())
      .animation(.easeInOut(duration: 0.1), value: isSelected)

      DraggableClickHandler(
        item: item,
        viewModel: viewModel,
        cachedPreviewImage: $cachedPreviewImage,
        dragPreviewContent: {
          DragPreviewView(
            thumbnail: viewModel.thumbnail ?? item.icon, displayName: item.displayName)
        },
        onRightClick: { event, view in
          selection.retain(visible)
          viewModel.handleRightClick(event: event, view: view)
        },
        onClick: { event, nsview in
          viewModel.handleClick(event: event, view: nsview, visible: visible)
        }
      )
    }
    .onContinuousHover { phase in
      switch phase {
      case .active(let point):
        hovering = true
        if !reduced { proximity = max(0, 1 - abs(point.x - 44) / 44) }
      case .ended:
        hovering = false
        proximity = 0
      }
    }
    .overlay(alignment: .top) {
      HStack {
        if hovering || item.isPinned {
          Button {
            ShelfStateViewModel.shared.edit(item) { $0.pinned = !$0.isPinned }
          } label: {
            Image(systemName: item.isPinned ? "pin.fill" : "pin").padding(4).background(
              .black.opacity(0.8), in: Circle())
          }.help(item.isPinned ? "Unpin" : "Pin")
        }
        Spacer()
        if hovering {
          Button {
            ShelfStateViewModel.shared.remove(item)
          } label: {
            Image(systemName: "xmark").padding(4).background(.black.opacity(0.8), in: Circle())
          }.help("Remove from Shelf")
        }
      }.font(.system(size: 10)).buttonStyle(.plain)
    }
    .offset(y: hovering && !reduced ? -1 : 0)
    .animation(reduced ? nil : .spring(duration: 0.2), value: hovering)
    .help(item.displayName)
    .onAppear {
      Task {
        await viewModel.loadThumbnail()
        // Pre-render drag preview once on appear
        if cachedPreviewImage == nil {
          cachedPreviewImage = renderDragPreview()
        }
      }
      viewModel.onQuickLookRequest = { urls in
        quickLookService.show(urls: urls, selectFirst: true)
      }
    }
    .onChange(of: viewModel.thumbnail) { _, _ in
      // Invalidate cached preview when thumbnail changes
      Task {
        cachedPreviewImage = renderDragPreview()
      }
    }
    .onChange(of: item) {
      viewModel.refresh(item)
      cachedPreviewImage = renderDragPreview()
    }
  }

  // MARK: - View Components

  private var iconView: some View {
    Group {
      if case .file = item.kind {
        Image(nsImage: viewModel.thumbnail ?? item.icon).resizable().scaledToFit()
      } else {
        ShelfThumb(item: item, size: 66)
      }
    }
    .frame(width: 72, height: 51)
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .background {
      if hovering, let image = viewModel.thumbnail {
        Image(nsImage: image).resizable().scaledToFit().blur(radius: 9).opacity(0.45)
      }
    }
    .scaleEffect(hovering && !reduced ? 1.04 + 0.07 * proximity : 1)
    .animation(reduced ? nil : .spring(duration: 0.16), value: proximity)
  }

  private var textView: some View {
    Text(item.displayName)
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(.primary)
      .lineLimit(1)
      .truncationMode(.middle)
      .multilineTextAlignment(.center)
      .frame(height: 15, alignment: .top)
  }

  private var backgroundView: some View {
    RoundedRectangle(cornerRadius: 12, style: .continuous)
      .fill(backgroundColor)
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(
            strokeColor,
            lineWidth: strokeWidth
          )
      )
  }

  private var backgroundColor: Color {
    if isSelected {
      return Color.accentColor.opacity(0.15)
    } else if hovering {
      return Color.white.opacity(0.08)
    } else {
      return Color.clear
    }
  }

  private var strokeColor: Color {
    if isSelected {
      return Color.accentColor.opacity(0.8)
    } else {
      return Color.clear
    }
  }

  private var strokeWidth: CGFloat {
    if isSelected {
      return 2
    } else {
      return 1
    }
  }

  // MARK: - Drag Preview Rendering

  @MainActor
  private func renderDragPreview() -> NSImage {
    let content = DragPreviewView(
      thumbnail: viewModel.thumbnail ?? item.icon, displayName: item.displayName)
    let renderer = ImageRenderer(content: content)
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2.0
    return renderer.nsImage ?? (viewModel.thumbnail ?? item.icon)
  }

}

// MARK: - Draggable Click Handler with NSDraggingSource
private struct DraggableClickHandler<Content: View>: NSViewRepresentable {
  let item: ShelfItem
  let viewModel: ShelfItemViewModel
  @Binding var cachedPreviewImage: NSImage?
  @ViewBuilder let dragPreviewContent: () -> Content
  let onRightClick: (NSEvent, NSView) -> Void
  let onClick: (NSEvent, NSView) -> Void

  func makeNSView(context: Context) -> DraggableClickView {
    let view = DraggableClickView()
    view.item = item
    view.viewModel = viewModel
    view.dragPreviewImage = cachedPreviewImage ?? renderDragPreview()
    view.onRightClick = onRightClick
    view.onClick = onClick
    return view
  }

  func updateNSView(_ nsView: DraggableClickView, context: Context) {
    nsView.item = item
    nsView.viewModel = viewModel
    // Only update preview if cached version is available
    if let cached = cachedPreviewImage {
      nsView.dragPreviewImage = cached
    }
    nsView.onRightClick = onRightClick
    nsView.onClick = onClick
  }

  private func renderDragPreview() -> NSImage {
    let content = dragPreviewContent()
    let renderer = ImageRenderer(content: content)
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2.0

    if let nsImage = renderer.nsImage {
      return nsImage
    }

    // Fallback to icon if rendering fails
    return viewModel.thumbnail ?? item.icon
  }

  final class DraggableClickView: NSView, NSDraggingSource {
    var item: ShelfItem!
    weak var viewModel: ShelfItemViewModel?
    var dragPreviewImage: NSImage?
    var onRightClick: ((NSEvent, NSView) -> Void)?
    var onClick: ((NSEvent, NSView) -> Void)?

    private var mouseDownEvent: NSEvent?
    private let dragThreshold: CGFloat = 3.0
    private var draggedURLs: [URL] = []
    private var draggedItems: [ShelfItem] = []

    override func rightMouseDown(with event: NSEvent) {
      onRightClick?(event, self)
    }

    override func mouseDown(with event: NSEvent) {
      mouseDownEvent = event
      if event.clickCount == 1,
        event.modifierFlags.intersection([.shift, .command, .control]).isEmpty,
        ShelfSelectionModel.shared.selectedIDs.count > 1,
        ShelfSelectionModel.shared.isSelected(item.id)
      {
        return
      }
      onClick?(event, self)
    }

    override func mouseUp(with event: NSEvent) {
      if let down = mouseDownEvent,
        down.modifierFlags.intersection([.shift, .command, .control]).isEmpty,
        ShelfSelectionModel.shared.selectedIDs.count > 1
      {
        ShelfSelectionModel.shared.selectSingle(item)
      }
      mouseDownEvent = nil
    }

    override func mouseDragged(with event: NSEvent) {
      guard let mouseDownEvent = mouseDownEvent else {
        super.mouseDragged(with: event)
        return
      }

      let dragDistance = hypot(
        event.locationInWindow.x - mouseDownEvent.locationInWindow.x,
        event.locationInWindow.y - mouseDownEvent.locationInWindow.y
      )

      if dragDistance > dragThreshold {
        startDragSession(with: event)
        self.mouseDownEvent = nil
      } else {
        super.mouseDragged(with: event)
      }
    }

    private func startDragSession(with event: NSEvent) {
      // Prepare dragging items
      let selectedItems = ShelfSelectionModel.shared.selectedItems(
        in: ShelfStateViewModel.shared.items)
      let itemsToDrag: [ShelfItem]

      if selectedItems.count > 1 && selectedItems.contains(where: { $0.id == item.id }) {
        itemsToDrag = selectedItems
      } else {
        itemsToDrag = [item]
      }

      // Store items being dragged for auto-remove feature
      draggedItems = itemsToDrag

      // Create dragging items for AppKit
      var draggingItems: [NSDraggingItem] = []

      for dragItem in itemsToDrag {
        if let pasteboardItem = createPasteboardItem(for: dragItem) {
          let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)

          // Use the drag preview image
          let image = dragPreviewImage ?? dragItem.icon
          let imageFrame = NSRect(
            x: 0,
            y: 0,
            width: image.size.width,
            height: image.size.height
          )
          draggingItem.setDraggingFrame(imageFrame, contents: image)

          draggingItems.append(draggingItem)
        }
      }

      guard !draggingItems.isEmpty else { return }

      beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    private func createPasteboardItem(for item: ShelfItem) -> NSPasteboardItem? {
      let pasteboardItem = NSPasteboardItem()
      pasteboardItem.setString(item.id.uuidString, forType: .init(UTType.shelfReorder.identifier))

      switch item.kind {
      case .file:
        guard let url = ShelfStateViewModel.shared.resolveAndUpdateBookmark(for: item) else {
          pasteboardItem.setString(item.displayName, forType: .string)
          return pasteboardItem
        }

        // Start accessing security-scoped resource and keep it active during drag
        if url.startAccessingSecurityScopedResource() {
          draggedURLs.append(url)
          NSLog("🔐 Started security-scoped access for drag: \(url.path)")
        }

        pasteboardItem.setString(url.absoluteString, forType: .fileURL)
        pasteboardItem.setString(url.path, forType: .string)
        return pasteboardItem

      case .text(let string):
        pasteboardItem.setString(string, forType: .string)
        return pasteboardItem

      case .link(let url):
        pasteboardItem.setString(url.absoluteString, forType: .URL)
        pasteboardItem.setString(url.absoluteString, forType: .string)
        return pasteboardItem
      }
    }

    // MARK: - NSDraggingSource

    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      // When copyOnDrag is enabled, only allow copy operations
      if Defaults[.copyOnDrag] || draggedItems.contains(where: { $0.isPinned || $0.isTemporary }) {
        return [.copy]
      }

      switch context {
      case .outsideApplication:
        return [.copy, .move]
      case .withinApplication:
        return [.copy, .move, .generic]
      @unknown default:
        return [.copy]
      }
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
      ShelfSelectionModel.shared.draggedIDs = Set(draggedItems.map(\.id))
      ShelfSelectionModel.shared.beginDrag()
    }

    func draggingSession(
      _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
      ShelfSelectionModel.shared.endDrag()

      // Stop accessing security-scoped resources after drag completes
      for url in draggedURLs {
        url.stopAccessingSecurityScopedResource()
        NSLog("🔐 Stopped security-scoped access after drag: \(url.path)")
      }
      draggedURLs.removeAll()

      // Auto-remove items from shelf if enabled and drag succeeded
      ShelfStateViewModel.shared.finishedDrag(
        draggedItems, succeeded: !operation.isEmpty,
        internalDrop: ShelfSelectionModel.shared.internalDrop,
        autoRemove: Defaults[.autoRemoveShelfItems])
      draggedItems.removeAll()
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
      return false
    }
  }
}
