import UIKit
import SwiftUI

/// Draws any moment of a highlight reel onto a 1080 x 1920 canvas (y down). The player calls
/// it every screen frame and the exporter every video frame, so the saved video matches what
/// played. Order: title over the map, then for each stop the path reaching it on the map and
/// its photos, then a closing card with the trip's numbers.
final class ReelRenderer: @unchecked Sendable {
    enum Part {
        case title
        case map(scene: Int)
        case photo(scene: Int, index: Int)
        case outro
    }

    struct Segment {
        var part: Part
        var start: Double
        var duration: Double
        /// How this part replaces the one before it.
        var transition: ReelPlan.Transition = .crossfade
    }

    let assets: ReelAssets
    let segments: [Segment]
    let duration: Double

    private let canvas = ReelAssets.canvas

    private let ink = UIColor(Theme.ink)
    private let canary = UIColor(Theme.canary)
    private let tomato = UIColor(Theme.tomato)

    init(assets: ReelAssets) {
        self.assets = assets
        var segments: [Segment] = []
        var clock = 0.0
        func add(_ part: Part, _ length: Double, _ transition: ReelPlan.Transition = .crossfade) {
            segments.append(Segment(part: part, start: clock, duration: length, transition: transition))
            clock += length
        }
        let pace = assets.plan.pace
        add(.title, 3.0)
        for (sceneIndex, scene) in assets.scenes.enumerated() {
            add(.map(scene: sceneIndex), pace.mapSeconds)
            for (photoIndex, item) in scene.photos.enumerated() {
                add(.photo(scene: sceneIndex, index: photoIndex), pace.photoSeconds, item.shot.transition)
            }
        }
        add(.outro, 3.4)
        self.segments = segments
        self.duration = clock
    }

    /// Draws time `t` (seconds) into `ctx`, whose coordinates are the 1080 x 1920 canvas.
    func draw(at t: Double, in ctx: CGContext) {
        let time = min(max(t, 0), duration)
        let index = segments.lastIndex { $0.start <= time } ?? 0
        let segment = segments[index]
        let local = time - segment.start
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        ink.setFill()
        ctx.fill(CGRect(origin: .zero, size: canvas))
        let length = Self.length(of: segment.transition)
        guard index > 0, local < length else {
            draw(segment, at: local, in: ctx)
            return
        }
        let previous = segments[index - 1]
        let p = ease(local / length)
        switch segment.transition {
        case .crossfade:
            draw(segment, at: local, in: ctx)
            layer(alpha: 1 - p, in: ctx) { draw(previous, at: previous.duration, in: ctx) }
        case .zoom:
            // The old shot rushes toward the viewer and fades, revealing the new one.
            draw(segment, at: local, in: ctx)
            layer(alpha: 1 - p, in: ctx) {
                ctx.translateBy(x: canvas.width / 2, y: canvas.height / 2)
                ctx.scaleBy(x: 1 + 0.6 * p, y: 1 + 0.6 * p)
                ctx.translateBy(x: -canvas.width / 2, y: -canvas.height / 2)
                draw(previous, at: previous.duration, in: ctx)
            }
        case .slide, .whip:
            // The new shot pushes the old one off to the left; a whip is quicker, with a streak.
            ctx.saveGState()
            ctx.translateBy(x: -canvas.width * p, y: 0)
            draw(previous, at: previous.duration, in: ctx)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.translateBy(x: canvas.width * (1 - p), y: 0)
            draw(segment, at: local, in: ctx)
            ctx.restoreGState()
            if segment.transition == .whip {
                UIColor.white.withAlphaComponent(0.35 * sin(.pi * p)).setFill()
                ctx.fill(CGRect(origin: .zero, size: canvas))
            }
        case .flash:
            // A hard cut under a white flash that fades.
            draw(segment, at: local, in: ctx)
            UIColor.white.withAlphaComponent(0.9 * (1 - p)).setFill()
            ctx.fill(CGRect(origin: .zero, size: canvas))
        }
    }

    /// Seconds each transition takes.
    static func length(of transition: ReelPlan.Transition) -> Double {
        switch transition {
        case .crossfade: 0.35
        case .zoom, .slide: 0.45
        case .whip: 0.28
        case .flash: 0.4
        }
    }

