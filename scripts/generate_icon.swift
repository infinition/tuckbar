#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let outPNG = args.count > 1 ? args[1] : "icon_1024.png"

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

let rect = CGRect(x: 0, y: 0, width: size, height: size)
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// Outer macOS squircle
let insetRect = rect.insetBy(dx: 72, dy: 72)
let bgPath = CGPath(roundedRect: insetRect, cornerWidth: 196, cornerHeight: 196, transform: nil)

ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()

let bgColors = [
    CGColor(red: 0.10, green: 0.13, blue: 0.20, alpha: 1.0),
    CGColor(red: 0.04, green: 0.06, blue: 0.11, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 0, y: CGFloat(size)),
        end: CGPoint(x: CGFloat(size), y: 0),
        options: []
    )
}

// Soft cyan-sky ambient glow behind the infinity loop
let center = CGPoint(x: 512, y: 512)
let glowColors = [
    CGColor(red: 0.20, green: 0.74, blue: 0.92, alpha: 0.28),
    CGColor(red: 0.28, green: 0.48, blue: 0.96, alpha: 0.10),
    CGColor(red: 0.04, green: 0.06, blue: 0.11, alpha: 0.0)
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.55, 1.0]) {
    ctx.drawRadialGradient(glow, startCenter: center, startRadius: 24, endCenter: center, endRadius: 430, options: [])
}
ctx.restoreGState()

// Outer hairline rim
ctx.saveGState()
ctx.addPath(bgPath)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
ctx.setLineWidth(6)
ctx.strokePath()
ctx.restoreGState()

// Subtle menu bar pill container inside squircle
let pillRect = CGRect(x: 164, y: 312, width: 696, height: 400)
let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 120, cornerHeight: 120, transform: nil)
ctx.saveGState()
ctx.addPath(pillPath)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.055))
ctx.fillPath()
ctx.addPath(pillPath)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.15))
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// Parametric smooth lemniscate / infinity path (centered at 512, 512)
let infPath = CGMutablePath()
let steps = 240
let a: CGFloat = 248.0
let yScale: CGFloat = 1.18
for i in 0...steps {
    let t = (CGFloat(i) / CGFloat(steps)) * .pi * 2.0
    let sinT = sin(t)
    let cosT = cos(t)
    let denom = 1.0 + sinT * sinT
    let x = 512.0 + (a * cosT) / denom
    let y = 512.0 + (a * sinT * cosT * yScale) / denom
    let pt = CGPoint(x: x, y: y)
    if i == 0 {
        infPath.move(to: pt)
    } else {
        infPath.addLine(to: pt)
    }
}
infPath.closeSubpath()

// Stroke infinity path with gradient using stroked path clip
if let stroked = Optional(infPath.copy(strokingWithWidth: 64, lineCap: .round, lineJoin: .round, miterLimit: 4)) {
    ctx.saveGState()
    ctx.addPath(stroked)
    ctx.clip()

    let loopColors = [
        CGColor(red: 0.24, green: 0.88, blue: 0.82, alpha: 1.0),
        CGColor(red: 0.24, green: 0.68, blue: 0.98, alpha: 1.0),
        CGColor(red: 0.50, green: 0.46, blue: 0.98, alpha: 1.0)
    ] as CFArray
    if let loopGrad = CGGradient(colorsSpace: colorSpace, colors: loopColors, locations: [0.0, 0.5, 1.0]) {
        ctx.drawLinearGradient(
            loopGrad,
            start: CGPoint(x: 240, y: 512),
            end: CGPoint(x: 784, y: 512),
            options: []
        )
    }
    ctx.restoreGState()

    // Crisp soft inner highlight stroke
    ctx.saveGState()
    ctx.addPath(infPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.26))
    ctx.setLineWidth(14)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()
}

guard let cgImg = ctx.makeImage() else { fatalError("Failed to create image") }
let rep = NSBitmapImageRep(cgImage: cgImg)
guard let pngData = rep.representation(using: .png, properties: [:]) else { fatalError("Failed to encode PNG") }
try pngData.write(to: URL(fileURLWithPath: outPNG))
print("Generated icon PNG: \(outPNG)")
