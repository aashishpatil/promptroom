import SwiftUI
import PromptRoomCore

// MARK: - Shared Normalized Rect Resize Geometry (Crop & Shape Masks)

private enum NormalizedRectHandle: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight
    case top, bottom, left, right
    case move

    var isCorner: Bool {
        switch self {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return true
        default: return false
        }
    }
}

private func resizeNormalizedRect(
    start: NormalizedRect,
    handle: NormalizedRectHandle,
    dx: Double,
    dy: Double,
    lockedNormRatio: Double?,
    minSize: Double = 0.05
) -> NormalizedRect {
    if handle == .move {
        let nx = max(0.0, min(1.0 - start.width, start.x + dx))
        let ny = max(0.0, min(1.0 - start.height, start.y + dy))
        return NormalizedRect(x: nx, y: ny, width: start.width, height: start.height)
    }

    guard let ratio = lockedNormRatio, ratio > 0.01 else {
        // Freeform resize
        var minX = start.x
        var maxX = start.maxX
        var minY = start.y
        var maxY = start.maxY

        switch handle {
        case .topLeft:
            minX = max(0.0, min(maxX - minSize, start.x + dx))
            minY = max(0.0, min(maxY - minSize, start.y + dy))
        case .topRight:
            maxX = min(1.0, max(minX + minSize, start.maxX + dx))
            minY = max(0.0, min(maxY - minSize, start.y + dy))
        case .bottomLeft:
            minX = max(0.0, min(maxX - minSize, start.x + dx))
            maxY = min(1.0, max(minY + minSize, start.maxY + dy))
        case .bottomRight:
            maxX = min(1.0, max(minX + minSize, start.maxX + dx))
            maxY = min(1.0, max(minY + minSize, start.maxY + dy))
        case .left:
            minX = max(0.0, min(maxX - minSize, start.x + dx))
        case .right:
            maxX = min(1.0, max(minX + minSize, start.maxX + dx))
        case .top:
            minY = max(0.0, min(maxY - minSize, start.y + dy))
        case .bottom:
            maxY = min(1.0, max(minY + minSize, start.maxY + dy))
        case .move:
            break
        }
        return NormalizedRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).clamped(minSize: minSize)
    }

    // Aspect-ratio locked resize (w / h == ratio)
    let minW = max(minSize, minSize * ratio)

    switch handle {
    case .bottomRight:
        let anchorX = start.x
        let anchorY = start.y
        let maxW = min(1.0 - anchorX, (1.0 - anchorY) * ratio)
        let propW = max(start.width + dx, (start.height + dy) * ratio)
        let w = max(minW, min(maxW, propW))
        let h = w / ratio
        return NormalizedRect(x: anchorX, y: anchorY, width: w, height: h)

    case .topLeft:
        let anchorX = start.maxX
        let anchorY = start.maxY
        let maxW = min(anchorX, anchorY * ratio)
        let propW = max(start.width - dx, (start.height - dy) * ratio)
        let w = max(minW, min(maxW, propW))
        let h = w / ratio
        return NormalizedRect(x: anchorX - w, y: anchorY - h, width: w, height: h)

    case .topRight:
        let anchorX = start.x
        let anchorY = start.maxY
        let maxW = min(1.0 - anchorX, anchorY * ratio)
        let propW = max(start.width + dx, (start.height - dy) * ratio)
        let w = max(minW, min(maxW, propW))
        let h = w / ratio
        return NormalizedRect(x: anchorX, y: anchorY - h, width: w, height: h)

    case .bottomLeft:
        let anchorX = start.maxX
        let anchorY = start.y
        let maxW = min(anchorX, (1.0 - anchorY) * ratio)
        let propW = max(start.width - dx, (start.height + dy) * ratio)
        let w = max(minW, min(maxW, propW))
        let h = w / ratio
        return NormalizedRect(x: anchorX - w, y: anchorY, width: w, height: h)

    case .right:
        let anchorX = start.x
        let midY = start.midY
        let maxW = min(1.0 - anchorX, ratio)
        let w = max(minW, min(maxW, start.width + dx))
        let h = w / ratio
        let y = max(0.0, min(1.0 - h, midY - h * 0.5))
        return NormalizedRect(x: anchorX, y: y, width: w, height: h)

    case .left:
        let anchorX = start.maxX
        let midY = start.midY
        let maxW = min(anchorX, ratio)
        let w = max(minW, min(maxW, start.width - dx))
        let h = w / ratio
        let y = max(0.0, min(1.0 - h, midY - h * 0.5))
        return NormalizedRect(x: anchorX - w, y: y, width: w, height: h)

    case .bottom:
        let anchorY = start.y
        let midX = start.midX
        let maxH = min(1.0 - anchorY, 1.0 / ratio)
        let minH = max(minSize, minSize / ratio)
        let h = max(minH, min(maxH, start.height + dy))
        let w = h * ratio
        let x = max(0.0, min(1.0 - w, midX - w * 0.5))
        return NormalizedRect(x: x, y: anchorY, width: w, height: h)

    case .top:
        let anchorY = start.maxY
        let midX = start.midX
        let maxH = min(anchorY, 1.0 / ratio)
        let minH = max(minSize, minSize / ratio)
        let h = max(minH, min(maxH, start.height - dy))
        let w = h * ratio
        let x = max(0.0, min(1.0 - w, midX - w * 0.5))
        return NormalizedRect(x: x, y: anchorY - h, width: w, height: h)

    case .move:
        return start
    }
}

