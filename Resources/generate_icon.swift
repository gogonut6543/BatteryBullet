#!/usr/bin/env swift
// BatteryBullet Programmatic High-DPI macOS App Icon Generator
// Aesthetic: Apple meets Teenage Engineering — anodized matte dark graphite squircle,
// machined micro-bezel, Signal Orange (#FF5500) 80% segmented bullet-cell core,
// precision lightning core, Emerald (#18C964) bypass LED, and calibration tick scale.
//
// Usage:
//   swift Resources/generate_icon.swift --output /path/to/BatteryBullet.icns [--preview-png /path/to/preview.png]

import AppKit
import CoreGraphics
import Foundation

// MARK: - CLI Parsing

struct Config {
    var outputICNS: String?
    var previewPNG: String?
    var previewSize: Int = 1024
    var iconsetDir: String?
}

func parseArgs() -> Config {
    var config = Config()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--output", "-o":
            if i + 1 < args.count {
                config.outputICNS = args[i + 1]
                i += 2
            } else {
                fputs("error: missing value for --output\n", stderr)
                exit(1)
            }
        case "--preview-png", "-p":
            if i + 1 < args.count {
                config.previewPNG = args[i + 1]
                i += 2
            } else {
                fputs("error: missing value for --preview-png\n", stderr)
                exit(1)
            }
        case "--preview-size":
            if i + 1 < args.count, let sz = Int(args[i + 1]), sz >= 16, sz <= 2048 {
                config.previewSize = sz
                i += 2
            } else {
                fputs("error: --preview-size requires an integer between 16 and 2048\n", stderr)
                exit(1)
            }
        case "--iconset-dir":
            if i + 1 < args.count {
                config.iconsetDir = args[i + 1]
                i += 2
            } else {
                fputs("error: missing value for --iconset-dir\n", stderr)
                exit(1)
            }
        case "--help", "-h":
            print("""
            Usage: swift Resources/generate_icon.swift [--output <BatteryBullet.icns>] [--preview-png <icon.png>] [--preview-size <px>] [--iconset-dir <dir>]
            """)
            exit(0)
        default:
            if config.outputICNS == nil {
                config.outputICNS = args[i]
                i += 1
            } else {
                fputs("error: unknown argument: \(args[i])\n", stderr)
                exit(1)
            }
        }
    }
    if config.outputICNS == nil && config.previewPNG == nil {
        fputs("error: specify at least --output <path.icns> or --preview-png <path.png>\n", stderr)
        exit(1)
    }
    return config
}

// MARK: - Color Helpers

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(
        colorSpace: CGColorSpaceCreateDeviceRGB(),
        components: [r / 255.0, g / 255.0, b / 255.0, a]
    )!
}

func hexColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF)
    let g = CGFloat((hex >> 8) & 0xFF)
    let b = CGFloat(hex & 0xFF)
    return rgba(r, g, b, alpha)
}

// MARK: - Geometry Helpers

/// Generates a continuous Apple-style superellipse (squircle) path inside `rect`.
/// Exponent ~4.8 closely matches macOS Sonoma/Sequoia/Tahoe Big Sur+ icon silhouette.
func makeSquirclePath(in rect: CGRect, exponent n: CGFloat = 4.8, segments: Int = 240) -> CGPath {
    let path = CGMutablePath()
    let cx = rect.midX
    let cy = rect.midY
    let rx = rect.width * 0.5
    let ry = rect.height * 0.5
    let power = 2.0 / n

    for step in 0...segments {
        let theta = (CGFloat(step) / CGFloat(segments)) * (.pi * 2.0)
        let cosT = cos(theta)
        let sinT = sin(theta)
        let x = cx + (cosT >= 0 ? 1.0 : -1.0) * pow(abs(cosT), power) * rx
        let y = cy + (sinT >= 0 ? 1.0 : -1.0) * pow(abs(sinT), power) * ry
        if step == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

func makeRoundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let clamped = min(radius, min(rect.width, rect.height) * 0.5)
    return CGPath(roundedRect: rect, cornerWidth: clamped, cornerHeight: clamped, transform: nil)
}

func drawLinearGradient(
    in ctx: CGContext,
    colors: [CGColor],
    locations: [CGFloat],
    start: CGPoint,
    end: CGPoint
) {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locations) else { return }
    ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawRadialGradient(
    in ctx: CGContext,
    colors: [CGColor],
    locations: [CGFloat],
    center: CGPoint,
    startRadius: CGFloat,
    endRadius: CGFloat
) {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locations) else { return }
    ctx.drawRadialGradient(
        grad,
        startCenter: center,
        startRadius: startRadius,
        endCenter: center,
        endRadius: endRadius,
        options: [.drawsAfterEndLocation]
    )
}

