//
//  ShelfStateViewModel.swift
//  boringNotch
//
//  Created by Alexander on 2025-10-09.

import AppKit
import Foundation

struct ShelfCollection: Codable, Identifiable {
  var id = UUID()
  var name: String
  var symbol: String
  var color: Int
  var order: [UUID] = []
}

@MainActor
final class ShelfStateViewModel: ObservableObject {
  static let shared = ShelfStateViewModel()

  @Published private(set) var items: [ShelfItem] = [] {
    didSet { persistence.save(items) }
  }

  @Published var isLoading: Bool = false

  var isEmpty: Bool { items.isEmpty }

  // Queue for deferred bookmark updates to avoid publishing during view updates
  private var pendingBookmarkUpdates: [ShelfItem.ID: Data] = [:]
  private var updateTask: Task<Void, Never>?

  let persistence: ShelfPersistenceService
  let preferences: UserDefaults
  init(
    persistence: ShelfPersistenceService = .shared, preferences: UserDefaults = .standard,
    ownedRoot: URL = TemporaryFileStorageService.root
  ) {
    self.persistence = persistence
    self.preferences = preferences
    stackOrder = preferences.stringArray(forKey: "shelfStackOrder") ?? []
    let old = persistence.load()
    items = old.map { item in
      var result = item
      if item.created == nil { result.created = Date() }
      if item.isTemporary, let url = item.URL,
        !url.resolvingSymlinksInPath().path.hasPrefix(
          ownedRoot.resolvingSymlinksInPath().path + "/"),
        url.resolvingSymlinksInPath().path.hasPrefix(
          FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/")
      {
        let dir = ownedRoot.appendingPathComponent(item.id.uuidString)
        let target = dir.appendingPathComponent(url.lastPathComponent)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.copyItem(at: url, to: target)
          }
          result.kind = .file(bookmark: try Bookmark(url: target).data)
        } catch { NSLog("Shelf migration deferred: %@", error.localizedDescription) }
      }
      return result
    }
    if items != old { persistence.save(items) }
    if let data = preferences.data(forKey: "shelfCollections"),
      let groups = try? JSONDecoder().decode([ShelfCollection].self, from: data)
    {
      collections = groups
    }
    Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.expire() }
    }
    Task { [weak self] in self?.expire() }
  }

  func add(_ newItems: [ShelfItem]) {
    guard !newItems.isEmpty else { return }
    var merged = items
    // Deduplicate by identityKey while preserving order (existing first)
    var seen: Set<String> = Set(merged.map { $0.identityKey })
    for it in newItems {
      let key = it.identityKey
      if !seen.contains(key) {
        merged.append(it)
        seen.insert(key)
      }
    }
    if merged.count != items.count {
      items = merged
    }
  }

  @Published var collections: [ShelfCollection] = [] {
    didSet { preferences.set(try? JSONEncoder().encode(collections), forKey: "shelfCollections") }
  }
  @Published var stackOrder: [String] {
    didSet { preferences.set(stackOrder, forKey: "shelfStackOrder") }
  }

  func edit(_ item: ShelfItem, change: (inout ShelfItem) -> Void) {
    guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
    change(&items[i])
  }

  func reorder(_ ids: Set<UUID>, before target: UUID?, collection: UUID?) {
    guard !ids.isEmpty, target.map(ids.contains) != true else { return }
    if let collection, let i = collections.firstIndex(where: { $0.id == collection }) {
      var order = members(collection).map(\.id)
      let moving = order.filter(ids.contains)
      order.removeAll(where: ids.contains)
      order.insert(
        contentsOf: moving, at: target.flatMap { order.firstIndex(of: $0) } ?? order.count)
      collections[i].order = order
    } else {
      var rest = items.filter { !ids.contains($0.id) }
      rest.insert(
        contentsOf: items.filter { ids.contains($0.id) },
        at: rest.firstIndex { $0.id == target } ?? rest.count)
      items = rest
    }
  }

  func members(_ id: UUID) -> [ShelfItem] {
    let order = collections.first { $0.id == id }?.order ?? []
    let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    return items.filter { $0.collections?.contains(id) == true }.sorted {
      ranks[$0.id, default: .max] < ranks[$1.id, default: .max]
    }
  }

  @Published private(set) var removed: [(offset: Int, element: ShelfItem)] = []
  private var discard: Task<Void, Never>?
  var holds = Set<UUID>()
  static func shouldStack(count: Int, all: Bool, browsing: Bool) -> Bool {
    count >= 8 && !all && !browsing
  }

  func expire(now: Date = Date()) {
    let hours = preferences.integer(forKey: "shelfCleanup")
    guard hours > 0, holds.isEmpty, removed.isEmpty, !ShelfSelectionModel.shared.isDragging,
      !SharingStateManager.shared.preventNotchClose
    else { return }
    remove(
      items.filter {
        !$0.isPinned && now.timeIntervalSince($0.created ?? now) >= Double(hours) * 3600
      })
  }

  func finishedDrag(_ dragged: [ShelfItem], succeeded: Bool, internalDrop: Bool, autoRemove: Bool) {
    guard succeeded, !internalDrop else { return }
    if autoRemove {
      let ids = Set(dragged.map(\.id))
      remove(items.filter { ids.contains($0.id) && !$0.isPinned })
    }
  }

  func remove(_ item: ShelfItem) { remove([item]) }
  func remove(_ batch: [ShelfItem]) {
    let ids = Set(batch.map(\.id))
    let matches = items.enumerated().filter { ids.contains($0.element.id) }
    guard !matches.isEmpty else { return }
    discard?.cancel()
    finishRemoval()
    removed = matches
    items.removeAll { ids.contains($0.id) }
    ShelfSelectionModel.shared.retain(items)
    discard = Task {
      try? await Task.sleep(for: .seconds(30))
      if !Task.isCancelled { finishRemoval() }
    }
  }

  private func finishRemoval() {
    for (_, item) in removed
    where item.isTemporary && !items.contains(where: { $0.identityKey == item.identityKey }) {
      item.cleanupStoredData()
    }
    removed = []
  }

  func undo() {
    discard?.cancel()
    var restored = items
    for (index, item) in removed {
      if restored.contains(where: { $0.identityKey == item.identityKey }) { continue }
      var item = item
      let hours = preferences.integer(forKey: "shelfCleanup")
      if hours > 0, Date().timeIntervalSince(item.created ?? Date()) >= Double(hours) * 3600 {
        item.created = Date()
      }
      restored.insert(item, at: min(index, restored.count))
    }
    items = restored
    removed = []
  }

  func updateBookmark(for item: ShelfItem, bookmark: Data) {
    guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
    pendingBookmarkUpdates[item.id] = nil
    if case .file = items[idx].kind {
      items[idx].kind = .file(bookmark: bookmark)
    }
  }

  private func scheduleDeferredBookmarkUpdate(for item: ShelfItem, bookmark: Data) {
    pendingBookmarkUpdates[item.id] = bookmark

    // Cancel existing task and schedule a new one
    updateTask?.cancel()
    updateTask = Task { @MainActor [weak self] in
      await Task.yield()

      guard let self = self else { return }

      for (itemID, bookmarkData) in self.pendingBookmarkUpdates {
        if let idx = self.items.firstIndex(where: { $0.id == itemID }),
          case .file = self.items[idx].kind
        {
          self.items[idx].kind = .file(bookmark: bookmarkData)
        }
      }

      self.pendingBookmarkUpdates.removeAll()
    }
  }

  func load(_ providers: [NSItemProvider]) {
    guard !providers.isEmpty else { return }
    isLoading = true
    Task { [weak self] in
      let dropped = await ShelfDropService.items(from: providers)
      await MainActor.run {
        self?.add(dropped)
        if let latest = dropped.last,
          let saved = self?.items.first(where: { $0.identityKey == latest.identityKey })
        {
          ShelfSelectionModel.shared.selectSingle(saved)
        }
        self?.isLoading = false
      }
    }
  }

  func resolveFileURL(for item: ShelfItem) -> URL? {
    guard case .file(let bookmarkData) = item.kind else { return nil }
    let bookmark = Bookmark(data: bookmarkData)
    let result = bookmark.resolve()
    if let refreshed = result.refreshedData, refreshed != bookmarkData {
      NSLog("Bookmark for \(item) stale; refreshing")
      scheduleDeferredBookmarkUpdate(for: item, bookmark: refreshed)
    }
    return result.url
  }

  func resolveAndUpdateBookmark(for item: ShelfItem) -> URL? {
    guard case .file(let bookmarkData) = item.kind else { return nil }
    let bookmark = Bookmark(data: bookmarkData)
    let result = bookmark.resolve()
    if let refreshed = result.refreshedData, refreshed != bookmarkData {
      NSLog("Bookmark for \(item) stale; refreshing")
      updateBookmark(for: item, bookmark: refreshed)
    }
    return result.url
  }

  func resolveFileURLs(for items: [ShelfItem]) -> [URL] {
    var urls: [URL] = []
    for it in items {
      if let u = resolveFileURL(for: it) { urls.append(u) }
    }
    return urls
  }
}

