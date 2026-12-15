#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - CLI

struct CLIOptions {
    let resourcesDir: URL
    let previewPath: URL?
}

func parseArgs() -> CLIOptions {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let first = args.first, !first.hasPrefix("-") else {
        fputs("Usage: swift scripts/generate-icon.swift <resources_dir> [--preview <preview_png>]\n", stderr)
        exit(1)
    }
    var preview: URL?
    var i = 1
    while i < args.count {
        if args[i] == "--preview", i + 1 < args.count {
            preview = URL(fileURLWithPath: args[i + 1])
            i += 2
        } else {
            fputs("Unknown argument: \(args[i])\n", stderr)
            exit(1)
        }
    }
    return CLIOptions(resourcesDir: URL(fileURLWithPath: first), previewPath: preview)
}

// MARK: - Vector & Math Helpers

let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

struct Vec2 {
    var x: Float
    var y: Float
}

struct Vec3 {
    var x: Float
    var y: Float
    var z: Float

    @inline(__always)
    func normalized() -> Vec3 {
        let len = sqrtf(x * x + y * y + z * z)
        guard len > 1e-6 else { return Vec3(x: 0, y: 0, z: 1) }
        return Vec3(x: x / len, y: y / len, z: z / len)
    }

    @inline(__always)
    func dot(_ o: Vec3) -> Float { x * o.x + y * o.y + z * o.z }
}

@inline(__always)
func clampf(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
    min(hi, max(lo, v))
}

@inline(__always)
func lerpf(_ a: Float, _ b: Float, _ t: Float) -> Float {
    a + (b - a) * t
}

