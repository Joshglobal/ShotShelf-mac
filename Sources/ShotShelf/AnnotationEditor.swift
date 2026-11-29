import AppKit
import SwiftUI
import CoreImage

enum MarkStyle: String, CaseIterable {
    case text = "Text", outline = "Rectangle", ellipse = "Ellipse", arrow = "Arrow", solid = "Solid fill", highlight = "Highlight", blur = "Blur", pixelate = "Pixelate"

    var defaultColor: NSColor {
        switch self {
        case .solid: return .black
        case .highlight: return .yellow
        default: return NSColor(srgbRed: 1, green: 0.22, blue: 0.15, alpha: 1)
        }
    }
    var usesColor: Bool { self != .blur && self != .pixelate }
    var symbol: String {
        switch self {
        case .text: return "textformat"
        case .outline: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .solid: return "rectangle.fill"
        case .highlight: return "highlighter"
        case .blur: return "drop"
        case .pixelate: return "squareshape.split.3x3"
        }
    }
}
struct ScreenshotMark: Equatable {
    var rect: CGRect
    var style: MarkStyle
    var pointsRight = true
    var pointsUp = true
    var color: NSColor?
    var weight: CGFloat = 1
    var label = ""
    var fontSize: CGFloat = 32
    var textImage: CIImage? {
        let attributed = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: ink
        ])
        return CIFilter(name: "CIAttributedTextImageGenerator", parameters: [
            "inputText": attributed, "inputScaleFactor": 1.0
        ])?.outputImage
    }
    mutating func positionText(at topLeft: CGPoint, within bounds: CGRect) {
        guard let size = textImage?.extent.size else { return }
        rect = CGRect(origin: CGPoint(x: max(0, min(topLeft.x, bounds.width - size.width)),
                                      y: max(0, min(topLeft.y - size.height, bounds.height - size.height))), size: size)
    }
    var ink: NSColor { color ?? style.defaultColor }
}

@MainActor final class AnnotationModel: ObservableObject {
    let image: CIImage
    private let renderer = CIContext()
    @Published private(set) var marks: [ScreenshotMark] = []
    @Published var selected: Int?
    @Published private var tool = MarkStyle.outline
    @Published private var defaults: [MarkStyle: ScreenshotMark] = [:]
    private var selectedMark: ScreenshotMark? { selected.flatMap { marks.indices.contains($0) ? marks[$0] : nil } }
    var style: MarkStyle { selectedMark?.style ?? tool }
    var currentMark: ScreenshotMark { selectedMark ?? defaults[tool] ?? ScreenshotMark(rect: .zero, style: tool) }
    var finishTyping: (() -> Void)?
    func choose(_ tool: MarkStyle) { finishTyping?(); selected = nil; self.tool = tool }
    func customize(_ change: (inout ScreenshotMark) -> Void) {
        finishTyping?()
        var mark = currentMark
        let oldSize = mark.fontSize
        change(&mark)
        if mark.style == .text && oldSize != mark.fontSize {
            mark.positionText(at: CGPoint(x: mark.rect.minX, y: mark.rect.maxY), within: image.extent)
        }
        defaults[mark.style] = mark
        tool = mark.style
        if let selected, marks.indices.contains(selected) {
            var next = marks
            next[selected] = mark
            commit(next)
        }
    }
    func startMark() {
        if let mark = selectedMark { tool = mark.style; defaults[tool] = mark }
        selected = nil
    }
    @Published var message = ""
    private var history: [[ScreenshotMark]] = []
    private var future: [[ScreenshotMark]] = []
    private var savedMarks: [ScreenshotMark] = []
    var hasUnsavedMarks: Bool { marks != savedMarks }
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    private(set) var preview: CGImage?
    init(image: CIImage) {
        self.image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        refresh()
    }

    func commit(_ next: [ScreenshotMark]) {
        guard next != marks else { return }
        history.append(marks)
        future.removeAll()
        marks = next
        message = ""
        refresh()
    }

    func undo() {
        finishTyping?()
        guard let previous = history.popLast() else { return }
        selected = nil
        future.append(marks)
        marks = previous
        message = ""
        refresh()
    }

