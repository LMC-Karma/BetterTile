// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Accelerate
import CoreGraphics

/// The soft shapes behind setup progress are an illustration. A live glass
/// effect would sample a new window during every Space transition. Draw the
/// same small texture once, without reading any display or window contents.
enum SetupBackdrop {
    static let image: CGImage? = {
        let width = 384, height = 208
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        func color(_ value: Int, opacity: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: opacity)
        }
        func shape(_ rgb: Int, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, radius: CGFloat = 0) {
            context.setFillColor(color(rgb))
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                                   cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        func glow(_ rgb: Int, x: CGFloat, y: CGFloat, radius: CGFloat) {
            let center = CGPoint(x: x, y: y)
            let colors = [color(rgb), color(rgb, opacity: 0)] as CFArray
            guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: nil) else { return }
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: radius, options: [])
        }

        // A cool blue wallpaper with a soft fold behind the windows.
        shape(0x0a214c, x: 0, y: 0, w: 384, h: 208)
        glow(0x0e53a0, x: 14, y: 0, radius: 183)
        glow(0x56477e, x: 369, y: 14, radius: 169)
        glow(0x152470, x: 380, y: 181, radius: 144)
        glow(0x0b569a, x: 0, y: 142, radius: 122)
        context.setFillColor(color(0x073672))
        context.move(to: CGPoint(x: 0, y: 158))
        context.addCurve(to: CGPoint(x: 384, y: 77), control1: CGPoint(x: 208, y: 178),
                         control2: CGPoint(x: 187, y: 252))
        context.addLine(to: CGPoint(x: 384, y: 136))
        context.addCurve(to: CGPoint(x: 0, y: 177), control1: CGPoint(x: 169, y: 259),
                         control2: CGPoint(x: 171, y: 164))
        context.fillPath()
        glow(0x236b8d, x: 3, y: 82, radius: 37)
        glow(0x547b96, x: 379, y: 37, radius: 44)

        // Two panes, a selection, and the suggestion of a Dock. No text.
        shape(0x101727, x: 13, y: 19, w: 153, h: 140, radius: 7)
        shape(0x171f30, x: 15, y: 20, w: 149, h: 10, radius: 5)
        shape(0x333849, x: 25, y: 51, w: 56, h: 5, radius: 2)
        for y in [70, 79, 89, 107, 126] {
            shape(0x222839, x: 24, y: CGFloat(y), w: y == 89 ? 41 : 32, h: 2)
        }
        shape(0x141a2c, x: 176, y: 29, w: 176, h: 140, radius: 7)
        shape(0x1a2031, x: 177, y: 30, w: 51, h: 137, radius: 5)
        shape(0x152d59, x: 185, y: 54, w: 36, h: 6, radius: 2)
        shape(0x113578, x: 231, y: 45, w: 120, h: 22)
        for (i, tint) in [0x2b386c, 0x153444, 0x442f3a, 0x2a3550].enumerated() {
            let y = CGFloat(i * 24 + 50)
            shape(tint, x: 234, y: y, w: 10, h: 10, radius: 5)
            shape(i == 0 ? 0x284678 : 0x232a3c, x: 248, y: y + 1, w: 27, h: 3)
        }
        shape(0x1a243a, x: 136, y: 189, w: 112, h: 14, radius: 5)
        for (i, tint) in [0x445879, 0x1f4974, 0x174067, 0x47625b, 0x716a66, 0x272848, 0x56586e, 0x142138, 0x254579].enumerated() {
            shape(tint, x: 139 + CGFloat(i * 12), y: 191, w: 9, h: 9, radius: 3)
        }

        // Three short box passes approximate a gaussian at this resolution.
        let row = context.bytesPerRow
        var source = vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: row)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: row * height, alignment: 64)
        defer { scratch.deallocate() }
        var target = vImage_Buffer(data: scratch, height: source.height, width: source.width, rowBytes: row)
        for size: UInt32 in [5, 5, 7] {
            guard vImageBoxConvolve_ARGB8888(&source, &target, nil, 0, 0, size, size, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError
            else { return nil }
            swap(&source, &target)
        }
        data.copyMemory(from: scratch, byteCount: row * height)
        return context.makeImage()
    }()
}
