import AppKit
import Metal
import SceneKit
import SwiftUI

@MainActor
enum Chip3DSnapshot {
    enum Failure: LocalizedError {
        case noRenderer, invalidPreview(String), pngEncoding

        var errorDescription: String? {
            switch self {
            case .noRenderer: return "No offscreen SceneKit renderer is available."
            case .invalidPreview(let name): return "Unknown CHIPSIM preview: \(name)"
            case .pngEncoding: return "Could not encode the 3D snapshot as PNG."
            }
        }
    }

    static func write(to path: String, seconds: Int, showSpreader: Bool) throws -> URL {
        var values: DieValues
        if let name = ProcessInfo.processInfo.environment["CHIPSIM"], !name.isEmpty {
            guard let spec = ChipCatalog.spec(for: name) else { throw Failure.invalidPreview(name) }
            values = DieValues(info: ChipCatalog.previewInfo(spec), spec: spec)
            values.loads = values.info.levels.map { level in
                (0..<level.cores).map { core in 55 + 40 * sin(1 + Double(core) * 0.9 + Double(level.index) * 2) }
            }
            values.gpu = 64
        } else {
            let monitor = Monitor.shared
            monitor.sampleNow(times: max(0, seconds))
            values = DieValues(info: monitor.info, spec: ChipCatalog.spec(for: monitor.info.chip))
            values.loads = monitor.info.levels.map { level in
                level.cpuIDs.map { monitor.snap.loads.indices.contains($0) ? monitor.snap.loads[$0] : 0 }
            }
            values.gpu = monitor.snap.gpuUtil ?? 0
        }
        let size = CGSize(width: 1440, height: 1120)
        let model = Chip3DScene(values, layout: .init(values))
        model.setLayers(Chip3DScene.defaultSeparation, showSpreader: showSpreader)
        model.positionCamera(azimuth: Chip3DScene.defaultAzimuth, elevation: Chip3DScene.defaultElevation,
                             zoom: 1, aspect: size.width / size.height)
        model.update(values, selected: nil, animated: false)
        SCNTransaction.flush()
        let bitmap: CGImage?
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = SCNRenderer(device: device, options: nil)
            renderer.scene = model.scene
            renderer.pointOfView = model.camera
            let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
            bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else {
            bitmap = try Chip3DSoftwareSnapshot.render(scene: model.scene, camera: model.camera, size: size)
        }
        guard let bitmap,
              let png = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]) else {
            throw Failure.pngEncoding
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let name = values.info.chip.replacingOccurrences(of: " ", with: "-")
        let destination = directory.appendingPathComponent(name + (showSpreader ? "-spreader" : "") + ".png")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: destination, options: .atomic)
        return destination
    }
}

struct Chip3DView: View {
    let values: DieValues
    @Binding var selected: ChipBlock?
    @State private var separation = Chip3DScene.defaultSeparation
    @State private var showSpreader = false
    @State private var reset = 0

    var body: some View {
        Chip3DSurface(values: values, selected: $selected, separation: separation,
                      showSpreader: showSpreader, reset: reset)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Slider(value: $separation, in: 0...1) { Text("Layers") }
                            .frame(maxWidth: 230)
                        Spacer(minLength: 0)
                        Toggle("Heat spreader", isOn: $showSpreader).toggleStyle(.checkbox)
                        Button("Reset view") { reset += 1 }
                    }
                    HStack {
                        Text("Drag to orbit · Scroll or pinch to zoom")
                        Spacer()
                        Text("Illustrative layout · Not to scale")
                    }
                    .font(.system(size: 10)).foregroundStyle(Palette(.dark).mute)
                }
                .font(.system(size: 11))
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color(hex: 0x171A20))
            }
            .background(Palette(.dark).base)
            .environment(\.colorScheme, .dark)
    }
}

private struct Chip3DSurface: NSViewRepresentable {
    let values: DieValues
    @Binding var selected: ChipBlock?
    let separation: Double
    let showSpreader: Bool
    let reset: Int