@inline(__always)
func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clampf((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}

@inline(__always)
func smin(_ a: Float, _ b: Float, _ k: Float) -> Float {
    let h = max(k - abs(a - b), 0) / k
    return min(a, b) - h * h * k * 0.25
}

// MARK: - SDF Primitives (1024-space coordinates)

/// Signed distance to rounded rectangle centered at `center` with half-size `half` and per-corner radii (tl, tr, br, bl).
@inline(__always)
func sdRoundedBox(
    px: Float,
    py: Float,
    cx: Float,
    cy: Float,
    hx: Float,
    hy: Float,
    rTL: Float,
    rTR: Float,
    rBR: Float,
    rBL: Float
) -> Float {
    let dx = px - cx
    let dy = py - cy
    let r: Float
    if dx >= 0 {
        r = (dy >= 0) ? rBR : rTR
    } else {
        r = (dy >= 0) ? rBL : rTL
    }
    let qx = abs(dx) - hx + r
    let qy = abs(dy) - hy + r
    return min(max(qx, qy), 0) + hypotf(max(qx, 0), max(qy, 0)) - r
}

@inline(__always)
func sdCircle(px: Float, py: Float, cx: Float, cy: Float, r: Float) -> Float {
    hypotf(px - cx, py - cy) - r
}

@inline(__always)
func sdSegment(px: Float, py: Float, ax: Float, ay: Float, bx: Float, by: Float) -> Float {
    let pax = px - ax, pay = py - ay
    let bax = bx - ax, bay = by - ay
    let denom = bax * bax + bay * bay
    let h = denom > 1e-6 ? clampf((pax * bax + pay * bay) / denom, 0, 1) : 0
    return hypotf(pax - bax * h, pay - bay * h)
}

/// Smooth macOS folder silhouette (top-left tab seamlessly blended into main folder body).
@inline(__always)
func sdFolder(_ x: Float, _ y: Float) -> Float {
    // Main folder body: x [204..820], y [310..746]
    let body = sdRoundedBox(
        px: x, py: y,
        cx: 512, cy: 528,
        hx: 308, hy: 218,
        rTL: 44, rTR: 44, rBR: 48, rBL: 48
    )
    // Top-left tab: x [204..456], y [256..374]
    let tab = sdRoundedBox(
        px: x, py: y,
        cx: 330, cy: 315,
        hx: 126, hy: 59,
        rTL: 36, rTR: 36, rBR: 20, rBL: 20
    )
    return smin(body, tab, 28)
}

@inline(__always)
func sdLeftPane(_ x: Float, _ y: Float) -> Float {
    // x [204..500], y [356..746] -> center (352, 551), half (148, 195)
    sdRoundedBox(
        px: x, py: y,
        cx: 352, cy: 551,
        hx: 148, hy: 195,
        rTL: 44, rTR: 22, rBR: 22, rBL: 48
    )
}

@inline(__always)
func sdRightPane(_ x: Float, _ y: Float) -> Float {
    // x [524..820], y [356..746] -> center (672, 551), half (148, 195)
    sdRoundedBox(
        px: x, py: y,
        cx: 672, cy: 551,
        hx: 148, hy: 195,
        rTL: 22, rTR: 44, rBR: 48, rBL: 22
    )
}

@inline(__always)
func sdGotoLens(_ x: Float, _ y: Float) -> Float {
    sdCircle(px: x, py: y, cx: 512, cy: 551, r: 98)
}

@inline(__always)
func sdArrow(_ x: Float, _ y: Float) -> Float {
    // Forward arrow centered at (512, 551), stroke half-thickness 8.5px
    let s1 = sdSegment(px: x, py: y, ax: 472, ay: 551, bx: 544, by: 551)
    let s2 = sdSegment(px: x, py: y, ax: 518, ay: 517, bx: 552, by: 551)
    let s3 = sdSegment(px: x, py: y, ax: 518, ay: 585, bx: 552, by: 551)
    return min(s1, min(s2, s3)) - 8.5
}

// MARK: - Straight Display-P3 Float RGBA Buffer (Top-Down)

final class FloatImage: @unchecked Sendable {
    let width: Int
    let height: Int
    var data: [Float]  // RGBA straight (unpremultiplied) [0..1+]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        self.data = [Float](repeating: 0, count: width * height * 4)
    }

    init(copying other: FloatImage) {
        self.width = other.width
        self.height = other.height
        self.data = other.data
    }

    @inline(__always)
    func sample(_ x: Float, _ y: Float) -> (Float, Float, Float, Float) {
        let fx = clampf(x, 0, Float(width - 1))
        let fy = clampf(y, 0, Float(height - 1))
        let x0 = Int(fx)
        let y0 = Int(fy)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let tx = fx - Float(x0)
        let ty = fy - Float(y0)

        let i00 = (y0 * width + x0) * 4
        let i10 = (y0 * width + x1) * 4
        let i01 = (y1 * width + x0) * 4
        let i11 = (y1 * width + x1) * 4

        let w00 = (1 - tx) * (1 - ty)
        let w10 = tx * (1 - ty)
        let w01 = (1 - tx) * ty
        let w11 = tx * ty

        let r = data[i00] * w00 + data[i10] * w10 + data[i01] * w01 + data[i11] * w11
        let g = data[i00 + 1] * w00 + data[i10 + 1] * w10 + data[i01 + 1] * w01 + data[i11 + 1] * w11
        let b = data[i00 + 2] * w00 + data[i10 + 2] * w10 + data[i01 + 2] * w01 + data[i11 + 2] * w11
        let a = data[i00 + 3] * w00 + data[i10 + 3] * w10 + data[i01 + 3] * w01 + data[i11 + 3] * w11
        return (r, g, b, a)
    }

    /// Fast parallel separable Gaussian blur in straight RGBA space.
    func blurred(sigma: Float) -> FloatImage {
        let radius = max(1, Int(ceilf(sigma * 2.5)))
        var kernel = [Float](repeating: 0, count: radius * 2 + 1)
        var sum: Float = 0
        let inv2s2 = 1.0 / (2.0 * sigma * sigma)
        for k in -radius...radius {
            let w = expf(-Float(k * k) * inv2s2)
            kernel[k + radius] = w
            sum += w
        }
        for i in 0..<kernel.count { kernel[i] /= sum }

        let temp = FloatImage(width: width, height: height)
        let w = width
        let h = height
        let src = self.data

        // Horizontal pass
        temp.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let row = y * w
                for x in 0..<w {
                    var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
                    for k in -radius...radius {
                        let sx = min(max(x + k, 0), w - 1)
                        let idx = (row + sx) * 4
                        let kw = kernel[k + radius]
                        r += src[idx] * kw
                        g += src[idx + 1] * kw
                        b += src[idx + 2] * kw
                        a += src[idx + 3] * kw
                    }
                    let o = (row + x) * 4
                    dst[o] = r
                    dst[o + 1] = g
                    dst[o + 2] = b
                    dst[o + 3] = a
                }
            }
        }

        // Vertical pass
        let out = FloatImage(width: width, height: height)
        let mid = temp.data
        out.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
                    for k in -radius...radius {
                        let sy = min(max(y + k, 0), h - 1)
                        let idx = (sy * w + x) * 4
                        let kw = kernel[k + radius]
                        r += mid[idx] * kw
                        g += mid[idx + 1] * kw
                        b += mid[idx + 2] * kw
                        a += mid[idx + 3] * kw
                    }
                    let o = (y * w + x) * 4
                    dst[o] = r
                    dst[o + 1] = g
                    dst[o + 2] = b
                    dst[o + 3] = a
                }
            }
        }
        return out
    }

    func toCGImage() -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let p = i * 4
            let a = clampf(data[p + 3], 0, 1)
            let r = clampf(data[p], 0, 1) * a
            let g = clampf(data[p + 1], 0, 1) * a
            let b = clampf(data[p + 2], 0, 1) * a
            bytes[p] = UInt8(r * 255.0 + 0.5)
            bytes[p + 1] = UInt8(g * 255.0 + 0.5)
            bytes[p + 2] = UInt8(b * 255.0 + 0.5)
            bytes[p + 3] = UInt8(a * 255.0 + 0.5)
        }
        let cfData = Data(bytes) as CFData
        let provider = CGDataProvider(data: cfData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: p3,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }
}

// MARK: - Liquid Glass Material Parameters & Compositor

struct GlassStyle {
    var bevelWidth: Float
    var bevelSlope: Float
    var refractStrength: Float
    var dispersion: Float
    var frostMix: Float
    var blurSigma: Float
    var tint: (Float, Float, Float)
    var tintAlpha: Float
    var rimStrength: Float
    var specStrength: Float
    var bounceStrength: Float
    var edgeDarken: Float
    var shadowOffsetY: Float
    var shadowBlur: Float
    var shadowAlpha: Float
    var causticBoost: Float
    var sphericalDome: Bool = false
    var domeCenter: Vec2 = Vec2(x: 512, y: 551)
    var domeRadius: Float = 98
}

let keyLight = Vec3(x: -0.22, y: -0.84, z: 0.49).normalized()
let bounceLight = Vec3(x: 0.34, y: 0.78, z: 0.52).normalized()
let viewDir = Vec3(x: 0, y: 0, z: 1)
let halfKey = Vec3(x: keyLight.x + viewDir.x, y: keyLight.y + viewDir.y, z: keyLight.z + viewDir.z).normalized()
let halfBounce = Vec3(x: bounceLight.x + viewDir.x, y: bounceLight.y + viewDir.y, z: bounceLight.z + viewDir.z).normalized()