// MARK: - Icon Renderer (1024x1024 logical canvas)

func renderBatteryBulletIcon(pixelSize: Int) -> NSBitmapImageRep {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to allocate NSBitmapImageRep for size \(pixelSize)")
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create NSGraphicsContext")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    nsCtx.shouldAntialias = true
    nsCtx.imageInterpolation = .high

    let ctx = nsCtx.cgContext
    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // Clear transparent background
    ctx.clear(CGRect(x: 0, y: 0, width: 1024, height: 1024))

    let isSmall = pixelSize <= 32
    let isTiny = pixelSize <= 16

    // Apple macOS icon grid: 824x824 squircle centered in 1024x1024 canvas
    let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeSquirclePath(in: bodyRect, exponent: 4.8)

    // 1. Subtle macOS Dock drop shadow beneath the chassis
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 36, color: rgba(0, 0, 0, 0.48))
    ctx.addPath(squircle)
    ctx.setFillColor(hexColor(0x16181C))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Anodized Matte Dark Graphite Chassis
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Primary anodized metal vertical sweep (CoreGraphics Y=1024 is TOP, Y=0 is BOTTOM)
    drawLinearGradient(
        in: ctx,
        colors: [
            hexColor(0x31343B),
            hexColor(0x212328),
            hexColor(0x17181C),
            hexColor(0x111215)
        ],
        locations: [0.0, 0.34, 0.72, 1.0],
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100)
    )

    // Soft overhead studio specular sheen on top aluminum shoulder
    drawRadialGradient(
        in: ctx,
        colors: [
            rgba(255, 255, 255, 0.11),
            rgba(255, 255, 255, 0.03),
            rgba(255, 255, 255, 0.0)
        ],
        locations: [0.0, 0.48, 1.0],
        center: CGPoint(x: 512, y: 930),
        startRadius: 10,
        endRadius: 560
    )

    // Subtle warm Signal Orange bounce light near center-bottom of chassis
    drawRadialGradient(
        in: ctx,
        colors: [
            hexColor(0xFF5500, alpha: 0.13),
            hexColor(0xFF5500, alpha: 0.03),
            hexColor(0xFF5500, alpha: 0.0)
        ],
        locations: [0.0, 0.5, 1.0],
        center: CGPoint(x: 472, y: 510),
        startRadius: 30,
        endRadius: 370
    )

    // Machined recessed inner instrument face
    let deckRect = CGRect(x: 154, y: 154, width: 716, height: 716)
    let deckPath = makeSquirclePath(in: deckRect, exponent: 4.8)

    // Subtle dark recess shadow for the inner deck
    ctx.saveGState()
    ctx.addPath(deckPath)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            hexColor(0x141519),
            hexColor(0x1A1C21),
            hexColor(0x16171B)
        ],
        locations: [0.0, 0.55, 1.0],
        start: CGPoint(x: 512, y: 870),
        end: CGPoint(x: 512, y: 154)
    )

    // Precision TE micro-dot grid texture inside deck (omitted at <=32px to keep tiny icons razor clean)
    if !isSmall {
        ctx.setFillColor(rgba(255, 255, 255, 0.045))
        let spacing: CGFloat = 28.0
        var gx: CGFloat = 186.0
        while gx <= 838.0 {
            var gy: CGFloat = 186.0
            while gy <= 838.0 {
                ctx.fillEllipse(in: CGRect(x: gx - 1.4, y: gy - 1.4, width: 2.8, height: 2.8))
                gy += spacing
            }
            gx += spacing
        }
    }
    ctx.restoreGState()

    // Crisp recessed hairline border around the instrument deck
    if !isTiny {
        ctx.saveGState()
        ctx.addPath(deckPath)
        ctx.setStrokeColor(rgba(255, 255, 255, 0.075))
        ctx.setLineWidth(isSmall ? 6.0 : 2.5)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // 3. Top Header Instrument Strip (Model index dashes + Emerald Bypass LED)
    if !isSmall {
        // Upper-left TE industrial precision index bars (two crisp dashes + orange micro-dot)
        ctx.setFillColor(rgba(255, 255, 255, 0.22))
        ctx.addPath(makeRoundedRectPath(CGRect(x: 222, y: 770, width: 54, height: 10), radius: 5))
        ctx.fillPath()
        ctx.setFillColor(rgba(255, 255, 255, 0.12))
        ctx.addPath(makeRoundedRectPath(CGRect(x: 288, y: 770, width: 28, height: 10), radius: 5))
        ctx.fillPath()
        ctx.setFillColor(hexColor(0xFF5500, alpha: 0.85))
        ctx.fillEllipse(in: CGRect(x: 330, y: 769, width: 12, height: 12))
    }

    // Upper-right Emerald (#18C964) Direct Wall Bypass LED inside machined dark bezel
    let ledCenter = CGPoint(x: 758, y: 775)
    let ledRadius: CGFloat = isSmall ? 34.0 : 22.0

    // Ambient emerald LED optical glow
    drawRadialGradient(
        in: ctx,
        colors: [
            hexColor(0x18C964, alpha: 0.55),
            hexColor(0x18C964, alpha: 0.16),
            hexColor(0x18C964, alpha: 0.0)
        ],
        locations: [0.0, 0.45, 1.0],
        center: ledCenter,
        startRadius: ledRadius * 0.5,
        endRadius: ledRadius * 3.8
    )

    // Recessed milled bezel ring around LED
    ctx.setFillColor(hexColor(0x0B0C0E))
    ctx.fillEllipse(in: CGRect(
        x: ledCenter.x - ledRadius - 7,
        y: ledCenter.y - ledRadius - 7,
        width: (ledRadius + 7) * 2,
        height: (ledRadius + 7) * 2
    ))
    ctx.setStrokeColor(rgba(255, 255, 255, 0.14))
    ctx.setLineWidth(isSmall ? 4.0 : 2.2)
    ctx.strokeEllipse(in: CGRect(
        x: ledCenter.x - ledRadius - 7,
        y: ledCenter.y - ledRadius - 7,
        width: (ledRadius + 7) * 2,
        height: (ledRadius + 7) * 2
    ))

    // Illuminated Emerald LED dome (frosted industrial polycarbonate diffuser look)
    ctx.saveGState()
    let ledRect = CGRect(x: ledCenter.x - ledRadius, y: ledCenter.y - ledRadius, width: ledRadius * 2, height: ledRadius * 2)
    ctx.addEllipse(in: ledRect)
    ctx.clip()
    drawRadialGradient(
        in: ctx,
        colors: [
            hexColor(0xB8FFD5),
            hexColor(0x28E076),
            hexColor(0x14B85A),
            hexColor(0x096630)
        ],
        locations: [0.0, 0.34, 0.72, 1.0],
        center: CGPoint(x: ledCenter.x - ledRadius * 0.24, y: ledCenter.y + ledRadius * 0.26),
        startRadius: 0,
        endRadius: ledRadius * 1.48
    )
    ctx.restoreGState()

    // 4. Hero Centerpiece: Industrial Battery-Bullet Capsule
    // Centered visually slightly above true middle so calibration ruler sits cleanly underneath
    let capsuleRect = CGRect(x: 204, y: 374, width: 562, height: 292)
    let capsuleRadius: CGFloat = 68.0
    let capsulePath = makeRoundedRectPath(capsuleRect, radius: capsuleRadius)

    // Positive battery terminal / bullet nose cap on right side
    let tipRect = CGRect(x: capsuleRect.maxX - 10, y: capsuleRect.midY - 66, width: 64, height: 132)
    let tipPath = makeRoundedRectPath(tipRect, radius: 26)

    // Draw machined positive terminal cap behind main housing
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgba(0, 0, 0, 0.55))
    ctx.addPath(tipPath)
    ctx.setFillColor(hexColor(0x4B4F59))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tipPath)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            hexColor(0x858B99),
            hexColor(0x525763),
            hexColor(0x2E3138)
        ],
        locations: [0.0, 0.45, 1.0],
        start: CGPoint(x: tipRect.midX, y: tipRect.maxY),
        end: CGPoint(x: tipRect.midX, y: tipRect.minY)
    )
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tipPath)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.24))
    ctx.setLineWidth(isSmall ? 6.0 : 3.0)
    ctx.strokePath()
    ctx.restoreGState()

    // Main outer titanium/graphite bullet capsule housing shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgba(0, 0, 0, 0.65))
    ctx.addPath(capsulePath)
    ctx.setFillColor(hexColor(0x0E0F12))
    ctx.fillPath()
    ctx.restoreGState()

    // Main capsule outer shell metallic body
    ctx.saveGState()
    ctx.addPath(capsulePath)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            hexColor(0x3B3F48),
            hexColor(0x23262C),
            hexColor(0x14161A)
        ],
        locations: [0.0, 0.42, 1.0],
        start: CGPoint(x: capsuleRect.midX, y: capsuleRect.maxY),
        end: CGPoint(x: capsuleRect.midX, y: capsuleRect.minY)
    )
    ctx.restoreGState()

    // Precision milled chamber inside the capsule
    let chamberInset: CGFloat = 22.0
    let chamberRect = capsuleRect.insetBy(dx: chamberInset, dy: chamberInset)
    let chamberPath = makeRoundedRectPath(chamberRect, radius: capsuleRadius - 18)

    ctx.saveGState()
    ctx.addPath(chamberPath)
    ctx.setFillColor(hexColor(0x0A0B0E))
    ctx.fillPath()
    ctx.setStrokeColor(rgba(0, 0, 0, 0.75))
    ctx.setLineWidth(4.0)
    ctx.strokePath()
    ctx.restoreGState()

    // Outer capsule precision bevel edge highlight
    ctx.saveGState()
    ctx.addPath(capsulePath)
    ctx.setLineWidth(isSmall ? 10.0 : 4.5)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(255, 255, 255, 0.36),
            rgba(255, 255, 255, 0.10),
            rgba(0, 0, 0, 0.45)
        ],
        locations: [0.0, 0.5, 1.0],
        start: CGPoint(x: capsuleRect.midX, y: capsuleRect.maxY),
        end: CGPoint(x: capsuleRect.midX, y: capsuleRect.minY)
    )
    ctx.restoreGState()

    // 5. Segmented Precision Charge Cells (5 bars: 4 Signal Orange = 80% Charge Cap, 1 Dark Capped Cell)
    let barCount = 5
    let activeBars = 4
    let innerPadX: CGFloat = 20.0
    let innerPadY: CGFloat = 22.0
    let barGap: CGFloat = isSmall ? 16.0 : 14.0
    let totalBarsWidth = chamberRect.width - (innerPadX * 2) - (barGap * CGFloat(barCount - 1))
    let barWidth = totalBarsWidth / CGFloat(barCount)
    let barHeight = chamberRect.height - (innerPadY * 2)
    let barY = chamberRect.minY + innerPadY

    for idx in 0..<barCount {
        let bx = chamberRect.minX + innerPadX + CGFloat(idx) * (barWidth + barGap)
        let barRect = CGRect(x: bx, y: barY, width: barWidth, height: barHeight)
        let barRadius: CGFloat = (idx == 0 || idx == barCount - 1) ? 26.0 : 14.0
        let barPath = makeRoundedRectPath(barRect, radius: barRadius)

        if idx < activeBars {
            // Subtle warm Signal Orange under-glow inside chamber
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 20, color: hexColor(0xFF5500, alpha: 0.45))
            ctx.addPath(barPath)
            ctx.setFillColor(hexColor(0xFF5500))
            ctx.fillPath()
            ctx.restoreGState()

            // Crisp Teenage Engineering Signal Orange luminance gradient
            ctx.saveGState()
            ctx.addPath(barPath)
            ctx.clip()
            drawLinearGradient(
                in: ctx,
                colors: [
                    hexColor(0xFF7A2E), // vibrant highlight crest
                    hexColor(0xFF5500), // pure Signal Orange
                    hexColor(0xD93E00)  // rich anodized bottom depth
                ],
                locations: [0.0, 0.42, 1.0],
                start: CGPoint(x: barRect.midX, y: barRect.maxY),
                end: CGPoint(x: barRect.midX, y: barRect.minY)
            )
            // Smooth top optical specular sheen inside each illuminated bar
            drawLinearGradient(
                in: ctx,
                colors: [
                    rgba(255, 255, 255, 0.28),
                    rgba(255, 255, 255, 0.06),
                    rgba(255, 255, 255, 0.0)
                ],
                locations: [0.0, 0.45, 1.0],
                start: CGPoint(x: barRect.midX, y: barRect.maxY),
                end: CGPoint(x: barRect.midX, y: barRect.maxY - 26)
            )
            ctx.restoreGState()
        } else {
            // 5th bar: precision-capped reserve cell (80% -> 100% headroom)
            ctx.saveGState()
            ctx.addPath(barPath)
            ctx.clip()
            drawLinearGradient(
                in: ctx,
                colors: [
                    hexColor(0x282B33),
                    hexColor(0x1C1E24),
                    hexColor(0x15171C)
                ],
                locations: [0.0, 0.5, 1.0],
                start: CGPoint(x: barRect.midX, y: barRect.maxY),
                end: CGPoint(x: barRect.midX, y: barRect.minY)
            )
            // Subtle diagonal reserve hatch stripes on the capped 80-100% cell (skipped at small sizes)
            if !isSmall {
                ctx.setStrokeColor(rgba(255, 255, 255, 0.08))
                ctx.setLineWidth(5.0)
                var offset: CGFloat = -barHeight
                while offset < barWidth + barHeight {
                    ctx.move(to: CGPoint(x: barRect.minX + offset, y: barRect.minY))
                    ctx.addLine(to: CGPoint(x: barRect.minX + offset + barHeight * 0.65, y: barRect.maxY))
                    offset += 24.0
                }
                ctx.strokePath()
            }
            ctx.restoreGState()

            // Crisp dim hairline around the capped cell
            ctx.saveGState()
            ctx.addPath(barPath)
            ctx.setStrokeColor(rgba(255, 255, 255, 0.14))
            ctx.setLineWidth(isSmall ? 5.0 : 2.5)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    // Precision 80% Limit Reticle Line separating bar 4 (active) and bar 5 (capped)
    let limitLineX = chamberRect.minX + innerPadX + CGFloat(activeBars) * barWidth + CGFloat(activeBars - 1) * barGap + barGap * 0.5
    if !isTiny {
        ctx.saveGState()
        ctx.setFillColor(rgba(255, 255, 255, 0.92))
        ctx.addPath(makeRoundedRectPath(
            CGRect(x: limitLineX - 3.5, y: capsuleRect.minY - 12, width: 7, height: 28),
            radius: 3.5
        ))
        ctx.fillPath()
        ctx.addPath(makeRoundedRectPath(
            CGRect(x: limitLineX - 3.5, y: capsuleRect.maxY - 16, width: 7, height: 28),
            radius: 3.5
        ))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 6. Precision Lightning / Power Core Emblem centered over the illuminated Signal Orange core
    // Positioned at the optical center of the 4 active orange bars for rock-solid visual balance
    let activeSpanCenterX = chamberRect.minX + innerPadX + (CGFloat(activeBars) * barWidth + CGFloat(activeBars - 1) * barGap) * 0.5
    let boltCenter = CGPoint(x: activeSpanCenterX, y: capsuleRect.midY)

    // Geometric precision lightning bolt (high-contrast industrial silhouette)
    let bolt = CGMutablePath()
    let bw: CGFloat = 112.0
    let bh: CGFloat = 178.0
    bolt.move(to: CGPoint(x: boltCenter.x + bw * 0.14, y: boltCenter.y + bh * 0.50))  // top tip
    bolt.addLine(to: CGPoint(x: boltCenter.x - bw * 0.44, y: boltCenter.y - bh * 0.04)) // mid-left outer
    bolt.addLine(to: CGPoint(x: boltCenter.x - bw * 0.02, y: boltCenter.y - bh * 0.04)) // mid-left inner
    bolt.addLine(to: CGPoint(x: boltCenter.x - bw * 0.16, y: boltCenter.y - bh * 0.50)) // bottom tip
    bolt.addLine(to: CGPoint(x: boltCenter.x + bw * 0.44, y: boltCenter.y + bh * 0.06)) // mid-right outer
    bolt.addLine(to: CGPoint(x: boltCenter.x + bw * 0.02, y: boltCenter.y + bh * 0.06)) // mid-right inner
    bolt.closeSubpath()

    // Dark graphite knockout halo around the lightning bolt so it pops razor-sharp over Signal Orange
    ctx.saveGState()
    ctx.addPath(bolt)
    ctx.setStrokeColor(hexColor(0x0E0F12, alpha: 0.94))
    ctx.setLineWidth(isSmall ? 32.0 : 20.0)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp warm-white metallic bolt fill
    ctx.saveGState()
    ctx.addPath(bolt)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            hexColor(0xFFFFFF),
            hexColor(0xF5F6F9),
            hexColor(0xDCE0E8)
        ],
        locations: [0.0, 0.55, 1.0],
        start: CGPoint(x: boltCenter.x, y: boltCenter.y + bh * 0.5),
        end: CGPoint(x: boltCenter.x, y: boltCenter.y - bh * 0.5)
    )
    ctx.restoreGState()

    // 7. Bottom Hardware Calibration Tick Scale — aligned to exact cell bar span so 80% tick
    //    matches the white 80% hardware charge-cap reticle pixel-for-pixel!
    if !isSmall {
        let scaleLeft: CGFloat = chamberRect.minX + innerPadX
        let scaleRight: CGFloat = chamberRect.maxX - innerPadX
        let tickBaseY: CGFloat = 236.0
        let totalTicks = 20 // 0% to 100% in 5% increments (index 16 = 80%)

        for t in 0...totalTicks {
            let frac = CGFloat(t) / CGFloat(totalTicks)
            let tx = (t == 16) ? limitLineX : (scaleLeft + frac * (scaleRight - scaleLeft))
            let isMajor = (t % 4 == 0) // 0%, 20%, 40%, 60%, 80%, 100%
            let isLimitTick = (t == 16) // 80% hardware cap

            let tickHeight: CGFloat = isLimitTick ? 42.0 : (isMajor ? 32.0 : 18.0)
            let tickWidth: CGFloat = isLimitTick ? 8.0 : (isMajor ? 5.0 : 3.2)

            if isLimitTick {
                ctx.setFillColor(hexColor(0xFF5500))
                // Small crisp precision triangle pointer right above the 80% calibration mark
                let ptr = CGMutablePath()
                ptr.move(to: CGPoint(x: tx, y: tickBaseY + tickHeight + 10))
                ptr.addLine(to: CGPoint(x: tx - 11, y: tickBaseY + tickHeight + 25))
                ptr.addLine(to: CGPoint(x: tx + 11, y: tickBaseY + tickHeight + 25))
                ptr.closeSubpath()
                ctx.addPath(ptr)
                ctx.fillPath()
            } else if isMajor {
                ctx.setFillColor(rgba(255, 255, 255, t <= 16 ? 0.44 : 0.18))
            } else {
                ctx.setFillColor(rgba(255, 255, 255, t <= 16 ? 0.21 : 0.09))
            }

            ctx.addPath(makeRoundedRectPath(
                CGRect(x: tx - tickWidth * 0.5, y: tickBaseY, width: tickWidth, height: tickHeight),
                radius: tickWidth * 0.5
            ))
            ctx.fillPath()
        }
    }

    // 8. Outer Precision Micro-Bezel Highlight & Chamfer (machined anodized edge)
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.setLineWidth(isSmall ? 18.0 : 7.0)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(255, 255, 255, 0.34),
            rgba(255, 255, 255, 0.10),
            rgba(255, 255, 255, 0.03),
            rgba(0, 0, 0, 0.45)
        ],
        locations: [0.0, 0.28, 0.72, 1.0],
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100)
    )
    ctx.restoreGState()

    ctx.restoreGState() // end squircle clip

    // Crisp outer dark rim for definition on both Light and Dark macOS wallpapers
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(0, 0, 0, 0.55))
    ctx.setLineWidth(isSmall ? 8.0 : 2.5)
    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "BatteryBulletIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