    func redo() {
        finishTyping?()
        guard let next = future.popLast() else { return }
        history.append(marks)
        selected = nil
        marks = next
        message = ""
        refresh()
    }

    func deleteSelection() {
        guard let selected, marks.indices.contains(selected) else { return }
        var next = marks
        next.remove(at: selected)
        self.selected = nil
        commit(next)
    }

    func flattened(_ layers: [ScreenshotMark]? = nil) -> CIImage {
        var result = image
        let stroke = max(2, min(image.extent.width, image.extent.height) / 240)
        for mark in layers ?? marks {
            let rect = mark.rect
            let rgb = mark.ink.usingColorSpace(.sRGB) ?? .black
            let color = CIColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent,
                                alpha: mark.style == .highlight ? min(0.85, 0.35 * mark.weight) : 1)
            switch mark.style {
            case .text:
                if let glyphs = mark.textImage {
                    let offset = CGAffineTransform(translationX: rect.minX - glyphs.extent.minX,
                                                   y: rect.minY - glyphs.extent.minY)
                    result = glyphs.transformed(by: offset).composited(over: result)
                }
            case .arrow:
                let tail = CGPoint(x: mark.pointsRight ? rect.minX : rect.maxX, y: mark.pointsUp ? rect.minY : rect.maxY)
                let tip = CGPoint(x: mark.pointsRight ? rect.maxX : rect.minX, y: mark.pointsUp ? rect.maxY : rect.minY)
                let angle = atan2(tip.y - tail.y, tip.x - tail.x)
                let length = hypot(rect.width, rect.height)
                let width = min(stroke * mark.weight, length / 5)
                let head = min(length * 0.45, width * 5)
                let ink = CIImage(color: color)
                func segment(from origin: CGPoint, angle: CGFloat, length: CGFloat) -> CIImage {
                    ink.cropped(to: CGRect(x: 0, y: -width / 2, width: length, height: width))
                        .transformed(by: CGAffineTransform(rotationAngle: angle))
                        .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
                }
                result = segment(from: tail, angle: angle, length: length).composited(over: result)
                for offset in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                    result = segment(from: tip, angle: angle + .pi + offset, length: head).composited(over: result)
                }
            case .pixelate:
                let blocks = result.clampedToExtent().applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(3, stroke * 5 * mark.weight)])
                result = blocks.cropped(to: rect).composited(over: result)
            case .ellipse:
                let w = min(stroke * mark.weight, rect.width / 2, rect.height / 2)
                let outline = CIFilter(name: "CIRoundedRectangleStrokeGenerator", parameters: [
                    "inputExtent": CIVector(cgRect: CGRect(x: 0, y: 0, width: rect.width, height: rect.width)),
                    "inputRadius": rect.width / 2, "inputWidth": w, "inputColor": color
                ])?.outputImage
                if let outline {
                    let ring = outline.transformed(by: CGAffineTransform(scaleX: 1, y: rect.height / rect.width))
                        .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
                    result = ring.composited(over: result)
                }
            case .blur:
                let blurred = result.clampedToExtent().applyingGaussianBlur(sigma: max(7, stroke * 3) * mark.weight).cropped(to: rect)
                result = blurred.composited(over: result)
            case .solid, .highlight:
                result = CIImage(color: color).cropped(to: rect).composited(over: result)
            case .outline:
                let ink = CIImage(color: color)
                let w = min(stroke * mark.weight, rect.width / 2, rect.height / 2)
                for edge in [CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: w),
                             CGRect(x: rect.minX, y: rect.maxY-w, width: rect.width, height: w),
                             CGRect(x: rect.minX, y: rect.minY, width: w, height: rect.height),
                             CGRect(x: rect.maxX-w, y: rect.minY, width: w, height: rect.height)] {
                    result = ink.cropped(to: edge).composited(over: result)
                }
            }
        }
        return result.cropped(to: image.extent)
    }

    func renderPreview(_ layers: [ScreenshotMark]) -> CGImage? {
        let scale = min(1, 1500 / max(image.extent.width, image.extent.height))
        let small = flattened(layers).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return renderer.createCGImage(small, from: small.extent)
    }

    private func refresh() {
        preview = renderPreview(marks)
    }

    func png() throws -> Data {
        finishTyping?()
        guard let data = renderer.pngRepresentation(of: flattened(), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {
            throw AppFailure(message: "Could not render the annotated image.")
        }
        return data
    }

    func copyImage() {
        do {
            let data = try png()
            NSPasteboard.general.clearContents()
            message = NSPasteboard.general.setData(data, forType: .png) ? "Copied" : "Could not copy"
        } catch { message = error.localizedDescription }
    }

    @discardableResult func saveCopy(name: String, store: ShotStore) -> Bool {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appendingPathComponent((name as NSString).deletingPathExtension + " — annotated.png")
            try png().write(to: url, options: .atomic)
            guard store.ingest(url) != nil else {
                message = store.error ?? "Could not save copy"
                return false
            }
            savedMarks = marks
            message = "Saved to shelf"
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }
}