/// Composites a true refractive 3D SDF Liquid Glass layer onto `canvas`.
/// When `layerOnly` is true, renders only the standalone transparent glass layer (for `.icon` bundle assets).
func compositeGlassLayer(
    onto canvas: FloatImage,
    style: GlassStyle,
    layerOnly: Bool = false,
    sdf: @Sendable (Float, Float) -> Float
) {
    let w = canvas.width
    let h = canvas.height
    let backdrop = FloatImage(copying: canvas)
    let frosted = style.blurSigma > 0.5 ? backdrop.blurred(sigma: style.blurSigma) : backdrop

    canvas.data.withUnsafeMutableBufferPointer { dstBuf in
        guard let dst = dstBuf.baseAddress else { return }
        DispatchQueue.concurrentPerform(iterations: h) { py in
            let y = Float(py) + 0.5
            for px in 0..<w {
                let x = Float(px) + 0.5
                let d = sdf(x, y)
                let idx = (py * w + px) * 4

                // 1. Exterior translucent shadow + caustic glow onto underlying backdrop
                if !layerOnly && d > -1.0 {
                    let ds = sdf(x, y - style.shadowOffsetY)
                    if ds < style.shadowBlur * 1.4 {
                        let sh = 1.0 - smoothstep(-style.shadowBlur * 0.25, style.shadowBlur, ds)
                        let shadowFade = sh * style.shadowAlpha * smoothstep(-1.0, 1.5, d)
                        // Deep sapphire-tinted translucent shadow (never dull grey-black)
                        let r0 = dst[idx], g0 = dst[idx + 1], b0 = dst[idx + 2]
                        dst[idx] = r0 * (1 - shadowFade * 0.88) + 0.02 * shadowFade
                        dst[idx + 1] = g0 * (1 - shadowFade * 0.78) + 0.08 * shadowFade
                        dst[idx + 2] = b0 * (1 - shadowFade * 0.52) + 0.24 * shadowFade
                    }
                    // Subtle concentrated caustic light rim just below the glass bottom edge
                    let dc = sdf(x, y - style.shadowOffsetY * 0.55)
                    if dc > 0 && dc < style.shadowBlur * 0.9 && style.causticBoost > 0 {
                        let caustic = (1.0 - smoothstep(0, style.shadowBlur * 0.9, dc)) * style.causticBoost * smoothstep(-1.0, 2.0, d)
                        dst[idx] = min(1, dst[idx] + 0.22 * caustic)
                        dst[idx + 1] = min(1, dst[idx + 1] + 0.58 * caustic)
                        dst[idx + 2] = min(1, dst[idx + 2] + 0.88 * caustic)
                    }
                }

                // 2. Inside glass silhouette (smooth anti-aliased boundary)
                let cov = smoothstep(0.85, -0.85, d)
                if cov <= 0.0005 { continue }

                // Surface normal from SDF gradient or spherical dome
                let eps: Float = 0.75
                let gx = (sdf(x + eps, y) - sdf(x - eps, y)) / (2 * eps)
                let gy = (sdf(x, y + eps) - sdf(x, y - eps)) / (2 * eps)
                let glen = hypotf(gx, gy)
                let nx2 = glen > 1e-5 ? gx / glen : 0
                let ny2 = glen > 1e-5 ? gy / glen : 0

                let normal: Vec3
                let edgeT: Float
                if style.sphericalDome {
                    let dx = (x - style.domeCenter.x) / style.domeRadius
                    let dy = (y - style.domeCenter.y) / style.domeRadius
                    let r2 = min(0.97, dx * dx + dy * dy)
                    let nz = sqrtf(max(0.03, 1.0 - r2))
                    // Strongly curved dome profile for real lens magnification
                    normal = Vec3(x: dx * 1.15, y: dy * 1.15, z: nz).normalized()
                    edgeT = clampf(-d / style.domeRadius, 0, 1)
                } else {
                    edgeT = clampf(-d / style.bevelWidth, 0, 1)
                    // Quarter-circle glass bevel profile: steepest near edge, smoothly flat in center
                    let slope = powf(1.0 - edgeT, 1.35) * style.bevelSlope
                    normal = Vec3(x: nx2 * slope, y: ny2 * slope, z: 1.0).normalized()
                }

                // 3. Snell's Law Refraction + Chromatic Dispersion
                // Refract outward/inward based on surface normal XY
                let refractFactor =
                    style.sphericalDome
                    ? style.refractStrength
                    : style.refractStrength * (0.20 + 0.80 * powf(1.0 - edgeT, 0.7))
                let offX = -normal.x * refractFactor
                let offY = -normal.y * refractFactor

                let disp = style.dispersion
                let (rSharp, _, _, _) = backdrop.sample(x + offX * (1.0 - disp), y + offY * (1.0 - disp))
                let (_, gSharp, _, _) = backdrop.sample(x + offX, y + offY)
                let (_, _, bSharp, _) = backdrop.sample(x + offX * (1.0 + disp), y + offY * (1.0 + disp))

                let (rBlur, _, _, _) = frosted.sample(x + offX * (1.0 - disp * 0.5), y + offY * (1.0 - disp * 0.5))
                let (_, gBlur, _, _) = frosted.sample(x + offX, y + offY)
                let (_, _, bBlur, _) = frosted.sample(x + offX * (1.0 + disp * 0.5), y + offY * (1.0 + disp * 0.5))

                // Near the curved bevel rim, crisp refraction dominates (visible bending!); center uses mild frost
                let localFrost =
                    style.sphericalDome
                    ? style.frostMix
                    : style.frostMix * smoothstep(0.05, 0.85, edgeT)

                var glassR = lerpf(rSharp, rBlur, localFrost)
                var glassG = lerpf(gSharp, gBlur, localFrost)
                var glassB = lerpf(bSharp, bBlur, localFrost)

                // Subtle internal refraction darkening ring just inside the physical glass wall (key realism cue!)
                let wallBand = expf(-powf((edgeT - 0.14) / 0.11, 2.0)) * style.edgeDarken
                glassR *= (1.0 - wallBand)
                glassG *= (1.0 - wallBand * 0.88)
                glassB *= (1.0 - wallBand * 0.72)

                // Subtle crystal tint (very transparent!)
                glassR = lerpf(glassR, style.tint.0, style.tintAlpha)
                glassG = lerpf(glassG, style.tint.1, style.tintAlpha)
                glassB = lerpf(glassB, style.tint.2, style.tintAlpha)

                // 4. Fresnel & Dual Overhead/Bounce Specular Lighting
                let ndotv = clampf(normal.z, 0, 1)
                let fresnel = 0.04 + 0.96 * powf(1.0 - ndotv, 2.8)

                let specKey = powf(max(0, normal.dot(halfKey)), 38.0) * style.specStrength
                let sheenKey = powf(max(0, normal.dot(halfKey)), 5.5) * (style.specStrength * 0.16)
                let specBounce = powf(max(0, normal.dot(halfBounce)), 24.0) * style.bounceStrength

                // Razor-sharp outer glass edge highlight modulated by top-left key light + opposite bounce
                let edgeGlow = powf(1.0 - edgeT, 6.2)
                let dirLightFactor = clampf(0.40 + 0.72 * (-ny2 * 0.80 - nx2 * 0.28), 0.12, 1.18)
                let oppositeBounceFactor = clampf(0.18 + 0.65 * (ny2 * 0.74 + nx2 * 0.34), 0.0, 0.85)

                let rimWhite = edgeGlow * dirLightFactor * style.rimStrength
                let rimAqua = edgeGlow * oppositeBounceFactor * (style.rimStrength * 0.55)

                let lightAddR = specKey + sheenKey + specBounce * 0.65 + rimWhite + rimAqua * 0.45 + fresnel * 0.12
                let lightAddG = specKey + sheenKey + specBounce * 0.90 + rimWhite + rimAqua * 0.88 + fresnel * 0.18
                let lightAddB = specKey + sheenKey + specBounce * 1.00 + rimWhite + rimAqua * 1.00 + fresnel * 0.24

                if layerOnly {
                    let alpha = clampf(style.tintAlpha + fresnel * 0.35 + rimWhite * 0.85 + specKey * 0.75, 0, 0.95) * cov
                    dst[idx] = clampf(style.tint.0 + lightAddR * 0.9, 0, 1)
                    dst[idx + 1] = clampf(style.tint.1 + lightAddG * 0.9, 0, 1)
                    dst[idx + 2] = clampf(style.tint.2 + lightAddB * 0.9, 0, 1)
                    dst[idx + 3] = alpha
                } else {
                    let finalR = clampf(glassR + lightAddR, 0, 1)
                    let finalG = clampf(glassG + lightAddG, 0, 1)
                    let finalB = clampf(glassB + lightAddB, 0, 1)

                    dst[idx] = lerpf(dst[idx], finalR, cov)
                    dst[idx + 1] = lerpf(dst[idx + 1], finalG, cov)
                    dst[idx + 2] = lerpf(dst[idx + 2], finalB, cov)
                    dst[idx + 3] = max(dst[idx + 3], cov)
                }
            }
        }
    }
}