    private func layer(alpha: CGFloat, in ctx: CGContext, _ body: () -> Void) {
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        body()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func draw(_ segment: Segment, at local: Double, in ctx: CGContext) {
        let progress = min(1, local / segment.duration)
        switch segment.part {
        case .title: drawTitle(local: local, progress: progress, in: ctx)
        case .map(let scene): drawMap(scene: scene, progress: progress, in: ctx)
        case .photo(let scene, let index): drawPhoto(scene: scene, index: index, local: local, progress: progress, in: ctx)
        case .outro: drawOutro(local: local, in: ctx)
        }
    }

    // MARK: Parts

    private func drawTitle(local: Double, progress: Double, in ctx: CGContext) {
        drawMapBackground(zoom: 1 + 0.06 * progress, focus: CGPoint(x: canvas.width / 2, y: canvas.height / 2),
                          pan: .zero, dim: 0.5, in: ctx) { scale in
            // Every stop faintly, so the opening already hints at the route.
            for scene in assets.scenes { drawDot(at: scene.mapPoint, radius: 14 / scale, in: ctx) }
        }
        drawBottomShade(from: 0.45, alpha: 0.85, in: ctx)
        drawWordmark(size: 56, at: CGPoint(x: 72, y: 150), color: .white, alignment: .left, in: ctx)

        let reveal = ease(min(1, local / 0.8))
        let lift = (1 - reveal) * 40
        let trip = assets.trip
        let title = assets.plan.title.isEmpty ? trip.name : assets.plan.title
        var y = canvas.height - 260 + lift
        let subtitle = assets.plan.subtitle.isEmpty ? trip.places.map(\.name).joined(separator: ", ") : assets.plan.subtitle
        y = drawText(trip.dateRangeText, font: .systemFont(ofSize: 40, weight: .medium),
                     color: .white.withAlphaComponent(0.75 * reveal), bottom: y, in: ctx)
        y = drawText(subtitle, font: .systemFont(ofSize: 46, weight: .semibold),
                     color: .white.withAlphaComponent(0.9 * reveal), bottom: y - 14, in: ctx)
        y = drawText(title, font: .systemFont(ofSize: 112, weight: .bold), color: .white.withAlphaComponent(reveal),
                     bottom: y - 18, tracking: -2.5, in: ctx)
        drawAvatars(trip.members, origin: CGPoint(x: 72, y: canvas.height - 190 + lift), size: 76,
                    alpha: reveal, in: ctx)
    }

    private func drawMap(scene index: Int, progress: Double, in ctx: CGContext) {
        let scenes = assets.scenes
        let point = scenes[index].mapPoint
        // The path to this stop draws in over the first half, then its pin pops up.
        let grow = ease(min(1, progress / 0.5))
        let pop = progress < 0.5 ? 0 : spring((progress - 0.5) / 0.35)
        let camera = ease(progress)
        let center = CGPoint(x: canvas.width / 2, y: canvas.height * 0.42)
        let pan = CGPoint(x: (center.x - point.x) * camera * 0.55, y: (center.y - point.y) * camera * 0.55)
        drawMapBackground(zoom: 1 + 0.32 * camera, focus: point, pan: pan, dim: 0.2, in: ctx) { scale in
            let path = UIBezierPath()
            for k in 0...index {
                let p = scenes[k].mapPoint
                if k == 0 {
                    path.move(to: p)
                } else if k < index {
                    path.addLine(to: p)
                } else {
                    let from = scenes[k - 1].mapPoint
                    path.addLine(to: CGPoint(x: from.x + (p.x - from.x) * grow, y: from.y + (p.y - from.y) * grow))
                }
            }
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 12 / scale, color: UIColor.black.withAlphaComponent(0.6).cgColor)
            path.lineWidth = 9 / scale
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            UIColor.white.setStroke()
            path.stroke()
            ctx.restoreGState()
            for k in 0..<index {
                drawPin(number: k + 1, at: scenes[k].mapPoint, radius: 26 / scale, emphasis: false, in: ctx)
            }
            if index == 0 || grow >= 1 {
                drawPin(number: index + 1, at: point, radius: (44 / scale) * max(0.001, index == 0 ? spring(progress / 0.35) : pop),
                        emphasis: true, in: ctx)
            }
        }
        drawBottomShade(from: 0.6, alpha: 0.8, in: ctx)
        let stop = scenes[index].stop
        let reveal = ease(min(1, max(0, (progress - 0.15) / 0.4)))
        var y = canvas.height - 200
        y = drawText("Day \(assets.trip.dayNumber(for: stop.start))", font: .systemFont(ofSize: 40, weight: .medium),
                     color: .white.withAlphaComponent(0.75 * reveal), bottom: y, in: ctx)
        y = drawText(scenes[index].caption, font: .systemFont(ofSize: 80, weight: .bold),
                     color: .white.withAlphaComponent(reveal), bottom: y - 10, tracking: -1.5, in: ctx)
        _ = drawText("Stop \(index + 1) of \(scenes.count)", font: .systemFont(ofSize: 36, weight: .semibold),
                     color: canary.withAlphaComponent(reveal), bottom: y - 14, in: ctx)
    }