// MARK: - Interactive Non-Destructive Crop Overlay

struct CropOverlayView: View {
    @Binding var cropRect: NormalizedRect
    let aspectPreset: CropAspectPreset
    let originalImageAspect: Double
    let sourcePixelSize: CGSize

    @State private var dragStartRect: NormalizedRect? = nil
    @State private var activeHandle: NormalizedRectHandle? = nil

    private var lockedNormRatio: Double? {
        guard let targetPixelAspect = aspectPreset.targetAspectRatio(originalImageAspect: originalImageAspect) else {
            return nil
        }
        return targetPixelAspect / max(0.05, originalImageAspect)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let box = CGRect(
                x: cropRect.x * w,
                y: cropRect.y * h,
                width: cropRect.width * w,
                height: cropRect.height * h
            )
            let cropPxW = max(1, Int((cropRect.width * sourcePixelSize.width).rounded()))
            let cropPxH = max(1, Int((cropRect.height * sourcePixelSize.height).rounded()))

            ZStack(alignment: .topLeading) {
                // Dark scrim outside the crop box
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geo.size))
                    path.addRect(box)
                }
                .fill(Color.black.opacity(0.58), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                // Rule-of-Thirds interior grid
                Path { path in
                    for i in 1...2 {
                        let gx = box.minX + box.width * CGFloat(i) / 3.0
                        path.move(to: CGPoint(x: gx, y: box.minY))
                        path.addLine(to: CGPoint(x: gx, y: box.maxY))
                        let gy = box.minY + box.height * CGFloat(i) / 3.0
                        path.move(to: CGPoint(x: box.minX, y: gy))
                        path.addLine(to: CGPoint(x: box.maxX, y: gy))
                    }
                }
                .stroke(Color.white.opacity(activeHandle != nil ? 0.55 : 0.30), lineWidth: 0.75)
                .allowsHitTesting(false)

                // Crisp outer crop border
                Rectangle()
                    .stroke(Color.white.opacity(0.95), lineWidth: 1.5)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .shadow(color: .black.opacity(0.65), radius: 2)
                    .allowsHitTesting(false)

                // Live cropped pixel dimension pill inside top-left corner of crop box
                if box.width > 95 && box.height > 44 {
                    Text("\(cropPxW) × \(cropPxH)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4))
                        .position(x: box.minX + 46, y: box.minY + 18)
                        .allowsHitTesting(false)
                }

                // Interior drag-to-move hit area
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .frame(width: max(20, box.width - 28), height: max(20, box.height - 28))
                    .position(x: box.midX, y: box.midY)
                    .gesture(makeDragGesture(handle: .move, width: w, height: h))

                // 4 Edge mid-handles
                edgeHandle(width: 24, height: 4, at: CGPoint(x: box.midX, y: box.minY), handle: .top, canvasW: w, canvasH: h)
                edgeHandle(width: 24, height: 4, at: CGPoint(x: box.midX, y: box.maxY), handle: .bottom, canvasW: w, canvasH: h)
                edgeHandle(width: 4, height: 24, at: CGPoint(x: box.minX, y: box.midY), handle: .left, canvasW: w, canvasH: h)
                edgeHandle(width: 4, height: 24, at: CGPoint(x: box.maxX, y: box.midY), handle: .right, canvasW: w, canvasH: h)

                // 4 Corner handles
                cornerHandle(at: CGPoint(x: box.minX, y: box.minY), handle: .topLeft, canvasW: w, canvasH: h)
                cornerHandle(at: CGPoint(x: box.maxX, y: box.minY), handle: .topRight, canvasW: w, canvasH: h)
                cornerHandle(at: CGPoint(x: box.minX, y: box.maxY), handle: .bottomLeft, canvasW: w, canvasH: h)
                cornerHandle(at: CGPoint(x: box.maxX, y: box.maxY), handle: .bottomRight, canvasW: w, canvasH: h)
            }
            .coordinateSpace(name: "cropCanvas")
        }
    }

    private func cornerHandle(at point: CGPoint, handle: NormalizedRectHandle, canvasW: CGFloat, canvasH: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(Color.white)
                .frame(width: 11, height: 11)
                .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 2)
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        .position(point)
        .gesture(makeDragGesture(handle: handle, width: canvasW, height: canvasH))
    }

    private func edgeHandle(width: CGFloat, height: CGFloat, at point: CGPoint, handle: NormalizedRectHandle, canvasW: CGFloat, canvasH: CGFloat) -> some View {
        ZStack {
            Capsule()
                .fill(Color.white)
                .frame(width: width, height: height)
                .shadow(color: .black.opacity(0.55), radius: 2)
        }
        .frame(width: max(26, width + 10), height: max(26, height + 10))
        .contentShape(Rectangle())
        .position(point)
        .gesture(makeDragGesture(handle: handle, width: canvasW, height: canvasH))
    }

    private func makeDragGesture(handle: NormalizedRectHandle, width: CGFloat, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("cropCanvas"))
            .onChanged { value in
                if dragStartRect == nil {
                    dragStartRect = cropRect
                    activeHandle = handle
                }
                guard let start = dragStartRect else { return }
                let dx = Double(value.translation.width / max(1, width))
                let dy = Double(value.translation.height / max(1, height))
                cropRect = resizeNormalizedRect(
                    start: start,
                    handle: handle,
                    dx: dx,
                    dy: dy,
                    lockedNormRatio: lockedNormRatio
                )
            }
            .onEnded { _ in
                dragStartRect = nil
                activeHandle = nil
            }
    }
}