// MARK: - Master Icon Renderer

func makeSquircleCGPath(rect: CGRect) -> CGPath {
    RoundedRectangle(cornerRadius: rect.width * 0.225, style: .continuous)
        .path(in: rect)
        .cgPath
}

func renderLayer0LightField(width: Int, height: Int) -> FloatImage {
    let img = FloatImage(width: width, height: height)
    img.data.withUnsafeMutableBufferPointer { buf in
        guard let ptr = buf.baseAddress else { return }
        DispatchQueue.concurrentPerform(iterations: height) { py in
            let y = Float(py) + 0.5
            let ny = clampf((y - 100) / 824.0, 0, 1)
            for px in 0..<width {
                let x = Float(px) + 0.5
                let nx = clampf((x - 100) / 824.0, 0, 1)
                let diag = clampf(nx * 0.55 + ny * 0.45, 0, 1)

                // Vibrant macOS 27 deep cobalt -> royal azure -> ocean cyan (kept well below 1.0 so white glass glints sparkle!)
                var r = lerpf(0.05, 0.04, diag)
                var g = lerpf(0.17, 0.45, diag)
                var b = lerpf(0.66, 0.86, diag)

                // Top-left iris-violet prism aura
                let dViolet = hypotf(nx - 0.16, ny - 0.16)
                let wViolet = expf(-dViolet * dViolet * 4.8) * 0.66
                r = lerpf(r, 0.40, wViolet)
                g = lerpf(g, 0.18, wViolet)
                b = lerpf(b, 0.90, wViolet)

                // Diagonal luminous glacier-aqua light ribbon sweeping behind the dual glass panes
                let ribDist = fabsf((nx - 0.50) * 0.64 - (ny - 0.54) * 0.77)
                let ribbon = expf(-ribDist * ribDist * 22.0) * 0.52
                r = lerpf(r, 0.14, ribbon)
                g = lerpf(g, 0.70, ribbon)
                b = lerpf(b, 0.92, ribbon)

                // Top-right sky-teal accent
                let dAqua = hypotf(nx - 0.80, ny - 0.24)
                let wAqua = expf(-dAqua * dAqua * 6.0) * 0.42
                r = lerpf(r, 0.12, wAqua)
                g = lerpf(g, 0.68, wAqua)
                b = lerpf(b, 0.90, wAqua)

                // Deep royal-indigo anchor in bottom-left for contrast
                let dDeep = hypotf(nx - 0.14, ny - 0.86)
                let wDeep = expf(-dDeep * dDeep * 4.2) * 0.62
                r = lerpf(r, 0.03, wDeep)
                g = lerpf(g, 0.10, wDeep)
                b = lerpf(b, 0.48, wDeep)

                let idx = (py * width + px) * 4
                ptr[idx] = clampf(r, 0, 1)
                ptr[idx + 1] = clampf(g, 0, 1)
                ptr[idx + 2] = clampf(b, 0, 1)
                ptr[idx + 3] = 1.0
            }
        }
    }
    return img
}