    private func drawPhoto(scene sceneIndex: Int, index: Int, local: Double, progress: Double, in ctx: CGContext) {
        let scene = assets.scenes[sceneIndex]
        let (photo, image, shot) = scene.photos[index]
        let move = CGFloat(ease(progress))
        let scale: CGFloat
        var drift = CGPoint.zero
        switch shot.motion {
        case .pushIn: scale = 1 + 0.12 * move
        case .pullOut: scale = 1.12 - 0.12 * move
        case .panLeft:
            scale = 1.12
            drift.x = canvas.width * 0.05 * (1 - 2 * move)
        case .panRight:
            scale = 1.12
            drift.x = -canvas.width * 0.05 * (1 - 2 * move)
        }
        drawFill(image, scale: scale, focus: CGPoint(x: shot.focusX, y: shot.focusY), drift: drift, in: ctx)
        drawBottomShade(from: 0.5, alpha: 0.8, in: ctx)
        drawWordmark(size: 44, at: CGPoint(x: 72, y: 140), color: .white.withAlphaComponent(0.9), alignment: .left, in: ctx)

        // The caption arrives with the stop's first photo and stays put for the rest.
        let reveal = index == 0 ? ease(min(1, local / 0.5)) : 1
        let trip = assets.trip
        var y = canvas.height - 200
        let when = "Day \(trip.dayNumber(for: photo.takenAt)), \(trip.text(photo.takenAt, .dateTime.hour().minute()))"
        y = drawText(when, font: .systemFont(ofSize: 40, weight: .medium),
                     color: .white.withAlphaComponent(0.75 * reveal), bottom: y, in: ctx)
        y = drawText(scene.caption, font: .systemFont(ofSize: 80, weight: .bold),
                     color: .white.withAlphaComponent(reveal), bottom: y - 10, tracking: -1.5, in: ctx)
        if let member = trip.member(photo.ownerID) {
            drawPhotographer(member, bottom: y - 24, in: ctx)
        }
    }

    private func drawOutro(local: Double, in ctx: CGContext) {
        func reveal(_ delay: Double) -> CGFloat { ease(min(1, max(0, (local - delay) / 0.6))) }
        drawWordmark(size: 170, at: CGPoint(x: canvas.width / 2, y: 520), color: .white.withAlphaComponent(reveal(0)),
                     alignment: .center, in: ctx)
        let line = assets.plan.outro.isEmpty ? "Everyone's photos, one trip." : assets.plan.outro
        drawCentered(line, font: .systemFont(ofSize: 50, weight: .semibold),
                     color: .white.withAlphaComponent(0.85 * reveal(0.25)), top: 760, in: ctx)

        let stats = assets.stats
        var lines = ["\(stats.photoCount) photos", "\(stats.stopCount) spots"]
        if stats.pathKm >= 1 { lines.append("\(Int(stats.pathKm.rounded())) km") }
        var top: CGFloat = 1000
        for (k, text) in lines.enumerated() {
            drawCentered(text, font: .systemFont(ofSize: 72, weight: .bold),
                         color: canary.withAlphaComponent(reveal(0.5 + Double(k) * 0.2)), top: top, in: ctx)
            top += 110
        }
        let members = assets.trip.members
        let size: CGFloat = 84
        let width = size + CGFloat(max(members.prefix(6).count - 1, 0)) * size * 0.7
        drawAvatars(members, origin: CGPoint(x: (canvas.width - width) / 2, y: top + 90), size: size,
                    alpha: reveal(1.2), in: ctx)
    }