    func makeNSView(context: Context) -> Chip3DViewport {
        let view = Chip3DViewport(frame: .zero, options: nil)
        view.backgroundColor = NSColor(Palette(.dark).base)
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 60
        view.setAccessibilityLabel("Interactive 3D chip package")
        return view
    }

    func updateNSView(_ view: Chip3DViewport, context: Context) {
        let layout = Chip3DScene.Layout(values)
        if view.model?.layout != layout {
            let model = Chip3DScene(values, layout: layout)
            view.model = model
            view.scene = model.scene
            view.pointOfView = model.camera
            view.fitCamera()
        }
        view.onSelection = { selected = $0 }
        view.model?.setLayers(separation, showSpreader: showSpreader)
        view.model?.update(values, selected: selected)
        if view.reset != reset {
            view.reset = reset
            view.resetCamera()
        }
    }
}

private final class Chip3DViewport: SCNView {
    var model: Chip3DScene?
    var onSelection: ((ChipBlock?) -> Void)?
    var reset = 0
    private var azimuth = Chip3DScene.defaultAzimuth
    private var elevation = Chip3DScene.defaultElevation
    private var zoom = 1.0
    private var pointerStart = NSPoint.zero
    private var orbiting = false

    override func layout() {
        super.layout()
        fitCamera()
    }

    func fitCamera() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let aspect = Double(bounds.width / bounds.height)
        model?.positionCamera(azimuth: azimuth, elevation: elevation, zoom: zoom, aspect: aspect)
    }

    func resetCamera() {
        azimuth = Chip3DScene.defaultAzimuth
        elevation = Chip3DScene.defaultElevation
        zoom = 1
        fitCamera()
    }

    override func mouseDown(with event: NSEvent) {
        pointerStart = event.locationInWindow
        orbiting = false
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        if !orbiting {
            guard hypot(point.x - pointerStart.x, point.y - pointerStart.y) > 4 else { return }
            orbiting = true
        }
        azimuth -= event.deltaX * 0.009
        elevation = min(1.55, max(-1.45, elevation + event.deltaY * 0.009))
        fitCamera()
    }

    override func mouseUp(with event: NSEvent) {
        guard !orbiting else { return }
        let point = convert(event.locationInWindow, from: nil)
        let hit = hitTest(point, options: [
            .searchMode: SCNHitTestSearchMode.closest.rawValue,
            .categoryBitMask: Chip3DScene.hitMask
        ]).first
        onSelection?(hit.flatMap { model?.blocks[ObjectIdentifier($0.node)] })
    }

    override func scrollWheel(with event: NSEvent) {
        changeZoom(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.007 : 0.06))
    }

    override func magnify(with event: NSEvent) {
        changeZoom(event.magnification)
    }

    private func changeZoom(_ amount: Double) {
        zoom = min(3.4, max(0.55, zoom * exp(amount)))
        fitCamera()
    }
}

private final class Chip3DScene {
    struct Layout: Equatable {
        struct Level: Equatable {
            let index: Int
            let name: String
            let cores: Int
            let clusters: Int
        }

        let name: String
        let levels: [Level]
        let gpuCores: Int
        let packages: Int
        let split: Bool
        let neuralUnits: Int
        let accelerators: Bool

        init(_ values: DieValues) {
            name = values.info.chip
            levels = values.info.levels.map { Level(index: $0.index, name: $0.name, cores: $0.cores, clusters: $0.clusters) }
            gpuCores = values.gpuCores
            packages = values.spec?.packages ?? 1
            split = values.spec?.split ?? false
            neuralUnits = values.spec?.neuralUnits ?? 1
            accelerators = values.spec?.gpuNeuralAccelerators ?? false
        }
    }

    private enum Reading {
        case core(package: Int, level: Int, core: Int)
        case gpu
        case none
    }

    private struct Tile {
        let node: SCNNode
        let material: SCNMaterial
        let block: ChipBlock
        let reading: Reading
        let accent: NSColor
        var load: Double = -1
        var selected = false
    }

    static let defaultSeparation = 0.47
    static let defaultAzimuth = 0.34
    static let defaultElevation = 0.72
    static let hitMask = 1

