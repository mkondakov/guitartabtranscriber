#!/usr/bin/env swift
// Draws the app icon and writes every size into the asset catalog, plus docs/icon.png.
//
//   swift scripts/make_icon.swift            (from the repository root)
//
// The idea: six strings vibrate like a sound wave behind a video's play button, then settle
// into a guitar tab with fret numbers. Sizes of 64 px and below use a simplified drawing
// (three straight strings, plain notes) so they stay legible.
import AppKit
import CoreText
import SwiftUI

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
}
func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))!
}
func smoothstep(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

/// Apple's continuous-corner icon shape.
func squircle(_ r: CGRect) -> CGPath {
    Path(roundedRect: r, cornerRadius: r.width * 0.2237, style: .continuous).cgPath
}

/// Play triangle with rounded corners, visually centred on `center`.
func playTriangle(center: CGPoint, radius: CGFloat, corner: CGFloat) -> CGPath {
    let points = [0, 2, 4].map { k -> CGPoint in
        let a = CGFloat(k) * .pi / 3
        return CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a))
    }
    let path = CGMutablePath()
    path.move(to: CGPoint(x: (points[2].x + points[0].x) / 2, y: (points[2].y + points[0].y) / 2))
    for i in 0..<3 { path.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % 3], radius: corner) }
    path.closeSubpath()
    return path
}