final class AnnotationWindow: NSWindow {
    weak var model: AnnotationModel?
    var saveCopy: (() -> Bool)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if firstResponder is NSTextView { return super.performKeyEquivalent(with: event) }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "z" { model?.redo(); return true }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "z": model?.undo(); return true
            case "c": model?.copyImage(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct AnnotationEditor: View {
    @ObservedObject var model: AnnotationModel
    let store: ShotStore
    let name: String
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ForEach(MarkStyle.allCases, id: \.self) { tool in
                    Button { model.choose(tool) } label: {
                        Image(systemName: tool.symbol).frame(width: 24, height: 22)
                    }.buttonStyle(.borderless)
                        .background(model.style == tool ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .help(tool.rawValue).accessibilityLabel(tool.rawValue)
                }
                Divider().frame(height: 18)
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!model.canUndo).help("Undo (⌘Z)")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!model.canRedo).help("Redo (⇧⌘Z)")
                Spacer()
                Button("Copy") { model.copyImage() }
                Button("Save Copy") { model.saveCopy(name: name, store: store) }
            }.padding(12)
            Divider()
            HStack(spacing: 9) {
                Text(model.style.rawValue).font(.headline)
                Divider().frame(height: 16)
                if model.style.usesColor {
                    // Component colors (including black/white) cannot provide
                    // localizedColorNameComponent; AppKit raises an exception.
                    ForEach(Array(zip(["Red", "Orange", "Yellow", "Green", "Blue", "Black", "White"],
                                      [NSColor.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .black, .white])), id: \.0) { label, color in
                        Button { model.customize { $0.color = color.usingColorSpace(.sRGB) } } label: {
                            Circle().fill(Color(nsColor: color)).overlay(Circle().strokeBorder(.secondary, lineWidth: 0.6)).frame(width: 15, height: 15)
                        }.buttonStyle(.plain).accessibilityLabel(Text(label))
                    }
                    ColorPicker("Custom color", selection: Binding(get: { Color(nsColor: model.currentMark.ink) }, set: { value in
                        model.customize { $0.color = NSColor(value).usingColorSpace(.sRGB) }
                    }), supportsOpacity: false).labelsHidden().help("Choose a custom color")
                }
                if model.style == .text {
                    Picker("Size", selection: Binding(get: { model.currentMark.fontSize }, set: { size in model.customize { $0.fontSize = size } })) {
                        ForEach([12, 16, 20, 24, 32, 48, 64, 96, 128], id: \.self) { Text("\($0) px").tag(CGFloat($0)) }
                    }.fixedSize()
                } else if model.style != .solid {
                    let label = model.style == .highlight ? "Opacity" : (model.style.usesColor ? "Width" : "Strength")
                    Picker(label, selection: Binding(get: { model.currentMark.weight }, set: { value in model.customize { $0.weight = value } })) {
                        Text("Low").tag(CGFloat(0.5))
                        Text("Medium").tag(CGFloat(1))
                        Text("High").tag(CGFloat(2))
                    }.fixedSize()
                }
                Spacer()
            }.padding(.horizontal, 14).frame(height: 37)
            Divider()
            MarkCanvas(model: model)
            Divider()
            Text(model.message.isEmpty ? (model.style == .text ? "Click to type a label. Return to finish. Double-click a label to edit." : "Drag to draw or move a mark. Drag a corner to resize. Option-drag to draw over another mark.") : model.message)
                .font(.caption).foregroundStyle(.secondary).padding(7)
        }
    }
}