// MARK: - Interactive Custom Shape & Freehand Lasso Mask Overlay

struct CustomMaskOverlayView: View {
    @Binding var region: CustomMaskRegion
    let imageAspect: Double
    let isInteractive: Bool

    @State private var dragStartRect: NormalizedRect? = nil
    @State private var isDrawingLasso: Bool = false

    private var lockedNormRatio: Double? {
        guard region.shape.isAspectLocked else { return nil }
        return 1.0 / max(0.05, imageAspect)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let box = CGRect(
                x: region.rect.x * w,
                y: region.rect.y * h,
                width: region.rect.width * w,
                height: region.rect.height * h
            )
            let shapePath = buildShapePath(in: geo.size, box: box)

            ZStack {
                // Translucent mask fill preview when actively editing mask
                if isInteractive && (region.shape != .lasso || region.lassoPoints.count >= 3) {
                    if region.isInverted {
                        Path { path in
                            path.addRect(CGRect(origin: .zero, size: geo.size))
                            path.addPath(shapePath)
                        }
                        .fill(PromptRoomTheme.vermilion.opacity(0.24), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)
                    } else {
                        shapePath
                            .fill(PromptRoomTheme.cobalt.opacity(0.20))
                            .allowsHitTesting(false)
                    }
                }

                // High-contrast dark halo + Cobalt dashed selection outline
                if region.shape != .lasso || region.lassoPoints.count >= 2 {
                    shapePath
                        .stroke(Color.black.opacity(0.55), lineWidth: isInteractive ? 3.0 : 2.2)
                        .allowsHitTesting(false)

                    shapePath
                        .stroke(
                            region.isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.cobalt,
                            style: StrokeStyle(lineWidth: isInteractive ? 1.8 : 1.3, dash: isDrawingLasso ? [] : [6, 4])
                        )
                        .allowsHitTesting(false)
                }

                // Live closing segment & start anchor while actively tracing Lasso
                if isInteractive && region.shape == .lasso && isDrawingLasso,
                   let firstPt = region.lassoPoints.first,
                   let lastPt = region.lassoPoints.last,
                   region.lassoPoints.count >= 2 {
                    Path { p in
                        p.move(to: CGPoint(x: lastPt.x * w, y: lastPt.y * h))
                        p.addLine(to: CGPoint(x: firstPt.x * w, y: firstPt.y * h))
                    }
                    .stroke(Color.white.opacity(0.75), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                    .allowsHitTesting(false)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(PromptRoomTheme.cobalt, lineWidth: 1.5))
                        .position(x: firstPt.x * w, y: firstPt.y * h)
                        .allowsHitTesting(false)
                }

                if isInteractive {
                    if region.shape == .lasso {
                        // Full-canvas freehand lasso drawing layer
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let nx = max(0.0, min(1.0, Double(value.location.x / w)))
                                        let ny = max(0.0, min(1.0, Double(value.location.y / h)))
                                        let pt = NormalizedPoint(x: nx, y: ny)
                                        if !isDrawingLasso {
                                            isDrawingLasso = true
                                            var updated = region
                                            updated.lassoPoints = [pt]
                                            region = updated
                                        } else if let last = region.lassoPoints.last {
                                            let dist = hypot(pt.x - last.x, pt.y - last.y)
                                            if dist >= 0.008 {
                                                var updated = region
                                                updated.lassoPoints.append(pt)
                                                region = updated
                                            }
                                        }
                                    }
                                    .onEnded { _ in
                                        isDrawingLasso = false
                                    }
                            )

                        if region.lassoPoints.isEmpty && !isDrawingLasso {
                            HStack(spacing: 6) {
                                Image(systemName: "lasso")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(PromptRoomTheme.cobalt)
                                Text("Click and drag on the photo to trace a freehand lasso mask")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(PromptRoomTheme.textPrimary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(PromptRoomTheme.cardBg.opacity(0.90), in: Capsule())
                            .overlay(Capsule().stroke(PromptRoomTheme.strongBorder, lineWidth: 1))
                            .allowsHitTesting(false)
                        }
                    } else {
                        // Interior drag-to-move for Circle / Oval / Square / Rectangle
                        Rectangle()
                            .fill(Color.clear)
                            .contentShape(Rectangle())
                            .frame(width: max(20, box.width - 22), height: max(20, box.height - 22))
                            .position(x: box.midX, y: box.midY)
                            .gesture(makeShapeDragGesture(handle: .move, width: w, height: h))

                        // 4 Corner handles
                        maskHandleKnob(at: CGPoint(x: box.minX, y: box.minY), handle: .topLeft, canvasW: w, canvasH: h)
                        maskHandleKnob(at: CGPoint(x: box.maxX, y: box.minY), handle: .topRight, canvasW: w, canvasH: h)
                        maskHandleKnob(at: CGPoint(x: box.minX, y: box.maxY), handle: .bottomLeft, canvasW: w, canvasH: h)
                        maskHandleKnob(at: CGPoint(x: box.maxX, y: box.maxY), handle: .bottomRight, canvasW: w, canvasH: h)

                        // 4 Edge mid-handles
                        maskHandleKnob(at: CGPoint(x: box.midX, y: box.minY), handle: .top, canvasW: w, canvasH: h, isSmall: true)
                        maskHandleKnob(at: CGPoint(x: box.midX, y: box.maxY), handle: .bottom, canvasW: w, canvasH: h, isSmall: true)
                        maskHandleKnob(at: CGPoint(x: box.minX, y: box.midY), handle: .left, canvasW: w, canvasH: h, isSmall: true)
                        maskHandleKnob(at: CGPoint(x: box.maxX, y: box.midY), handle: .right, canvasW: w, canvasH: h, isSmall: true)
                    }
                }
            }
            .coordinateSpace(name: "maskCanvas")
        }
    }

    private func buildShapePath(in size: CGSize, box: CGRect) -> Path {
        Path { path in
            switch region.shape {
            case .circle, .oval:
                path.addEllipse(in: box)
            case .square, .rectangle:
                path.addRect(box)
            case .lasso:
                guard let first = region.lassoPoints.first else { return }
                path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                for pt in region.lassoPoints.dropFirst() {
                    path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                }
                if !isDrawingLasso && region.lassoPoints.count >= 3 {
                    path.closeSubpath()
                }
            }
        }
    }

    private func maskHandleKnob(
        at point: CGPoint,
        handle: NormalizedRectHandle,
        canvasW: CGFloat,
        canvasH: CGFloat,
        isSmall: Bool = false
    ) -> some View {
        let knobSize: CGFloat = isSmall ? 8 : 10
        return ZStack {
            Circle()
                .fill(region.isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.cobalt)
                .frame(width: knobSize, height: knobSize)
                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                .shadow(color: .black.opacity(0.45), radius: 2)
        }
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
        .position(point)
        .gesture(makeShapeDragGesture(handle: handle, width: canvasW, height: canvasH))
    }

    private func makeShapeDragGesture(handle: NormalizedRectHandle, width: CGFloat, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("maskCanvas"))
            .onChanged { value in
                if dragStartRect == nil {
                    dragStartRect = region.rect
                }
                guard let start = dragStartRect else { return }
                let dx = Double(value.translation.width / max(1, width))
                let dy = Double(value.translation.height / max(1, height))
                var updated = region
                updated.rect = resizeNormalizedRect(
                    start: start,
                    handle: handle,
                    dx: dx,
                    dy: dy,
                    lockedNormRatio: lockedNormRatio
                )
                region = updated
            }
            .onEnded { _ in
                dragStartRect = nil
            }
    }
}