/// Watch only a folder granted by the user. Existing screenshots stay out of the shelf.
@MainActor
final class ScreenshotPocket: ObservableObject {
  static let shared = ScreenshotPocket()
  @Published private(set) var folder: URL?
  @Published var message = ""
  private let key = "screenshotPocketFolder"
  private var watcher: DispatchSourceFileSystemObject?
  private var known = Set<URL>()
  private var refresh: Task<Void, Never>?

  func renamed(_ old: URL, to new: URL) {
    known.remove(old.standardizedFileURL)
    known.insert(new.standardizedFileURL)
  }

  func restore() {
    guard folder == nil, let data = UserDefaults.standard.data(forKey: key) else { return }
    guard let url = Bookmark(data: data).resolveURL() else {
      message = "Choose your screenshot folder again."
      return
    }
    watch(url)
  }

  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Watch for screenshots"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let data = try? Bookmark(url: url).data else {
      message = "Cannot save access to this folder."
      return
    }
    stop()
    UserDefaults.standard.set(data, forKey: key)
    watch(url)
  }

  func stop() {
    refresh?.cancel()
    watcher?.cancel()
    watcher = nil
    folder?.stopAccessingSecurityScopedResource()
    folder = nil
    known.removeAll()
    message = ""
    UserDefaults.standard.removeObject(forKey: key)
  }

  private func watch(_ url: URL) {
    guard url.startAccessingSecurityScopedResource() else {
      message = "Choose your screenshot folder again."
      return
    }
    let fd = Darwin.open(url.path, O_EVTONLY)
    guard fd >= 0, let files = screenshots(in: url) else {
      if fd >= 0 { Darwin.close(fd) }
      url.stopAccessingSecurityScopedResource()
      message = "Unable to read that folder."
      return
    }
    folder = url
    known = files
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
    source.setCancelHandler { Darwin.close(fd) }
    source.setEventHandler { [weak self] in
      guard let self, self.folder == url else { return }
      self.refresh?.cancel()
      self.refresh = Task {
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        guard let files = self.screenshots(in: url) else {
          self.stop()
          self.message = "Folder moved or unavailable. Choose it again."
          return
        }
        let added = files.subtracting(self.known)
        self.known = files
        for file in added.sorted(by: { $0.path < $1.path }) {
          guard let data = try? Bookmark(url: file).data else {
            self.message = "Could not add a screenshot. Check folder access."
            continue
          }
          ShelfStateViewModel.shared.add([
            ShelfItem(kind: .file(bookmark: data), isTemporary: false)
          ])
        }
      }
    }
    watcher = source
    source.resume()
  }

  private func screenshots(in folder: URL) -> Set<URL>? {
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    else { return nil }
    return Set(
      files.filter {
        let name = $0.lastPathComponent.lowercased()
        return (name.hasPrefix("screenshot ") || name.hasPrefix("screen shot "))
          && ["png", "jpg", "jpeg", "heic", "tiff"].contains($0.pathExtension.lowercased())
      })
  }
}