struct MarkCanvas: NSViewRepresentable {
    @ObservedObject var model: AnnotationModel
    func makeNSView(context: Context) -> MarkCanvasView { MarkCanvasView(model: model) }
    func updateNSView(_ view: MarkCanvasView, context: Context) { view.needsDisplay = true }
}

final class MarkCanvasView: NSView, NSTextFieldDelegate {
    let model: AnnotationModel
    private var input: NSTextField?
    private var labelIndex: Int?
    private var labelAnchor = CGPoint.zero
    private func beginTyping(at point: CGPoint, index: Int?) {
        let mark = index.map { model.marks[$0] } ?? model.currentMark
        labelIndex = index
        labelAnchor = point
        let field = NSTextField(string: index == nil ? "" : mark.label)
        field.placeholderString = "Label"
        field.setAccessibilityLabel("Screenshot label")
        field.font = .systemFont(ofSize: max(12, mark.fontSize * scale), weight: .semibold)
        let height = max(24, field.intrinsicContentSize.height)
        let width = min(bounds.width, max(150, field.intrinsicContentSize.width + 25))
        let x = imageFrame.minX + point.x * scale
        let y = imageFrame.minY + point.y * scale
        field.frame = CGRect(x: min(x, bounds.maxX - width), y: max(0, y - height), width: width, height: height)
        field.delegate = self
        input = field
        addSubview(field)
        model.finishTyping = { [weak self] in self?.endTyping() }
        window?.makeFirstResponder(field)

    }
    private func endTyping(cancelled: Bool = false) {
        guard let field = input else { return }
        input = nil
        model.finishTyping = nil
        let value = field.stringValue
        field.delegate = nil
        field.removeFromSuperview()
        defer { labelIndex = nil; needsDisplay = true }
        guard !cancelled, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var layers = model.marks
        var mark = labelIndex.map { layers[$0] } ?? model.currentMark
        mark.style = .text
        mark.label = value
        mark.positionText(at: labelAnchor, within: model.image.extent)
        let index = labelIndex ?? layers.count
        if labelIndex != nil { layers[index] = mark } else { layers.append(mark) }
        model.commit(layers)
        model.selected = index
    }
    func controlTextDidEndEditing(_ notification: Notification) { endTyping() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) || commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endTyping(cancelled: commandSelector == #selector(NSResponder.cancelOperation(_:)))
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }
    private enum Drag { case create, move(Int), resize(Int, CGPoint) }
    private var drag: Drag?
    private var start = CGPoint.zero
    private var draft: CGRect?
    private var pointer = CGPoint.zero
    private func draftMark(_ rect: CGRect) -> ScreenshotMark {
        var mark = model.currentMark
        mark.rect = rect
        if mark.style == .arrow {
            mark.pointsRight = pointer.x >= start.x
            mark.pointsUp = pointer.y >= start.y
        }
        return mark
    }
    private func draftLayers() -> [ScreenshotMark]? {
        guard let drag, let draft, draft.width > 0, draft.height > 0 else { return nil }
        var layers = model.marks
        switch drag {
        case .create: layers.append(draftMark(draft))
        case .move(let i), .resize(let i, _):
            guard layers.indices.contains(i) else { return nil }
            layers[i].rect = draft
        }
        return layers
    }
    init(model: AnnotationModel) { self.model = model; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    private var scale: CGFloat {
        max(0.0001, min((bounds.width - 24) / model.image.extent.width, (bounds.height - 24) / model.image.extent.height))
    }
    private var imageFrame: CGRect {
        let w = model.image.extent.width * scale, h = model.image.extent.height * scale
        return CGRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h)
    }
    private func imagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil), f = imageFrame
        return CGPoint(x: (min(max(p.x, f.minX), f.maxX) - f.minX) / scale,
                       y: (min(max(p.y, f.minY), f.maxY) - f.minY) / scale)
    }
    private func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let f = imageFrame
        if let preview = draftLayers().flatMap(model.renderPreview) ?? model.preview { NSGraphicsContext.current?.cgContext.draw(preview, in: f) }
        let selection = model.selected.flatMap { model.marks.indices.contains($0) ? model.marks[$0].rect : nil }
        guard let r = draft ?? selection else { return }
        let box = CGRect(x: f.minX + r.minX * scale, y: f.minY + r.minY * scale, width: r.width * scale, height: r.height * scale)
        NSColor.controlAccentColor.set()
        NSBezierPath(rect: box).stroke()
        if model.style == .text { return }
        for p in corners(box) { CGRect(x: p.x-3, y: p.y-3, width: 6, height: 6).fill() }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard imageFrame.contains(convert(event.locationInWindow, from: nil)) else { return }
        start = imagePoint(event)
        let textIndex = model.marks.indices.reversed().first { model.marks[$0].style == .text && model.marks[$0].rect.contains(start) }
        if let i = textIndex, event.clickCount == 2 {
            model.selected = i
            let r = model.marks[i].rect
            beginTyping(at: CGPoint(x: r.minX, y: r.maxY), index: i)
            return
        }
        if model.style == .text {
            if let i = textIndex, !event.modifierFlags.contains(.option) { model.selected = i; drag = .move(i); return }
            model.startMark()
            beginTyping(at: start, index: nil)
            return
        }
        if event.modifierFlags.contains(.option) { model.startMark(); drag = .create; return }
        if let i = model.selected, model.marks.indices.contains(i) {
            let r = model.marks[i].rect, handles = corners(r)
            if let index = handles.firstIndex(where: { hypot($0.x-start.x, $0.y-start.y) * scale <= 8 }) {
                drag = .resize(i, handles[3-index]); return
            }
        }
        if let i = model.marks.indices.reversed().first(where: { index in
            let mark = model.marks[index]
            guard mark.style == .arrow else { return mark.rect.contains(start) }
            let r = mark.rect
            let x = mark.pointsRight ? r.minX : r.maxX, y = mark.pointsUp ? r.minY : r.maxY
            let dx = mark.pointsRight ? r.width : -r.width, dy = mark.pointsUp ? r.height : -r.height
            let projection = ((start.x - x) * dx + (start.y - y) * dy) / max(0.001, dx * dx + dy * dy)
            let t = min(1, max(0, projection))
            return hypot(start.x - x - t * dx, start.y - y - t * dy) * scale <= 8
        }) {
            model.selected = i; drag = .move(i)
        } else { model.startMark(); drag = .create }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let p = imagePoint(event)
        pointer = p
        switch drag {
        case .move(let i):
            guard model.marks.indices.contains(i) else { return }
            let r = model.marks[i].rect, size = model.image.extent.size
            draft = CGRect(origin: CGPoint(x: min(max(0, r.minX+p.x-start.x), size.width-r.width),
                                           y: min(max(0, r.minY+p.y-start.y), size.height-r.height)), size: r.size)
        case .resize(_, let anchor): draft = span(anchor, p)
        case .create:
            var rect = span(start, p)
            if model.style == .arrow {
                rect.size.width = max(0.01, rect.width)
                rect.size.height = max(0.01, rect.height)
            }
            draft = rect
        }
        needsDisplay = true
    }
    private func span(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
    }
    override func mouseUp(with event: NSEvent) {
        defer { draft = nil; drag = nil; needsDisplay = true }
        guard let drag, let draft else { return }
        let size = model.style == .arrow ? max(draft.width, draft.height) : min(draft.width, draft.height)
        guard size * scale >= 2 else { return }
        var next = model.marks
        switch drag {
        case .create:
            next.append(draftMark(draft))
            model.commit(next)
            model.selected = next.count - 1
        case .move(let i), .resize(let i, _):
            guard next.indices.contains(i) else { return }
            next[i].rect = draft
            model.commit(next)
        }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { model.deleteSelection() }
        else { super.keyDown(with: event) }
    }
}
