import SwiftUI

extension ShelfView {
  var colors: [Color] { [.cyan, .mint, .orange, .pink, .purple, .yellow] }
  var shareProvider: QuickShareProvider {
    QuickShareService.shared.availableProviders.first { $0.id == provider }
      ?? QuickShareProvider(id: "System Share Menu", supportsRawText: true)
  }
  func share(_ items: [ShelfItem]) {
    guard let host else { return }
    Task {
      if items.isEmpty {
        await QuickShareService.shared.showFilePicker(for: shareProvider, from: host)
        return
      }
      let payload = items.compactMap { item -> Any? in
        if case .text(let text) = item.kind { return text }
        return item.URL
      }
      guard payload.count == items.count else {
        report("File unavailable")
        return
      }
      await QuickShareService.shared.shareFilesOrText(payload, using: shareProvider, from: host)
    }
  }
  func quickLook() {
    let urls = targets.compactMap(\.URL)
    if !urls.isEmpty { look.show(urls: urls) }
  }
  func note(_ item: ShelfItem? = nil) {
    editing = item
    draft = ""
    if let item, case .text(let text) = item.kind { draft = text }
    page = .note
    input = true
  }
  func newCollection() {
    draft = ""
    page = .collection
    input = true
  }
  func toggle(_ c: ShelfCollection, items: [ShelfItem]) {
    let remove = items.allSatisfy { $0.collections?.contains(c.id) == true }
    for item in items {
      store.edit(item) {
        var set = $0.collections ?? []
        if remove { set.remove(c.id) } else { set.insert(c.id) }
        $0.collections = set
      }
    }
  }
  var toolbar: some View {
    HStack(spacing: 13) {
      if searching {
        Image(systemName: "magnifyingglass")
        TextField("Search files, notes, collections and image text", text: $query).textFieldStyle(
          .plain
        ).focused($input)
        Button("Done") { search() }
      } else {
        if let group {
          Button {
            self.group = nil
          } label: {
            Label(groups.first { $0.id == group }?.name ?? "Back", systemImage: "chevron.left")
          }
          .frame(maxWidth: 108).lineLimit(1)
        }
        if !store.isEmpty {
          Button {
            search()
          } label: {
            Image(systemName: "magnifyingglass")
          }.help("Search  ⌘F")
        }
        Button {
          paste()
        } label: {
          Label("Paste", systemImage: "plus")
        }
        if store.isEmpty {
          Button {
            note()
          } label: {
            Label("Quick Note", systemImage: "square.and.pencil")
          }
        } else {
          Divider().frame(height: 12)
          if stacked {
            Button("All Items") { all = true }
            Button("+ Collection") { newCollection() }
          } else if selected.count > 1 {
            Text("\(selected.count) selected").foregroundStyle(.secondary)
            if selected.allSatisfy(\.isImage) { Button("Stitch") { startStitch() } }
            Button("Remove") { store.remove(selected) }
          } else if let item = current {
            Button("Preview") {
              selection.selectSingle(item)
              page = .preview
            }
            Button("Copy") { copyItem(item) }
            if item.fileURL != nil { Button("Reveal") { ShelfActionService.reveal(item) } }
            if case .text = item.kind { Button("Edit") { note(item) } }
          }
          Spacer(minLength: 0)
          if store.items.count >= 8 && all {
            Button("Stacks") {
              all = false
              group = nil
            }
          }
          Menu {
            Button("Quick Note") { note() }
            Button("New Collection…") { newCollection() }
            if !groups.isEmpty {
              Menu("Browse") {
                ForEach(groups) { stack in Button(stack.name) { group = stack.id } }
              }
            }
            if !stacked || !selected.isEmpty {
              Divider()
              actions
            }
          } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15))
          }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Shelf actions")
        }
      }
      if !store.removed.isEmpty { Button("Undo") { store.undo() }.foregroundStyle(.mint) }
      if busy { ProgressView().controlSize(.small) }
    }.lineLimit(1).padding(.horizontal, 5)
  }

  func copyItem(_ item: ShelfItem) {
    switch item.kind {
    case .text(let text): copy(text)
    case .link(let url): copy(url.absoluteString)
    case .file:
      guard let url = item.fileURL else { return }
      if item.isImage {
        let count = NSPasteboard.general.changeCount
        Task {
          let data = await Task.detached {
            url.accessSecurityScopedResource { NSImage(contentsOf: $0)?.tiffRepresentation }
          }.value
          guard let data, count == NSPasteboard.general.changeCount else {
            report("Copy failed or clipboard changed")
            return
          }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setData(data, forType: .tiff)
          report("Image copied")
        }
      } else {
        run("Copy")
      }
    }
  }
  func run(_ action: String) {
    guard let item = targets.first, let host else { return }
    let batch = targets
    ShelfItemViewModel(item: item).perform(action, from: host, items: batch)
  }
  func startStitch() {
    stitch = targets
    page = .stitch
  }

  @ViewBuilder var actions: some View {
    if let item = targets.first {
      if !staging.isEmpty {
        Button("Keep on Shelf") {
          accept(staging)
          staging = []
          back()
        }
      }
      if targets.count == 1 {
        switch item.kind {
        case .text(let text):
          Button("Copy Text") { copy(text) }
          Button(item.note == true ? "Edit" : "Save as Note") { note(item) }
          if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
            let data = try? JSONSerialization.data(
              withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
          {
            Button("Format JSON") { copy(String(decoding: data, as: UTF8.self)) }
          }
        case .link(let url):
          Button("Open") { ShelfActionService.open(item) }
          Button("Copy Link") { copy(url.absoluteString) }
        case .file:
          Button("Quick Look") { quickLook() }
          Button("Open") { ShelfActionService.open(item) }
          Button("Reveal") { ShelfActionService.reveal(item) }
          if let url = item.fileURL {
            Menu("Open With") {
              ForEach(NSWorkspace.shared.urlsForApplications(toOpen: url), id: \.self) { app in
                Button(app.deletingPathExtension().lastPathComponent) {
                  let access = url.startAccessingSecurityScopedResource()
                  NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) {
                    _, _ in
                    if access { url.stopAccessingSecurityScopedResource() }
                  }
                }
              }
            }
          }
          Button("Copy Path") { ShelfActionService.copyPath(item) }
          if item.isImage, let url = item.fileURL {
            Button("Copy Image") { copyItem(item) }
            Button("Copy Text") { recognize(item, url, rename: false) }
            Button("Suggest Name") { recognize(item, url, rename: true) }
            Button("Annotate") {
              editing = item
              page = .annotate
            }
            Button("Extract Colors") {
              page = .colors
              swatches = []
              Task { swatches = await ShelfRenderer.shared.palette(url) }
            }
            Button("Remove Background") { run("Remove Background") }
            Button("Convert Image…") { run("Convert Image…") }
          }
        }
      }
      if targets.allSatisfy(\.isImage) {
        if targets.count > 1 { Button("Stitch") { startStitch() } }
        Button("Create PDF") { run("Create PDF") }
      }
      if targets.allSatisfy({ $0.fileURL != nil }) { Button("Compress") { run("Compress") } }
      Button("Share") { share(targets) }
      if staging.isEmpty {
        Button(item.isPinned ? "Unpin" : "Pin") {
          for it in targets { store.edit(it) { $0.pinned = !item.isPinned } }
        }
        Menu("Add to Collection") {
          Button("New Collection…") { newCollection() }
          ForEach(store.collections) { c in
            Button {
              toggle(c, items: targets)
            } label: {
              Label(
                c.name,
                systemImage: targets.allSatisfy { $0.collections?.contains(c.id) == true }
                  ? "checkmark" : c.symbol)
            }
          }
        }
        Button("Remove from Shelf") {
          store.remove(targets)
          back()
        }
      }
    }
  }

  func recognize(_ item: ShelfItem, _ url: URL, rename: Bool) {
    busy = true
    let count = NSPasteboard.general.changeCount
    Task {
      defer { busy = false }
      let text: String
      if let saved = item.recognized, !saved.isEmpty {
        text = saved
      } else {
        text = await ShelfRenderer.shared.recognize(url)
      }
      guard let name = ShelfRenderer.filename(text) else {
        report("No readable text")
        return
      }
      store.edit(item) {
        $0.recognized = text
        $0.suggestion = name
      }
      if rename {
        editing = item
        draft = name
        page = .rename
        input = true
      } else if count == NSPasteboard.general.changeCount {
        copy(text)
      } else {
        report("Clipboard changed")
      }
    }
  }
  func approveRename() {
    guard let item = editing, let old = item.fileURL, !draft.contains("/"), !draft.contains(":"),
      !draft.hasPrefix(".")
    else {
      report("Invalid name")
      return
    }
    let target = old.deletingLastPathComponent().appendingPathComponent(draft)
      .appendingPathExtension(old.pathExtension)
    let panel = NSSavePanel()
    panel.title = "Rename in Finder"
    panel.directoryURL = old.deletingLastPathComponent()
    panel.nameFieldStringValue = target.lastPathComponent
    panel.prompt = "Rename"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let data = try ShelfRenderer.rename(old, to: url)
      ScreenshotPocket.shared.renamed(old, to: url)
      store.updateBookmark(for: item, bookmark: data)
      back()
    } catch { report(error.localizedDescription) }
  }
}