    let layout: Layout
    let scene = SCNScene()
    let camera = SCNNode()
    private(set) var blocks: [ObjectIdentifier: ChipBlock] = [:]
    private let board = SCNNode()
    private let silicon = SCNNode()
    private let spreader = SCNNode()
    private var tiles: [Tile] = []
    private var separation = -1.0
    private var showSpreader = false
    private let boardWidth = 9.5
    private let packagePitch = 4.62
    private var boardDepth: Double { 5.45 + Double(layout.packages - 1) * packagePitch }

    init(_ values: DieValues, layout: Layout) {
        self.layout = layout
        scene.background.contents = NSColor(Palette(.dark).base)
        for layer in [board, silicon, spreader, camera] { scene.rootNode.addChildNode(layer) }
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.zNear = 0.1
        camera.camera?.zFar = 80
        light(.ambient, color: 0xC8D3E5, intensity: 420, from: SCNVector3Zero)
        light(.directional, color: 0xFFF1DE, intensity: 1120, from: SCNVector3(-7, 12, 6))
        light(.directional, color: 0xAAC7FF, intensity: 700, from: SCNVector3(5, 6, -9))
        light(.directional, color: 0xB8D0C4, intensity: 280, from: SCNVector3(0, -8, 4))
        buildBoard()
        for package in 0..<layout.packages {
            let part = values.half(package, of: layout.packages)
            let center = packageZ(package)
            buildSilicon(part, package: package, z: center)
            buildMemory(z: center)
        }
        buildSpreader()
    }

    func positionCamera(azimuth: Double, elevation: Double, zoom: Double, aspect: Double) {
        let radius = 24.0
        let targetY = 0.28
        let sine = abs(sin(azimuth)), cosine = abs(cos(azimuth))
        let width = boardWidth * cosine + boardDepth * sine
        let depth = boardWidth * sine + boardDepth * cosine
        let height = depth * abs(sin(elevation)) + 2.6 * abs(cos(elevation))
        camera.camera?.orthographicScale = max(width / aspect, height) * 0.60 / zoom
        camera.position = SCNVector3(radius * cos(elevation) * sin(azimuth),
                                     targetY + radius * sin(elevation),
                                     radius * cos(elevation) * cos(azimuth))
        camera.look(at: SCNVector3(0, targetY, 0))
    }

    func setLayers(_ amount: Double, showSpreader: Bool) {
        guard amount != separation || showSpreader != self.showSpreader else { return }
        separation = amount
        self.showSpreader = showSpreader
        board.position.y = -0.23 - 0.50 * amount
        silicon.position.y = 0.07 + 0.88 * amount
        spreader.position = SCNVector3(0, 0.69 + 2.7 * amount, -0.48 * amount)
        spreader.isHidden = !showSpreader
    }

    func update(_ values: DieValues, selected: ChipBlock?, animated: Bool = true) {
        let parts = (0..<layout.packages).map { values.half($0, of: layout.packages) }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.35 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        for index in tiles.indices {
            let tile = tiles[index]
            let reading: Double
            switch tile.reading {
            case .core(let package, let level, let core):
                let loads = parts[package].loads
                reading = loads.indices.contains(level) && loads[level].indices.contains(core) ? loads[level][core] : 0
            case .gpu:
                reading = values.gpu
            case .none:
                reading = 0
            }
            let load = reading.isFinite ? min(1, max(0, reading / 100)) : 0
            let active = tile.block == selected
            guard load != tile.load || active != tile.selected else { continue }
            tiles[index].load = load
            tiles[index].selected = active
            let scale = 1 + 0.30 * load
            tile.node.scale.y = scale
            tile.material.emission.intensity = 0.025 + 0.57 * load + (active ? 0.20 : 0)
            if active != tile.selected {
                tile.material.diffuse.contents = tile.accent.blended(withFraction: active ? 0.34 : 0.66, of: .black)
            }
        }
        SCNTransaction.commit()
    }

    private func packageZ(_ index: Int) -> Double {
        (Double(index) - Double(layout.packages - 1) / 2) * packagePitch
    }