    // MARK: Pieces

    /// The map under a camera that zooms toward `focus` and pans by `pan`; `overlay` draws in
    /// map coordinates and gets the zoom, to keep strokes the same width on screen.
    private func drawMapBackground(zoom: CGFloat, focus: CGPoint, pan: CGPoint, dim: CGFloat, in ctx: CGContext,
                                   overlay: (CGFloat) -> Void) {
        // Keep the zoomed map covering the canvas, so a pan never shows past its edges.
        var pan = pan
        if assets.map != nil {
            pan.x = min(focus.x * (zoom - 1), max((canvas.width - focus.x) * (1 - zoom), pan.x))
            pan.y = min(focus.y * (zoom - 1), max((canvas.height - focus.y) * (1 - zoom), pan.y))
        }
        ctx.saveGState()
        ctx.translateBy(x: pan.x, y: pan.y)
        ctx.translateBy(x: focus.x, y: focus.y)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.translateBy(x: -focus.x, y: -focus.y)
        if let map = assets.map {
            map.draw(in: CGRect(origin: .zero, size: canvas))
        }
        UIColor.black.withAlphaComponent(dim).setFill()
        ctx.fill(CGRect(origin: .zero, size: canvas).insetBy(dx: -canvas.width, dy: -canvas.height))
        overlay(zoom)
        ctx.restoreGState()
    }

    /// Fills the canvas with `image`, cropped so `focus` (0...1 within the photo) sits as near
    /// the middle as the photo allows, then drifted; it never shows past the photo's edges.
    private func drawFill(_ image: UIImage, scale: CGFloat, focus: CGPoint, drift: CGPoint, in ctx: CGContext) {
        let fit = max(canvas.width / image.size.width, canvas.height / image.size.height) * scale
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        // Subjects sit a little above centre, clear of the captions at the bottom.
        var x = canvas.width / 2 - focus.x * size.width + drift.x
        var y = canvas.height * 0.42 - focus.y * size.height + drift.y
        x = min(0, max(canvas.width - size.width, x))
        y = min(0, max(canvas.height - size.height, y))
        image.draw(in: CGRect(x: x, y: y, width: size.width, height: size.height))
    }

