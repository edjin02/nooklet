import SwiftUI

struct MarkEditor: View {
  let url: URL
  let finish: (URL?) -> Void
  @State private var marks: [ShelfMark] = []
  @State private var tool = "Arrow"
  @State private var text = ""
  @State private var preview: CGImage?
  @State private var drag: CGRect?
  @State private var saving = false

  var body: some View {
    VStack {
      HStack {
        Picker("", selection: $tool) {
          ForEach(["Arrow", "Box", "Text", "Blur"], id: \.self) { Text($0) }
        }.pickerStyle(.segmented).frame(width: 240)
        if tool == "Text" { TextField("Label", text: $text).frame(width: 120) }
        Button("Undo") { marks.removeLast() }.disabled(marks.isEmpty)
        Button("Save Copy") {
          saving = true
          Task {
            let result = await ShelfRenderer.shared.output(
              [url], vertical: true, gap: 0, marks: marks)
            saving = false
            finish(result)
          }
        }.buttonStyle(.borderedProminent).disabled(marks.isEmpty)
      }
      if let preview {
        Image(decorative: preview, scale: 1).resizable().scaledToFit()
          .overlay(
            GeometryReader { geo in
              ZStack(alignment: .topLeading) {
                Color.clear
                if let drag {
                  Rectangle().stroke(.red, style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .frame(width: drag.width, height: drag.height).offset(
                      x: drag.minX, y: drag.minY)
                }
              }.contentShape(Rectangle())
                .gesture(
                  DragGesture(minimumDistance: 0).onChanged { value in
                    drag = CGRect(origin: value.startLocation, size: value.translation).standardized
                  }.onEnded { value in
                    drag = nil
                    func norm(_ p: CGPoint) -> CGPoint {
                      CGPoint(
                        x: min(1, max(0, p.x / geo.size.width)),
                        y: min(1, max(0, p.y / geo.size.height)))
                    }
                    if tool == "Text"
                      ? !text.isEmpty : hypot(value.translation.width, value.translation.height) > 2
                    {
                      marks.append(
                        ShelfMark(
                          tool: tool, start: norm(value.startLocation), end: norm(value.location),
                          text: text))
                    }
                  })
            })
      } else {
        ProgressView()
      }
    }.disabled(saving).task(id: marks) {
      let image = await ShelfRenderer.shared.render(
        [url], vertical: true, gap: 0, marks: marks, preview: true)
      if !Task.isCancelled { preview = image }
    }
  }
}

struct StitchEditor: View {
  @Binding var items: [ShelfItem]
  var finish: (URL?) -> Void
  @State private var vertical = true
  @State private var gap = 8.0
  @State private var saving = false
  var body: some View {
    VStack {
      HStack {
        Picker("", selection: $vertical) {
          Text("Vertical").tag(true)
          Text("Horizontal").tag(false)
        }.pickerStyle(.segmented).frame(width: 190)
        Slider(value: $gap, in: 0...80, step: 1).frame(width: 120)
        Text("\(Int(gap)) px").monospacedDigit()
        Button("Stitch Copies") {
          let urls = items.compactMap(\.fileURL)
          guard urls.count == items.count else {
            finish(nil)
            return
          }
          saving = true
          Task {
            let result = await ShelfRenderer.shared.output(
              urls, vertical: vertical, gap: Int(gap), marks: [])
            saving = false
            finish(result)
          }
        }.buttonStyle(.borderedProminent)
      }
      ScrollView(vertical ? .vertical : .horizontal) {
        let layout =
          vertical
          ? AnyLayout(VStackLayout(spacing: gap / 4)) : AnyLayout(HStackLayout(spacing: gap / 4))
        layout {
          ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
            ShelfThumb(item: item, size: 155)
              .overlay(alignment: .bottom) {
                HStack {
                  Button {
                    items.swapAt(i, i - 1)
                  } label: {
                    Image(systemName: vertical ? "arrow.up" : "arrow.left")
                  }.disabled(i == 0)
                  Text("\(i+1)")
                  Button {
                    items.swapAt(i, i + 1)
                  } label: {
                    Image(systemName: vertical ? "arrow.down" : "arrow.right")
                  }.disabled(i == items.count - 1)
                }.padding(6).background(.black.opacity(0.8), in: Capsule())
              }
          }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.disabled(saving)
  }
}