/// Recessed glowing optical file accents tucked INSIDE the folder (behind the crystal-clear front glass panes),
/// giving vivid structural details that bend and refract visibly through the glass slabs above them!
func drawRecessedFolderCore(onto canvas: FloatImage) {
    let w = canvas.width
    let h = canvas.height
    canvas.data.withUnsafeMutableBufferPointer { buf in
        guard let ptr = buf.baseAddress else { return }
        DispatchQueue.concurrentPerform(iterations: h) { py in
            let y = Float(py) + 0.5
            for px in 0..<w {
                let x = Float(px) + 0.5
                let idx = (py * w + px) * 4

                // Soft glowing glacier-white card edge tucked inside Left side of folder
                let dLeftCard = sdRoundedBox(px: x, py: y, cx: 356, cy: 556, hx: 98, hy: 132, rTL: 26, rTR: 26, rBR: 26, rBL: 26)
                let leftGlow = smoothstep(14, -4, dLeftCard)
                if leftGlow > 0.001 {
                    let stripe1 = smoothstep(11, 2, fabsf(y - 486)) * smoothstep(76, 62, fabsf(x - 350))
                    let stripe2 = smoothstep(11, 2, fabsf(y - 546)) * smoothstep(58, 44, fabsf(x - 332))
                    let stripe3 = smoothstep(11, 2, fabsf(y - 606)) * smoothstep(68, 54, fabsf(x - 342))
                    let cardAlpha = leftGlow * 0.12
                    ptr[idx] = lerpf(ptr[idx], 0.78, cardAlpha)
                    ptr[idx + 1] = lerpf(ptr[idx + 1], 0.92, cardAlpha)
                    ptr[idx + 2] = lerpf(ptr[idx + 2], 1.00, cardAlpha)

                    let barAlpha = max(stripe1, max(stripe2, stripe3)) * 0.24
                    ptr[idx] = lerpf(ptr[idx], 0.96, barAlpha)
                    ptr[idx + 1] = lerpf(ptr[idx + 1], 0.99, barAlpha)
                    ptr[idx + 2] = lerpf(ptr[idx + 2], 1.00, barAlpha)
                }

                // Soft glowing aqua-violet prism tiles tucked inside Right side of folder
                let dRightCard = sdRoundedBox(px: x, py: y, cx: 668, cy: 556, hx: 98, hy: 132, rTL: 26, rTR: 26, rBR: 26, rBL: 26)
                let rightGlow = smoothstep(14, -4, dRightCard)
                if rightGlow > 0.001 {
                    let t1 = smoothstep(4, -2, sdRoundedBox(px: x, py: y, cx: 626, cy: 506, hx: 34, hy: 34, rTL: 12, rTR: 12, rBR: 12, rBL: 12))
                    let t2 = smoothstep(4, -2, sdRoundedBox(px: x, py: y, cx: 710, cy: 506, hx: 34, hy: 34, rTL: 12, rTR: 12, rBR: 12, rBL: 12))
                    let t3 = smoothstep(4, -2, sdRoundedBox(px: x, py: y, cx: 626, cy: 590, hx: 34, hy: 34, rTL: 12, rTR: 12, rBR: 12, rBL: 12))
                    let t4 = smoothstep(4, -2, sdRoundedBox(px: x, py: y, cx: 710, cy: 590, hx: 34, hy: 34, rTL: 12, rTR: 12, rBR: 12, rBL: 12))
                    let tileA = max(max(t1, t2), max(t3, t4)) * 0.22
                    ptr[idx] = lerpf(ptr[idx], 0.55, tileA)
                    ptr[idx + 1] = lerpf(ptr[idx + 1], 0.90, tileA)
                    ptr[idx + 2] = lerpf(ptr[idx + 2], 1.00, tileA)
                }
            }
        }
    }
}

/// Draws the crisp white luminous Go-to arrow suspended inside the crystal glass droplet.
func drawArrowInsideLens(onto canvas: FloatImage) {
    let w = canvas.width
    let h = canvas.height
    canvas.data.withUnsafeMutableBufferPointer { buf in
        guard let ptr = buf.baseAddress else { return }
        DispatchQueue.concurrentPerform(iterations: h) { py in
            let y = Float(py) + 0.5
            for px in 0..<w {
                let x = Float(px) + 0.5
                let idx = (py * w + px) * 4

                // Subtle sapphire lens depth inside the central glass core (leaves outer curved rim crystal-clear!)
                let distFromLensCenter = hypotf(x - 512.0, y - 551.0)
                if distFromLensCenter < 82.0 {
                    let coreTint = smoothstep(82.0, 26.0, distFromLensCenter) * 0.44
                    ptr[idx] = lerpf(ptr[idx], 0.04, coreTint)
                    ptr[idx + 1] = lerpf(ptr[idx + 1], 0.24, coreTint)
                    ptr[idx + 2] = lerpf(ptr[idx + 2], 0.72, coreTint)
                }

                // Soft optical shadow cast inside the glass lens behind the arrow
                let dShadow = sdArrow(x, y - 5.0)
                if dShadow < 12.0 {
                    let sh = (1.0 - smoothstep(-2.0, 12.0, dShadow)) * 0.44
                    ptr[idx] *= (1.0 - sh * 0.85)
                    ptr[idx + 1] *= (1.0 - sh * 0.65)
                    ptr[idx + 2] *= (1.0 - sh * 0.32)
                }

                // Pure luminous white arrow
                let cov = smoothstep(0.9, -0.9, sdArrow(x, y))
                if cov > 0.001 {
                    ptr[idx] = lerpf(ptr[idx], 1.0, cov * 0.97)
                    ptr[idx + 1] = lerpf(ptr[idx + 1], 1.0, cov * 0.98)
                    ptr[idx + 2] = lerpf(ptr[idx + 2], 1.0, cov * 1.00)
                    ptr[idx + 3] = max(ptr[idx + 3], cov * 0.98)
                }
            }
        }
    }
}