    private func drawBottomShade(from start: CGFloat, alpha: CGFloat, in ctx: CGContext) {
        let colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(alpha).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: canvas.height * start), end: CGPoint(x: 0, y: canvas.height),
                               options: [.drawsAfterEndLocation])
    }

    private func drawDot(at point: CGPoint, radius: CGFloat, in ctx: CGContext) {
        canary.withAlphaComponent(0.85).setFill()
        ctx.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }

    private func drawPin(number: Int, at point: CGPoint, radius: CGFloat, emphasis: Bool, in ctx: CGContext) {
        guard radius > 0.5 else { return }
        let circle = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: radius * 0.12), blur: radius * 0.5,
                      color: UIColor.black.withAlphaComponent(0.5).cgColor)
        (emphasis ? canary : UIColor.white).setFill()
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()
        if emphasis {
            UIColor.white.setStroke()
            ctx.setLineWidth(radius * 0.14)
            ctx.strokeEllipse(in: circle.insetBy(dx: radius * 0.07, dy: radius * 0.07))
        }
        let font = UIFont.systemFont(ofSize: radius * 1.05, weight: .bold)
        let text = NSAttributedString(string: "\(number)", attributes: [.font: font, .foregroundColor: ink])
        let size = text.size()
        text.draw(at: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2))
    }

    private func drawWordmark(size: CGFloat, at point: CGPoint, color: UIColor, alignment: NSTextAlignment, in ctx: CGContext) {
        let font = UIFont(name: "Futura-Bold", size: size) ?? .systemFont(ofSize: size, weight: .heavy)
        let alpha = color.cgColor.alpha
        let text = NSMutableAttributedString()
        for (part, tint) in [("re", color), (":", tomato.withAlphaComponent(alpha)), ("live", color)] {
            text.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: tint, .kern: -size * 0.04]))
        }
        let width = text.size().width
        let x = alignment == .center ? point.x - width / 2 : point.x
        text.draw(at: CGPoint(x: x, y: point.y - size / 2))
    }

    /// Left-aligned text whose last line sits on `bottom`; wraps to the canvas margins.
    /// Returns the top of what it drew, for stacking the next line above.
    @discardableResult
    private func drawText(_ string: String, font: UIFont, color: UIColor, bottom: CGFloat, tracking: CGFloat = 0,
                          in ctx: CGContext) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineHeightMultiple = 0.92
        let text = NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: color, .kern: tracking, .paragraphStyle: style,
        ])
        let width = canvas.width - 144
        let bounds = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let rect = CGRect(x: 72, y: bottom - ceil(bounds.height), width: width, height: ceil(bounds.height))
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 18, color: UIColor.black.withAlphaComponent(0.45 * color.cgColor.alpha).cgColor)
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        ctx.restoreGState()
        return rect.minY
    }

    private func drawCentered(_ string: String, font: UIFont, color: UIColor, top: CGFloat, in ctx: CGContext) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        text.draw(with: CGRect(x: 90, y: top, width: canvas.width - 180, height: font.lineHeight * 3),
                  options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    private func drawAvatars(_ members: [Member], origin: CGPoint, size: CGFloat, alpha: CGFloat, in ctx: CGContext) {
        for (k, member) in members.prefix(6).enumerated() {
            drawAvatar(member, at: CGPoint(x: origin.x + CGFloat(k) * size * 0.7, y: origin.y), size: size, alpha: alpha, in: ctx)
        }
    }

    private func drawAvatar(_ member: Member, at origin: CGPoint, size: CGFloat, alpha: CGFloat, in ctx: CGContext) {
        let circle = CGRect(origin: origin, size: CGSize(width: size, height: size))
        UIColor(member.color).withAlphaComponent(alpha).setFill()
        ctx.fillEllipse(in: circle)
        UIColor.white.withAlphaComponent(alpha).setStroke()
        ctx.setLineWidth(size * 0.05)
        ctx.strokeEllipse(in: circle.insetBy(dx: size * 0.025, dy: size * 0.025))
        let font = UIFont.systemFont(ofSize: size * 0.36, weight: .bold)
        let text = NSAttributedString(string: member.initials, attributes: [.font: font, .foregroundColor: ink.withAlphaComponent(alpha)])
        let textSize = text.size()
        text.draw(at: CGPoint(x: circle.midX - textSize.width / 2, y: circle.midY - textSize.height / 2))
    }

    /// Who took the photo: their avatar and first name.
    private func drawPhotographer(_ member: Member, bottom: CGFloat, in ctx: CGContext) {
        let size: CGFloat = 64
        drawAvatar(member, at: CGPoint(x: 72, y: bottom - size), size: size, alpha: 1, in: ctx)
        let font = UIFont.systemFont(ofSize: 38, weight: .semibold)
        let text = NSAttributedString(string: member.firstName, attributes: [.font: font, .foregroundColor: UIColor.white])
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 14, color: UIColor.black.withAlphaComponent(0.45).cgColor)
        text.draw(at: CGPoint(x: 72 + size + 18, y: bottom - size / 2 - text.size().height / 2))
        ctx.restoreGState()
    }

    // MARK: Timing

    private func ease(_ x: Double) -> CGFloat {
        let t = min(max(x, 0), 1)
        return CGFloat(t * t * (3 - 2 * t))
    }

    /// 0 to 1 with a little overshoot, for pins popping up.
    private func spring(_ x: Double) -> CGFloat {
        let t = min(max(x, 0), 1)
        return CGFloat(1 - pow(1 - t, 3) + sin(t * .pi) * 0.18)
    }
}