// MARK: - Main Execution

let config = parseArgs()
let fm = FileManager.default

// Standard macOS AppIcon.iconset entries
let iconEntries: [(filename: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

// Cache rendered bitmaps by pixel size so duplicate sizes (32, 256, 512) only render once
var renderedBySize: [Int: NSBitmapImageRep] = [:]

func bitmap(for size: Int) -> NSBitmapImageRep {
    if let cached = renderedBySize[size] { return cached }
    let rep = renderBatteryBulletIcon(pixelSize: size)
    renderedBySize[size] = rep
    return rep
}

do {
    if let previewPath = config.previewPNG {
        let previewURL = URL(fileURLWithPath: previewPath)
        try writePNG(bitmap(for: config.previewSize), to: previewURL)
        print("Wrote \(config.previewSize)x\(config.previewSize) preview PNG: \(previewURL.path)")
    }

    if let outputICNS = config.outputICNS {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("BatteryBulletIcon-\(UUID().uuidString)", isDirectory: true)
        let iconsetURL: URL
        let shouldCleanTemp: Bool

        if let customDir = config.iconsetDir {
            iconsetURL = URL(fileURLWithPath: customDir, isDirectory: true)
            shouldCleanTemp = false
        } else {
            iconsetURL = tempRoot.appendingPathComponent("BatteryBullet.iconset", isDirectory: true)
            shouldCleanTemp = true
        }

        defer {
            if shouldCleanTemp {
                try? fm.removeItem(at: tempRoot)
            }
        }

        try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

        for entry in iconEntries {
            let pngURL = iconsetURL.appendingPathComponent(entry.filename)
            try writePNG(bitmap(for: entry.pixels), to: pngURL)
        }

        let icnsURL = URL(fileURLWithPath: outputICNS)
        try fm.createDirectory(at: icnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        proc.arguments = ["-c", "icns", iconsetURL.path, "-o", icnsURL.path]

        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        try proc.run()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8) ?? "unknown iconutil error"
            fputs("error: iconutil failed (exit \(proc.terminationStatus)): \(errText)\n", stderr)
            exit(1)
        }

        print("Generated macOS icon bundle: \(icnsURL.path)")
    }
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