extension ShelfView {
  var studio: some View {
    VStack(spacing: 9) {
      HStack {
        Button {
          back()
        } label: {
          Label("Shelf", systemImage: "chevron.left")
        }
        Spacer()
        if page == .preview {
          Button {
            share(targets)
          } label: {
            Image(systemName: "square.and.arrow.up")
          }.help("Share")
        }
        if let item = targets.first, staging.isEmpty, page == .preview {
          Button {
            store.edit(item) { $0.pinned = !item.isPinned }
          } label: {
            Image(systemName: item.isPinned ? "pin.fill" : "pin")
          }
        }
        Button {
          back()
        } label: {
          Image(systemName: "xmark")
        }
      }
      if page == .note {
        TextEditor(text: $draft).font(.body).focused($input).scrollContentBackground(.hidden)
          .padding(8)
          .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        Button("Save Note") {
          if let editing, staging.isEmpty {
            store.edit(editing) {
              $0.kind = .text(string: draft)
              $0.note = true
            }
          } else {
            var item = ShelfItem(kind: .text(string: draft))
            item.note = true
            accept([item])
          }
          back()
        }.buttonStyle(.borderedProminent).disabled(blank)
      } else if page == .collection {
        Spacer()
        TextField("Collection name", text: $draft).focused($input).frame(width: 260)
        HStack(spacing: 15) {
          ForEach(
            ["folder.fill", "star.fill", "heart.fill", "briefcase.fill", "bookmark.fill"],
            id: \.self
          ) { icon in
            Button {
              symbol = icon
            } label: {
              Image(systemName: icon).foregroundStyle(symbol == icon ? colors[tint] : .secondary)
            }
          }
        }.font(.title3)
        HStack(spacing: 12) {
          ForEach(colors.indices, id: \.self) { i in
            Button {
              tint = i
            } label: {
              Circle().fill(colors[i]).frame(width: 19, height: 19).overlay {
                if i == tint { Image(systemName: "checkmark") }
              }
            }
          }
        }
        Button(selected.isEmpty ? "Create Collection" : "Create with \(selected.count) selected") {
          let c = ShelfCollection(name: draft, symbol: symbol, color: tint)
          store.collections.append(c)
          toggle(c, items: selected)
          group = c.id.uuidString
          back()
        }.buttonStyle(.borderedProminent).disabled(blank)
        Spacer()
      } else if page == .rename {
        Spacer()
        Text("Rename \(editing?.displayName ?? "image") in Finder?").lineLimit(1)
        TextField("Suggested name", text: $draft).focused($input).frame(width: 330)
        HStack {
          Button("Cancel") { back() }
          Button("Review in Finder…") { approveRename() }.buttonStyle(.borderedProminent).disabled(
            blank)
        }
        Spacer()
      } else if page == .stitch {
        StitchEditor(items: $stitch, finish: generated)
      } else if page == .annotate, let url = editing?.fileURL {
        MarkEditor(url: url, finish: generated)
      } else if let item = targets.first {
        HStack(spacing: 18) {
          ShelfThumb(item: item, size: 274).id(item.id)
          VStack(alignment: .leading, spacing: 7) {
            Text(targets.count == 1 ? item.displayName : "\(targets.count) items").font(.headline)
              .lineLimit(2)
            Text(metadata).foregroundStyle(.secondary)
            if page == .colors {
              ForEach(swatches) { swatch in
                HStack {
                  RoundedRectangle(cornerRadius: 5).fill(swatch.color).frame(width: 28, height: 22)
                  Button(swatch.id) { copy(swatch.id) }
                  Button(swatch.rgb) { copy(swatch.rgb) }
                }.monospaced()
              }
            } else {
              ScrollView {
                LazyVGrid(
                  columns: [GridItem(.adaptive(minimum: 106))], alignment: .leading, spacing: 6
                ) { actions }
                .buttonStyle(.bordered).controlSize(.small)
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.task(id: item.id) {
          metadata = ""
          if let url = item.fileURL {
            metadata = await ShelfRenderer.shared.metadata(url)
          } else {
            metadata = item.category
          }
        }
        if staging.isEmpty {
          ScrollViewReader { scroll in
            ScrollView(.horizontal) {
              LazyHStack {
                ForEach(visible) { thumb in
                  Button {
                    selection.selectSingle(thumb)
                  } label: {
                    ShelfThumb(item: thumb, size: 52).overlay(
                      RoundedRectangle(cornerRadius: 7).stroke(
                        thumb.id == item.id ? Color.accentColor : .clear, lineWidth: 2))
                  }.id(thumb.id)
                }
              }.padding(2)
            }.scrollIndicators(.hidden).frame(height: 46)
              .onChange(of: item.id, initial: true) { scroll.scrollTo(item.id) }
          }
        }
      }
    }.disabled(busy)
  }
  var blank: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