/// All coordinates are in Apple's 1024-point icon grid (824-point body), y pointing up.
func draw(in ctx: CGContext, pixels: Int) {
    let simple = pixels <= 64
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let body = simple ? CGRect(x: 64, y: 64, width: 896, height: 896) : CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(body)

    // Body with a soft drop shadow.
    ctx.saveGState()
    if !simple { ctx.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 24 * CGFloat(pixels) / 1024, color: rgb(0, 0.35)) }
    ctx.addPath(shape); ctx.setFillColor(rgb(0x1B1440)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    ctx.drawLinearGradient(gradient([(rgb(0x3A2380), 0), (rgb(0x1D1648), 0.55), (rgb(0x0B1230), 1)]),
                           start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    let play = simple ? CGPoint(x: 340, y: 512) : CGPoint(x: 336, y: 512)
    ctx.drawRadialGradient(gradient([(rgb(0xFF4F7B, 0.55), 0), (rgb(0xFF4F7B, 0), 1)]),
                           startCenter: play, startRadius: 0, endCenter: play, endRadius: 400, options: [])
    ctx.drawRadialGradient(gradient([(rgb(0x2FD9E8, 0.28), 0), (rgb(0x2FD9E8, 0), 1)]),
                           startCenter: CGPoint(x: 860, y: 512), startRadius: 0, endCenter: CGPoint(x: 860, y: 512), endRadius: 420, options: [])

    // Strings: a sound wave on the left that settles into straight tab lines on the right.
    let count = simple ? 3 : 6
    let spacing: CGFloat = simple ? 230 : 104
    func stringY(_ i: Int) -> CGFloat { 512 + (CGFloat(count - 1) / 2 - CGFloat(i)) * spacing }
    let strings = CGMutablePath()
    for i in 0..<count {
        var x: CGFloat = 60
        strings.move(to: CGPoint(x: x, y: stringY(i)))
        while x < 1000 {
            x += 2
            let amplitude = simple ? 0 : 40 * (1 - smoothstep(330, 660, x)) * (0.75 + 0.25 * sin(x / 47 + CGFloat(i) * 2.1))
            strings.addLine(to: CGPoint(x: x, y: stringY(i) + amplitude * sin(x / 17)))
        }
    }
    ctx.saveGState()
    ctx.addPath(strings)
    ctx.setLineWidth(simple ? 58 : 13); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(gradient([(rgb(0xF0367E, 0.75), 0), (rgb(0xFF9A5A), 0.45), (rgb(0xC9A6FF), 0.68), (rgb(0x7FE9F5), 1)]),
                           start: CGPoint(x: body.minX, y: 0), end: CGPoint(x: body.maxX, y: 0), options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
    ctx.restoreGState()

    // Notes on the strings.
    let notes: [(x: CGFloat, string: Int, fret: String)] = simple
        ? [(720, 0, ""), (720, 2, "")]
        : [(684, 1, "7"), (684, 4, "5"), (822, 0, "5"), (822, 2, "8")]
    for note in notes {
        let r: CGFloat = simple ? 104 : 60
        let c = CGPoint(x: note.x, y: stringY(note.string))
        let circle = CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil)
        ctx.saveGState()
        if !simple { ctx.setShadow(offset: CGSize(width: 0, height: -5 * CGFloat(pixels) / 1024), blur: 14 * CGFloat(pixels) / 1024, color: rgb(0, 0.45)) }
        ctx.addPath(circle); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(circle); ctx.clip()
        ctx.drawLinearGradient(gradient([(rgb(0xFFFFFF), 0), (rgb(0xC4F4FA), 1)]),
                               start: CGPoint(x: c.x, y: c.y + r), end: CGPoint(x: c.x, y: c.y - r), options: [])
        ctx.restoreGState()
        guard !note.fret.isEmpty else { continue }
        let font = CTFontCreateWithName("AvenirNext-Heavy" as CFString, 92, nil)
        let text = NSAttributedString(string: note.fret, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(0x1D1648)])
        let line = CTLineCreateWithAttributedString(text)
        ctx.textPosition = .zero
        let bounds = CTLineGetImageBounds(line, ctx)
        let box = ctx.convertToUserSpace(ctx.convertToDeviceSpace(bounds))
        ctx.textPosition = CGPoint(x: c.x - box.midX, y: c.y - box.midY)
        CTLineDraw(line, ctx)
    }

    // Play button.
    let triangle = playTriangle(center: play, radius: simple ? 235 : 218, corner: simple ? 40 : 42)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * CGFloat(pixels) / 1024), blur: 30 * CGFloat(pixels) / 1024, color: rgb(0x1A0830, 0.6))
    ctx.addPath(triangle); ctx.setFillColor(rgb(0xFF5A6E)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(triangle); ctx.clip()
    ctx.drawLinearGradient(gradient([(rgb(0xFFC46B), 0), (rgb(0xFF6B63), 0.5), (rgb(0xF0367E), 1)]),
                           start: CGPoint(x: play.x - 120, y: play.y + 170), end: CGPoint(x: play.x + 60, y: play.y - 170), options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
    ctx.restoreGState()

    // Fine highlight along the top edge.
    if !simple {
        ctx.addPath(shape); ctx.setLineWidth(6)
        ctx.replacePathWithStrokedPath(); ctx.clip()
        ctx.drawLinearGradient(gradient([(rgb(0xFFFFFF, 0.38), 0), (rgb(0xFFFFFF, 0.04), 1)]),
                               start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.midY), options: [.drawsAfterEndLocation])
    }
    ctx.restoreGState()
}

func png(pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    draw(in: ctx, pixels: pixels)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let catalog = URL(fileURLWithPath: "App/Assets.xcassets")
let iconSet = catalog.appendingPathComponent("AppIcon.appiconset")
guard FileManager.default.fileExists(atPath: "project.yml") else { fatalError("run from the repository root") }
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)

let info = #""info" : { "author" : "xcode", "version" : 1 }"#
try "{ \(info) }\n".write(to: catalog.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
var images: [String] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try png(pixels: size * scale).write(to: iconSet.appendingPathComponent(name))
        images.append(#"    { "filename" : "\#(name)", "idiom" : "mac", "scale" : "\#(scale)x", "size" : "\#(size)x\#(size)" }"#)
    }
}
try "{\n  \"images\" : [\n\(images.joined(separator: ",\n"))\n  ],\n  \(info)\n}\n"
    .write(to: iconSet.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try png(pixels: 1024).write(to: URL(fileURLWithPath: "docs/icon.png"))
print("wrote \(images.count) icons to \(iconSet.path) and docs/icon.png")