// MARK: - Interactive Split Before / After Curtain View

struct SplitCompareCanvasView: View {
    let originalImage: NSImage
    let editedImage: NSImage
    @Binding var splitPosition: CGFloat

    var body: some View {
        Image(nsImage: editedImage)
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { geo in
                    let splitX = max(0, min(geo.size.width, geo.size.width * splitPosition))

                    ZStack(alignment: .leading) {
                        // Left side: Original clipped to splitX
                        Image(nsImage: originalImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .mask(
                                Rectangle()
                                    .frame(width: splitX)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            )

                        // Corner Labels
                        VStack {
                            HStack {
                                Text("ORIGINAL")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(PromptRoomTheme.textPrimary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(PromptRoomTheme.cardBg.opacity(0.86), in: RoundedRectangle(cornerRadius: 4))
                                Spacer()
                                Text("EDITED")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(PromptRoomTheme.textPrimary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(PromptRoomTheme.cardBg.opacity(0.86), in: RoundedRectangle(cornerRadius: 4))
                            }
                            .padding(10)
                            Spacer()
                        }

                        // Vertical Split Line + Tactile Grab Handle
                        Rectangle()
                            .fill(Color.white.opacity(0.92))
                            .frame(width: 1.5, height: geo.size.height)
                            .shadow(color: .black.opacity(0.65), radius: 3)
                            .position(x: splitX, y: geo.size.height / 2)

                        HStack(spacing: 2) {
                            Image(systemName: "chevron.left")
                            Image(systemName: "chevron.right")
                        }
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(PromptRoomTheme.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 6)
                        .background(PromptRoomTheme.cardBg.opacity(0.95), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.70), lineWidth: 1))
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                        .position(x: splitX, y: geo.size.height / 2)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                splitPosition = max(0.02, min(0.98, value.location.x / max(1, geo.size.width)))
                            }
                    )
                }
            }
    }
}