/// Applies outer squircle continuous-curvature mask, inner liquid glass vessel bevel, and authentic macOS 27 drop shadow.
func finalizeSquircleIcon(interior: FloatImage) -> CGImage {
    let size = 1024
    let rawInterior = interior.toCGImage()

    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: p3,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    // Top-down coordinate space
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)

    let squircleRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squirclePath = makeSquircleCGPath(rect: squircleRect)

    // Authentic macOS 27 outer drop shadow (keeps solid=[26..229], opaque=[22..235] at 256x256)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 18, color: CGColor(colorSpace: p3, components: [0.01, 0.04, 0.14, 0.34])!)
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(colorSpace: p3, components: [0.04, 0.16, 0.56, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Draw interior clipped strictly to Apple's exact continuous squircle
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // Draw rawInterior upright inside flipped ctx
    ctx.saveGState()
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(rawInterior, in: CGRect(x: 0, y: 0, width: size, height: size))
    ctx.restoreGState()

    // Outer squircle top-lit macOS 27 Liquid Glass specular bevel rim
    ctx.addPath(squirclePath)
    ctx.setLineWidth(5.0)  // 2.5px visible inside clip
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGrad = CGGradient(
        colorsSpace: p3,
        colors: [
            CGColor(colorSpace: p3, components: [1.0, 1.0, 1.0, 0.88])!,
            CGColor(colorSpace: p3, components: [0.72, 0.94, 1.0, 0.28])!,
            CGColor(colorSpace: p3, components: [0.55, 0.92, 1.0, 0.45])!,
        ] as CFArray,
        locations: [0.0, 0.35, 1.0]
    )!
    ctx.drawLinearGradient(rimGrad, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Crisp hairline dark perimeter contrast stroke for light wallpapers
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(CGColor(colorSpace: p3, components: [0.02, 0.08, 0.24, 0.28])!)
    ctx.setLineWidth(1.25)
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

func renderMasterIcon1024() -> CGImage {
    let size = 1024

    // Layer 0: Luminous macOS 27 Aurora Vessel
    let canvas = renderLayer0LightField(width: size, height: size)

    // Layer 1: Translucent Crystal-Cyan Folder Back Sheet
    let folderStyle = GlassStyle(
        bevelWidth: 22,
        bevelSlope: 0.75,
        refractStrength: 24,
        dispersion: 0.14,
        frostMix: 0.18,
        blurSigma: 7.5,
        tint: (0.65, 0.90, 1.00),
        tintAlpha: 0.14,
        rimStrength: 0.76,
        specStrength: 0.65,
        bounceStrength: 0.34,
        edgeDarken: 0.10,
        shadowOffsetY: 16,
        shadowBlur: 22,
        shadowAlpha: 0.38,
        causticBoost: 0.12
    )
    compositeGlassLayer(onto: canvas, style: folderStyle) { x, y in sdFolder(x, y) }

    // Recessed glowing file-prism accents INSIDE the folder (refracted by front clear glass panes!)
    drawRecessedFolderCore(onto: canvas)

    // Layer 2: Crystal-Clear 3D Liquid Glass Front Dual Panes (Left & Right)
    let leftPaneStyle = GlassStyle(
        bevelWidth: 24,
        bevelSlope: 0.92,
        refractStrength: 32,
        dispersion: 0.16,
        frostMix: 0.14,
        blurSigma: 6.5,
        tint: (0.94, 0.98, 1.00),
        tintAlpha: 0.10,
        rimStrength: 0.96,
        specStrength: 0.88,
        bounceStrength: 0.45,
        edgeDarken: 0.12,
        shadowOffsetY: 14,
        shadowBlur: 20,
        shadowAlpha: 0.34,
        causticBoost: 0.14
    )
    let rightPaneStyle = GlassStyle(
        bevelWidth: 24,
        bevelSlope: 0.92,
        refractStrength: 32,
        dispersion: 0.16,
        frostMix: 0.11,
        blurSigma: 5.5,
        tint: (0.76, 0.95, 1.00),
        tintAlpha: 0.08,
        rimStrength: 0.94,
        specStrength: 0.86,
        bounceStrength: 0.48,
        edgeDarken: 0.12,
        shadowOffsetY: 14,
        shadowBlur: 20,
        shadowAlpha: 0.34,
        causticBoost: 0.15
    )
    compositeGlassLayer(onto: canvas, style: leftPaneStyle) { x, y in sdLeftPane(x, y) }
    compositeGlassLayer(onto: canvas, style: rightPaneStyle) { x, y in sdRightPane(x, y) }

    // Layer 3: Crystal-Clear Spherical "Go-to" Liquid Glass Lens Droplet + Crisp Arrow
    let lensStyle = GlassStyle(
        bevelWidth: 98,
        bevelSlope: 1.0,
        refractStrength: 38,
        dispersion: 0.20,
        frostMix: 0.04,
        blurSigma: 3.5,
        tint: (0.85, 0.97, 1.00),
        tintAlpha: 0.05,
        rimStrength: 1.02,
        specStrength: 1.08,
        bounceStrength: 0.64,
        edgeDarken: 0.16,
        shadowOffsetY: 14,
        shadowBlur: 22,
        shadowAlpha: 0.42,
        causticBoost: 0.22,
        sphericalDome: true,
        domeCenter: Vec2(x: 512, y: 551),
        domeRadius: 98
    )
    compositeGlassLayer(onto: canvas, style: lensStyle) { x, y in sdGotoLens(x, y) }
    drawArrowInsideLens(onto: canvas)

    return finalizeSquircleIcon(interior: canvas)
}

// MARK: - Resampling, PNG & .icon Bundle Export

func resizeCGImage(_ src: CGImage, to px: Int) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: p3,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GotooIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

func exportIconComposerBundle(to iconBundleDir: URL) throws {
    let fm = FileManager.default
    let assetsDir = iconBundleDir.appendingPathComponent("Assets", isDirectory: true)
    try? fm.removeItem(at: iconBundleDir)
    try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

    func renderStandaloneLayer(style: GlassStyle, extraArrow: Bool = false, sdf: @Sendable (Float, Float) -> Float) -> CGImage {
        let buf = FloatImage(width: 1024, height: 1024)
        compositeGlassLayer(onto: buf, style: style, layerOnly: true, sdf: sdf)
        if extraArrow { drawArrowInsideLens(onto: buf) }
        return buf.toCGImage()
    }

    let folderImg = renderStandaloneLayer(
        style: GlassStyle(
            bevelWidth: 28, bevelSlope: 0.72, refractStrength: 0, dispersion: 0, frostMix: 0, blurSigma: 0,
            tint: (0.68, 0.93, 1.0), tintAlpha: 0.22, rimStrength: 0.75, specStrength: 0.65,
            bounceStrength: 0.35, edgeDarken: 0.08, shadowOffsetY: 0, shadowBlur: 0, shadowAlpha: 0, causticBoost: 0
        )
    ) { x, y in sdFolder(x, y) }

    let leftImg = renderStandaloneLayer(
        style: GlassStyle(
            bevelWidth: 36, bevelSlope: 0.88, refractStrength: 0, dispersion: 0, frostMix: 0, blurSigma: 0,
            tint: (0.94, 0.98, 1.0), tintAlpha: 0.18, rimStrength: 0.92, specStrength: 0.85,
            bounceStrength: 0.45, edgeDarken: 0.10, shadowOffsetY: 0, shadowBlur: 0, shadowAlpha: 0, causticBoost: 0
        )
    ) { x, y in sdLeftPane(x, y) }

    let rightImg = renderStandaloneLayer(
        style: GlassStyle(
            bevelWidth: 36, bevelSlope: 0.88, refractStrength: 0, dispersion: 0, frostMix: 0, blurSigma: 0,
            tint: (0.78, 0.96, 1.0), tintAlpha: 0.16, rimStrength: 0.90, specStrength: 0.82,
            bounceStrength: 0.48, edgeDarken: 0.10, shadowOffsetY: 0, shadowBlur: 0, shadowAlpha: 0, causticBoost: 0
        )
    ) { x, y in sdRightPane(x, y) }

    let lensImg = renderStandaloneLayer(
        style: GlassStyle(
            bevelWidth: 98, bevelSlope: 1.0, refractStrength: 0, dispersion: 0, frostMix: 0, blurSigma: 0,
            tint: (0.85, 0.97, 1.0), tintAlpha: 0.14, rimStrength: 1.0, specStrength: 1.05,
            bounceStrength: 0.62, edgeDarken: 0.14, shadowOffsetY: 0, shadowBlur: 0, shadowAlpha: 0, causticBoost: 0,
            sphericalDome: true, domeCenter: Vec2(x: 512, y: 551), domeRadius: 98
        ),
        extraArrow: true
    ) { x, y in sdGotoLens(x, y) }

    try writePNG(folderImg, to: assetsDir.appendingPathComponent("folder-back.png"))
    try writePNG(leftImg, to: assetsDir.appendingPathComponent("pane-left.png"))
    try writePNG(rightImg, to: assetsDir.appendingPathComponent("pane-right.png"))
    try writePNG(lensImg, to: assetsDir.appendingPathComponent("goto-lens.png"))

    let iconJSON: [String: Any] = [
        "fill": [
            "linear-gradient": [
                "display-p3:0.060,0.240,0.840,1.000",
                "display-p3:0.080,0.720,1.000,1.000",
            ]
        ],
        "fill-specializations": [
            [
                "appearance": "dark",
                "value": [
                    "linear-gradient": [
                        "display-p3:0.045,0.180,0.680,1.000",
                        "display-p3:0.060,0.560,0.920,1.000",
                    ]
                ],
            ]
        ],
        "groups": [
            [
                "lighting": "individual",
                "shadow": ["kind": "neutral", "opacity": 0.42],
                "specular": true,
                "translucency": ["enabled": true, "value": 0.72],
                "layers": [
                    ["glass": true, "image-name": "folder-back.png", "name": "Folder Back", "position": ["scale": 1.0, "translation-in-points": [0, 0]]],
                    ["glass": true, "image-name": "pane-left.png", "name": "Left Pane", "position": ["scale": 1.0, "translation-in-points": [0, 0]]],
                    ["glass": true, "image-name": "pane-right.png", "name": "Right Pane", "position": ["scale": 1.0, "translation-in-points": [0, 0]]],
                    ["glass": true, "image-name": "goto-lens.png", "name": "Gotoo Lens", "position": ["scale": 1.0, "translation-in-points": [0, 0]]],
                ],
            ]
        ],
        "supported-platforms": ["squares": ["shared"]],
    ]
    let jsonData = try JSONSerialization.data(withJSONObject: iconJSON, options: [.prettyPrinted, .sortedKeys])
    try jsonData.write(to: iconBundleDir.appendingPathComponent("icon.json"))
}

// MARK: - Comparison Preview Sheet (Includes Native macOS 27 Icons Side-by-Side)

func generatePreviewSheet(master: CGImage, to previewURL: URL) throws {
    let width = 1440
    let height = 1140
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext

    // Top row: Light half (left) vs Dark half (right)
    // Note: NSBitmapImageRep graphics context is bottom-up (y=0 at bottom)!
    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: 420, width: 720, height: 720))
    let lightGrad = CGGradient(
        colorsSpace: p3,
        colors: [
            CGColor(colorSpace: p3, components: [0.87, 0.91, 0.96, 1])!,
            CGColor(colorSpace: p3, components: [0.95, 0.97, 0.99, 1])!,
        ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(lightGrad, start: CGPoint(x: 0, y: 1140), end: CGPoint(x: 720, y: 420), options: [])
    ctx.restoreGState()

    ctx.saveGState()
    ctx.clip(to: CGRect(x: 720, y: 420, width: 720, height: 720))
    let darkGrad = CGGradient(
        colorsSpace: p3,
        colors: [
            CGColor(colorSpace: p3, components: [0.05, 0.07, 0.11, 1])!,
            CGColor(colorSpace: p3, components: [0.09, 0.13, 0.20, 1])!,
        ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(darkGrad, start: CGPoint(x: 720, y: 1140), end: CGPoint(x: 1440, y: 420), options: [])
    ctx.restoreGState()

    // Draw 440px hero on Light and Dark top halves
    let heroImg = NSImage(cgImage: resizeCGImage(master, to: 512), size: NSSize(width: 440, height: 440))
    heroImg.draw(in: NSRect(x: 140, y: 650, width: 440, height: 440))
    heroImg.draw(in: NSRect(x: 860, y: 650, width: 440, height: 440))

    // Multi-size legibility strip (128, 64, 32, 16)
    let sizes = [128, 64, 32, 16]
    for side in 0..<2 {
        let baseX: CGFloat = side == 0 ? 110 : 830
        let pillRect = NSRect(x: baseX - 24, y: 460, width: 548, height: 156)
        let pill = NSBezierPath(roundedRect: pillRect, xRadius: 36, yRadius: 36)
        (side == 0 ? NSColor.white.withAlphaComponent(0.55) : NSColor(calibratedWhite: 0.15, alpha: 0.65)).setFill()
        pill.fill()
        (side == 0 ? NSColor.white.withAlphaComponent(0.9) : NSColor.white.withAlphaComponent(0.22)).setStroke()
        pill.lineWidth = 1.5
        pill.stroke()

        var cx: CGFloat = baseX + 18
        for sz in sizes {
            let img = NSImage(cgImage: resizeCGImage(master, to: sz), size: NSSize(width: sz, height: sz))
            img.draw(in: NSRect(x: cx, y: 460 + (156 - CGFloat(sz)) / 2, width: CGFloat(sz), height: CGFloat(sz)))
            cx += CGFloat(sz) + 64
        }
    }

    // Bottom comparison strip: Native macOS 27 apps alongside Gotoo on Light & Dark
    NSColor(calibratedWhite: 0.92, alpha: 1).setFill()
    NSRect(x: 0, y: 210, width: 1440, height: 210).fill()
    NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.14, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 1440, height: 210).fill()

    let appPaths = [
        "/System/Library/CoreServices/Finder.app",
        "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
        "/System/Applications/Preview.app",
        "GOTOO",
        "/System/Applications/Notes.app",
        "/System/Applications/Utilities/Terminal.app",
    ]
    let gotooDock = NSImage(cgImage: resizeCGImage(master, to: 256), size: NSSize(width: 168, height: 168))
    for (idx, p) in appPaths.enumerated() {
        let x = 104 + idx * 212
        let icon: NSImage = (p == "GOTOO") ? gotooDock : NSWorkspace.shared.icon(forFile: p)
        icon.draw(in: NSRect(x: x, y: 231, width: 168, height: 168))
        icon.draw(in: NSRect(x: x, y: 21, width: 168, height: 168))
    }

    NSGraphicsContext.restoreGraphicsState()
    try FileManager.default.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GotooIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode preview"])
    }
    try png.write(to: previewURL)
}

// MARK: - Main

func main() throws {
    let opts = parseArgs()
    let fm = FileManager.default
    try fm.createDirectory(at: opts.resourcesDir, withIntermediateDirectories: true)

    let master1024 = renderMasterIcon1024()

    let tmpDir = fm.temporaryDirectory.appendingPathComponent("gotoo-icon-\(UUID().uuidString)", isDirectory: true)
    let iconsetDir = tmpDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmpDir) }

    let entries: [(String, Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    for (name, px) in entries {
        let img = (px == 1024) ? master1024 : resizeCGImage(master1024, to: px)
        try writePNG(img, to: iconsetDir.appendingPathComponent(name))
    }

    let icnsOut = opts.resourcesDir.appendingPathComponent("AppIcon.icns")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsOut.path]
    let pipe = Pipe()
    proc.standardError = pipe
    try proc.run()
    proc.waitUntilExit()
    if proc.terminationStatus != 0 {
        let err = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw NSError(domain: "GotooIcon", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "iconutil failed: \(err)"])
    }

    try exportIconComposerBundle(to: opts.resourcesDir.appendingPathComponent("AppIcon.icon", isDirectory: true))

    if let previewURL = opts.previewPath {
        try generatePreviewSheet(master: master1024, to: previewURL)
    }

    print("Generated refractive Liquid Glass AppIcon.icns and AppIcon.icon in \(opts.resourcesDir.path)")
}

try main()