    private func light(_ type: SCNLight.LightType, color: UInt32, intensity: CGFloat, from: SCNVector3) {
        let node = SCNNode()
        let light = SCNLight()
        light.type = type
        light.color = Self.color(color)
        light.intensity = intensity
        node.light = light
        node.position = from
        if type != .ambient { node.look(at: SCNVector3Zero) }
        scene.rootNode.addChildNode(node)
    }

    private static func color(_ hex: UInt32) -> NSColor { NSColor(Color(hex: hex)) }

    private func material(_ color: NSColor, gloss: CGFloat = 0.18) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = color
        material.specular.contents = NSColor(white: gloss, alpha: 1)
        material.shininess = 34
        return material
    }

    @discardableResult
    private func box(_ parent: SCNNode, _ material: SCNMaterial,
                     width: Double, height: Double, depth: Double, bevel: Double = 0,
                     x: Double = 0, y: Double = 0, z: Double = 0) -> SCNNode {
        let geometry = SCNBox(width: width, height: height, length: depth, chamferRadius: bevel)
        geometry.chamferSegmentCount = 1
        geometry.firstMaterial = material
        let node = SCNNode(geometry: geometry)
        node.categoryBitMask = 2
        node.position = SCNVector3(x, y, z)
        parent.addChildNode(node)
        return node
    }

    /// Rasterize directly into an explicit bitmap so texture resolution and
    /// appearance are independent of the current window and backing scale.
    private static func texture(size: CGSize, draw: (CGRect) -> Void) -> CGImage? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.cgImage
    }

    private func marking(_ text: String, on parent: SCNNode, x: Double, y: Double, z: Double,
                         size: Double = 0.15, color: UInt32 = 0xA3ACBD) {
        let ink = Self.color(color)
        let font = NSFont.monospacedSystemFont(ofSize: 48, weight: .semibold)
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        let bounds = line.size()
        let canvas = CGSize(width: ceil(bounds.width) + 4, height: ceil(bounds.height) + 4)
        let image = Self.texture(size: canvas) { _ in
            line.draw(at: CGPoint(x: 2, y: 2))
        }
        let plane = SCNPlane(width: size * canvas.width / bounds.height, height: size * canvas.height / bounds.height)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.writesToDepthBuffer = false
        plane.firstMaterial = material
        let node = SCNNode(geometry: plane)
        node.categoryBitMask = 2
        node.position = SCNVector3(x, y, z)
        node.eulerAngles.x = -.pi / 2
        parent.addChildNode(node)
    }

    // One reusable engraving per block type. Keeping the lanes in a texture
    // lets an 80-core GPU animate without adding hundreds of tiny mesh nodes.
    private enum Engraving: Hashable {
        case pipeline, quadrants, efficiency, gpu, acceleratedGPU, neural, cache

        func makeImage() -> CGImage? {
            Chip3DScene.texture(size: CGSize(width: 128, height: 128)) { bounds in
                NSColor(white: 0.42, alpha: 1).setFill()
                bounds.fill()
                func cell(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
                    NSRect(x: x, y: y, width: w, height: h).fill()
                }
                NSColor(white: 0.94, alpha: 1).setFill()
                switch self {
                case .pipeline:
                    cell(10, 10, 18, 108)
                    for i in 0..<5 { cell(36, 10 + 22 * i, 80, 16) }
                case .quadrants:
                    for i in 0..<4 { cell(11 + i % 2 * 57, 11 + i / 2 * 57, 49, 49) }
                case .efficiency:
                    cell(10, 16, 38, 96)
                    cell(57, 16, 61, 40)
                    cell(57, 65, 61, 47)
                case .gpu, .acceleratedGPU:
                    for i in 0..<6 { cell(10 + i % 3 * 38, 27 + i / 3 * 48, 30, 40) }
                    if self == .acceleratedGPU { NSColor(Palette.neural).setFill() }
                    cell(10, 7, 106, 13)
                case .neural:
                    for i in 0..<16 { cell(3 + i % 8 * 16, 10 + i / 8 * 59, 13, 49) }
                case .cache:
                    for i in 0..<22 { cell(1 + 6 * i, 8, 3, 112) }
                }
            }
        }
    }
    private var engravings: [Engraving: CGImage] = [:]

    private func tile(_ block: ChipBlock, reading: Reading = .none, color: NSColor, on parent: SCNNode? = nil,
                      width: Double, height: Double, depth: Double, x: Double, y: Double, z: Double) {
        let surface = material(color.blended(withFraction: 0.66, of: .black) ?? color, gloss: 0.25)
        let engraving: Engraving?
        switch (block, reading) {
        case (.level(let k), .core):
            engraving = k == 0 ? .pipeline : (layout.levels.first { $0.index == k }?.name == "Efficiency" ? .efficiency : .quadrants)
        case (.gpu, _): engraving = layout.accelerators ? .acceleratedGPU : .gpu
        case (.neural, _): engraving = .neural
        case (.cache, _): engraving = .cache
        default: engraving = nil
        }
        if let engraving {
            let image = engravings[engraving] ?? engraving.makeImage()
            engravings[engraving] = image
            surface.multiply.contents = image
        }
        surface.emission.contents = color
        let node = box(parent ?? silicon, surface, width: width, height: height, depth: depth,
                       bevel: min(0.047, height * 0.32), x: x, y: y, z: z)
        node.pivot = SCNMatrix4MakeTranslation(0, -height / 2, 0)
        node.categoryBitMask = Self.hitMask
        blocks[ObjectIdentifier(node)] = block
        tiles.append(Tile(node: node, material: surface, block: block, reading: reading, accent: color))
    }

    private func buildBoard() {
        let substrate = material(Self.color(0x142923))
        let laminate = material(Self.color(0x28483D))
        box(board, substrate, width: boardWidth, height: 0.30, depth: boardDepth, bevel: 0.10)
        box(board, laminate, width: boardWidth - 0.04, height: 0.035, depth: boardDepth - 0.04, bevel: 0.015, y: -0.058)

        let contacts = SCNNode()
        let ball = SCNSphere(radius: 0.108)
        ball.segmentCount = 8
        ball.firstMaterial = material(Self.color(0x9E9D91), gloss: 0.62)
        let rows = Int(boardDepth / 0.42) - 1
        for row in 0..<rows {
            for column in 0..<21 where abs(column - 10) > 1 || abs(row - rows / 2) > 1 {
                let node = SCNNode(geometry: ball)
                node.position = SCNVector3(Double(column - 10) * 0.42, -0.212, (Double(row) - Double(rows - 1) / 2) * 0.42)
                contacts.addChildNode(node)
            }
        }
        board.addChildNode(contacts.flattenedClone())

        let routing = SCNNode()
        let trace = material(Self.color(0x335649), gloss: 0.35)
        let pad = material(Self.color(0x958062), gloss: 0.50)
        let borderZ = boardDepth / 2 - 0.24
        for side in [-1.0, 1.0] {
            box(routing, trace, width: boardWidth - 0.49, height: 0.007, depth: 0.019, y: 0.151, z: side * borderZ)
            box(routing, trace, width: 0.019, height: 0.007, depth: borderZ * 2, x: side * 4.505, y: 0.151)
            for package in 0..<layout.packages {
                let center = packageZ(package)
                for lane in 0..<19 {
                    let offset = (Double(lane) - 9) * 0.172
                    let length = 0.50 + Double(lane % 6) * 0.08
                    box(routing, trace, width: length, height: 0.006, depth: 0.015,
                        x: side * (3.35 + length / 2), y: 0.153, z: center + offset)
                    box(routing, pad, width: 0.12, height: 0.016, depth: 0.054,
                        x: side * 4.33, y: 0.16, z: center + offset)
                }
            }
        }
        if layout.packages > 1 {
            let interconnect = SCNNode()
            box(interconnect, material(Self.color(0x46405F)), width: 5.9, height: 0.028, depth: 0.73, bevel: 0.012, y: 0.02)
            let bridge = material(Self.color(0xA897C5))
            for lane in 0..<32 {
                box(interconnect, bridge, width: 0.019, height: 0.010, depth: 0.71, x: (Double(lane) - 15.5) * 0.174, y: 0.04)
            }
            silicon.addChildNode(interconnect.flattenedClone())
        }
        board.addChildNode(routing.flattenedClone())
        marking(layout.name.uppercased() + "   /   " + (layout.packages > 1 ? "ULTRAFUSION" : "PACKAGE"),
                on: board, x: 0, y: 0.156, z: boardDepth / 2 - 0.41, size: 0.19, color: 0xB3C5B7)
    }

    private func buildSilicon(_ values: DieValues, package: Int, z: Double) {
        let edge = material(Self.color(0x3A404C), gloss: 0.38)
        let die = material(Self.color(0x12151A), gloss: 0.50)
        // Normalize die footprints to the viewport while preserving the relative GPU area.
        let gpuWeight = max(9, Double(values.gpuCores))
        let cpuWeight = 12 + Double(values.info.levels.reduce(0) { $0 + $1.cores } / layout.packages) * 0.48
        let gpuWidth = 6.50 * gpuWeight / (cpuWeight + gpuWeight)
        let cpuWidth = 6.50 - gpuWidth
        let cpuX = -3.32 + cpuWidth / 2
        let gpuX = 3.32 - gpuWidth / 2
        let bankWidth = cpuWidth - 0.25
        if layout.split {
            for (center, width) in [(cpuX, cpuWidth), (gpuX, gpuWidth)] {
                box(silicon, edge, width: width, height: 0.17, depth: 4.24, bevel: 0.055, x: center, z: z)
                box(silicon, die, width: width - 0.05, height: 0.10, depth: 4.19, bevel: 0.035, x: center, y: 0.089, z: z)
            }
        } else {
            box(silicon, edge, width: 6.64, height: 0.17, depth: 4.24, bevel: 0.055, z: z)
            box(silicon, die, width: 6.59, height: 0.10, depth: 4.19, bevel: 0.035, y: 0.089, z: z)
        }

        let service = material(Self.color(0x282D38))
        let controllerEdges = layout.split ? [3.18 - gpuWidth + 0.27, 3.18] : [-3.18, 3.18]
        for edgeX in controllerEdges {
            for lane in 0..<8 {
                tile(.memory, color: NSColor(Palette.memory), width: 0.12, height: 0.048, depth: 0.26,
                     x: edgeX, y: 0.14, z: z - 1.68 + Double(lane) * 0.475)
            }
        }

        let levels = values.info.levels
        let clusterCounts = levels.map { max(1, $0.clusters / layout.packages) }
        let rowPitch = 2.77 / Double(max(1, clusterCounts.reduce(0, +)))
        var row = 0
        for (index, level) in levels.enumerated() {
            let clusters = clusterCounts[index]
            let count = level.cores / layout.packages
            let hue = NSColor(Palette.level(level))
            let fast = level.index == 0
            let efficient = !fast && level.isEfficiency
            for cluster in 0..<clusters {
                let first = cluster * count / clusters
                let end = (cluster + 1) * count / clusters
                let columns = efficient ? min(2, end - first) : end - first
                guard columns > 0 else { continue }
                let rows = (end - first + columns - 1) / columns
                let top = z - 1.86 + Double(row) * rowPitch
                let depth = (rowPitch - 0.14) / Double(rows)
                let pitch = (bankWidth - 0.24) / Double(columns)
                let w = min(pitch * 0.88, depth * (fast ? 0.53 : efficient ? 1.9 : 0.84))
                let d = efficient ? min(depth * 0.80, w / 1.9) : fast ? depth * 0.87 : w
                let height = fast ? 0.31 : efficient ? 0.085 : 0.17
                let groupWidth = min(bankWidth - 0.24, Double(columns) * (w + 0.065))
                let left = cpuX - groupWidth / 2
                for core in first..<end {
                    let slot = core - first
                    tile(.level(level.index), reading: .core(package: package, level: level.index, core: core),
                         color: hue, width: w, height: height, depth: d,
                         x: left + (Double(slot % columns) + 0.5) * groupWidth / Double(columns),
                         y: 0.14, z: top + (Double(slot / columns) + 0.5) * depth)
                }
                tile(.level(level.index), color: hue, width: groupWidth, height: 0.045, depth: 0.072,
                     x: cpuX, y: 0.14, z: top + rowPitch - 0.11)
                if cluster == 0 {
                    marking(level.name.uppercased(), on: silicon, x: cpuX, y: 0.15,
                            z: top - 0.07, size: 0.10)
                }
                row += 1
            }
        }

        let gpuCount = values.gpuCores
        let columns = Int(ceil(sqrt(Double(gpuCount) * 2.4)))
        let rows = (gpuCount + columns - 1) / columns
        let gridWidth = gpuWidth - 0.58
        let horizontal = gridWidth / Double(columns)
        let vertical = 2.30 / Double(rows)
        box(silicon, service, width: gridWidth + 0.09, height: 0.035, depth: 2.38, bevel: 0.014, x: gpuX, y: 0.152, z: z - 0.29)
        for gpu in 0..<gpuCount {
            tile(.gpu, reading: .gpu, color: NSColor(Palette.gpu),
                 width: horizontal * 0.80, height: 0.135, depth: vertical * 0.78,
                 x: gpuX + (Double(gpu % columns) - Double(columns - 1) / 2) * horizontal, y: 0.169,
                 z: z - 0.29 + (Double(gpu / columns) - Double(rows - 1) / 2) * vertical)
        }
        let gpuLabel = "GPU  /  \(gpuCount)" + (layout.accelerators ? " + AI" : "")
        marking(gpuLabel, on: silicon, x: gpuX, y: 0.16, z: z - 1.58, size: 0.115)

        let unitCount = max(1, layout.neuralUnits / layout.packages)
        for unit in 0..<unitCount {
            let width = (bankWidth - 0.23) / Double(unitCount)
            tile(.neural, color: NSColor(Palette.neural), width: width - 0.07, height: 0.12, depth: 0.60,
                 x: cpuX + (Double(unit) - Double(unitCount - 1) / 2) * width, y: 0.139, z: z + 1.55)
        }
        tile(.cache, color: Self.color(0x869AB0), width: gridWidth, height: 0.105, depth: 0.60,
             x: gpuX, y: 0.139, z: z + 1.55)
        marking("NEURAL ENGINE", on: silicon, x: cpuX, y: 0.156, z: z + 1.11, size: 0.112, color: 0xA3DDCC)
        marking("SYSTEM CACHE", on: silicon, x: gpuX, y: 0.156, z: z + 1.11, size: 0.112)
    }

    private func buildMemory(z: Double) {
        let spacer = material(Self.color(0x282333))
        for side in [-1.0, 1.0] {
            let x = side * 3.92
            box(board, spacer, width: 0.89, height: 0.063, depth: 2.92, bevel: 0.025, x: x, y: 0.182, z: z)
            tile(.memory, color: Self.color(0x716783), on: board,
                 width: 0.83, height: 0.23, depth: 2.81, x: x, y: 0.216, z: z)
            marking("LPDDR", on: board, x: x, y: 0.452, z: z, size: 0.105, color: 0xC2B4D7)
        }
    }

    private func buildSpreader() {
        let rim = material(Self.color(0xA0AFC3), gloss: 0.66)
        rim.transparency = 0.59
        rim.writesToDepthBuffer = false
        let panel = material(Self.color(0x9FB9DA), gloss: 0.52)
        panel.transparency = 0.10
        panel.writesToDepthBuffer = false
        let width = 7.36
        let depth = boardDepth - 0.77
        box(spreader, panel, width: width, height: 0.065, depth: depth, bevel: 0.027).categoryBitMask = 2
        for side in [-1.0, 1.0] {
            box(spreader, rim, width: width + 0.18, height: 0.095, depth: 0.13, bevel: 0.037,
                z: side * depth / 2).categoryBitMask = 2
            box(spreader, rim, width: 0.13, height: 0.095, depth: depth - 0.13, bevel: 0.037,
                x: side * (width + 0.05) / 2).categoryBitMask = 2
        }
    }
}
