#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Draws the Windwake app icon (Highwind #3, Ice palette) with AppKit/CoreGraphics
// and converts it to .icns with iconutil.
//
// Usage:
//   scripts/generate-icon.swift <output.icns> [--preview <1024.png>]
//                               [--template <menu-36.png>] [--template-1x <menu-18.png>]
//                               [--sheet <contact-sheet.png>]
//
// Exact palette from windwake-blue.html ("Ice"):
//   background gradient: #E5FAFF (0.00) -> #94D9FF (0.54) -> #5EAAFF (1.00)
//   sun/crescent mark:   #1348B1
//   swept wake strokes:  #1663CA
//   subtle border:       #FFFFFF at 33.3% alpha

private let canvas: CGFloat = 1024

private enum IcePalette {
	static let skyTop: UInt32 = 0xE5FAFF
	static let skyMid: UInt32 = 0x94D9FF
	static let skyBottom: UInt32 = 0x5EAAFF
	static let sun: UInt32 = 0x1348B1
	static let wake: UInt32 = 0x1663CA
	static let rim: UInt32 = 0xFFFFFF
	static let shadow: UInt32 = 0x031E53
}

private func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
	NSColor(
		srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
		green: CGFloat((hex >> 8) & 0xFF) / 255,
		blue: CGFloat(hex & 0xFF) / 255,
		alpha: alpha)
}

private func gradient(_ stops: (UInt32, CGFloat, CGFloat)...) -> NSGradient {
	let colors = stops.map { color($0.0, $0.2) }
	let locations = stops.map { $0.1 }
	return NSGradient(colors: colors, atLocations: locations, colorSpace: .sRGB)!
}

// Continuous rounded squircle built from a superellipse, sampled densely enough
// for crisp edges at 1024 px.
private func squircle(in rect: CGRect, exponent: CGFloat = 5, samples: Int = 2048) -> CGPath {
	let path = CGMutablePath()
	let radiusX = rect.width / 2
	let radiusY = rect.height / 2
	for index in 0..<samples {
		let angle = CGFloat(index) / CGFloat(samples) * 2 * .pi
		let cosine = cos(angle)
		let sine = sin(angle)
		let x = rect.midX + radiusX * (cosine < 0 ? -1 : 1) * pow(abs(cosine), 2 / exponent)
		let y = rect.midY + radiusY * (sine < 0 ? -1 : 1) * pow(abs(sine), 2 / exponent)
		let point = CGPoint(x: x, y: y)
		if index == 0 {
			path.move(to: point)
		} else {
			path.addLine(to: point)
		}
	}
	path.closeSubpath()
	return path
}

// Highwind (#3) geometry in its canonical 100×100 coordinate space.
// The circular arc `M23 52 A30 30 0 0 1 80 36` is represented as three exact
// cubic Bézier segments (max radial error < 0.0004 units on 100×100) so curve
// orientation is identical in flipped CGContext, SwiftUI, and SVG.
private func highwindSunPath(yShift: CGFloat = 0) -> CGPath {
	let path = CGMutablePath()
	path.move(to: CGPoint(x: 23.0, y: 52.0 + yShift))
	path.addCurve(
		to: CGPoint(x: 32.5250, y: 26.5961 + yShift),
		control1: CGPoint(x: 21.9458, y: 42.4981 + yShift),
		control2: CGPoint(x: 25.4836, y: 33.0627 + yShift))
	path.addCurve(
		to: CGPoint(x: 58.6462, y: 19.2638 + yShift),
		control1: CGPoint(x: 39.5664, y: 20.1295 + yShift),
		control2: CGPoint(x: 49.2682, y: 17.4062 + yShift))
	path.addCurve(
		to: CGPoint(x: 80.0, y: 36.0 + yShift),
		control1: CGPoint(x: 68.0242, y: 21.1214 + yShift),
		control2: CGPoint(x: 75.9554, y: 27.3375 + yShift))
	path.addCurve(
		to: CGPoint(x: 23.0, y: 52.0 + yShift),
		control1: CGPoint(x: 57.0, y: 26.0 + yShift),
		control2: CGPoint(x: 39.0, y: 54.0 + yShift))
	path.closeSubpath()
	return path
}

private func highwindWakePath(opticalMenu: Bool = false) -> CGPath {
	let path = CGMutablePath()
	if opticalMenu {
		// Optically opened gap & slightly fuller lower wake for 16–22 pt monochrome legibility.
		path.move(to: CGPoint(x: 10.0, y: 55.8))
		path.addCurve(
			to: CGPoint(x: 90.0, y: 48.6),
			control1: CGPoint(x: 43.0, y: 70.8),
			control2: CGPoint(x: 61.0, y: 22.0))
		path.addCurve(
			to: CGPoint(x: 10.0, y: 55.8),
			control1: CGPoint(x: 65.0, y: 40.0),
			control2: CGPoint(x: 45.0, y: 88.2))
		path.closeSubpath()

		path.move(to: CGPoint(x: 25.5, y: 71.8))
		path.addCurve(
			to: CGPoint(x: 84.5, y: 55.6),
			control1: CGPoint(x: 50.0, y: 81.2),
			control2: CGPoint(x: 65.5, y: 49.0))
		path.addCurve(
			to: CGPoint(x: 25.5, y: 71.8),
			control1: CGPoint(x: 66.5, y: 60.2),
			control2: CGPoint(x: 55.8, y: 92.0))
		path.closeSubpath()
	} else {
		// Exact path from windwake-blue.html Highwind (#3).
		path.move(to: CGPoint(x: 10.0, y: 55.0))
		path.addCurve(
			to: CGPoint(x: 90.0, y: 48.0),
			control1: CGPoint(x: 43.0, y: 70.0),
			control2: CGPoint(x: 61.0, y: 21.0))
		path.addCurve(
			to: CGPoint(x: 10.0, y: 55.0),
			control1: CGPoint(x: 65.0, y: 39.0),
			control2: CGPoint(x: 45.0, y: 88.0))
		path.closeSubpath()

		path.move(to: CGPoint(x: 26.0, y: 71.0))
		path.addCurve(
			to: CGPoint(x: 84.0, y: 55.0),
			control1: CGPoint(x: 50.0, y: 80.0),
			control2: CGPoint(x: 65.0, y: 48.0))
		path.addCurve(
			to: CGPoint(x: 26.0, y: 71.0),
			control1: CGPoint(x: 66.0, y: 59.0),
			control2: CGPoint(x: 56.0, y: 91.0))
		path.closeSubpath()
	}
	return path
}

@MainActor
private func drawIcon(in cg: CGContext, pixelSize: Int) {
	let scale = CGFloat(pixelSize) / canvas
	let isSmall = pixelSize <= 32
	cg.saveGState()
	cg.translateBy(x: 0, y: CGFloat(pixelSize))
	cg.scaleBy(x: scale, y: -scale)
	cg.setAllowsAntialiasing(true)
	cg.setShouldAntialias(true)
	cg.interpolationQuality = .high

	let graphics = NSGraphicsContext(cgContext: cg, flipped: true)
	NSGraphicsContext.saveGraphicsState()
	NSGraphicsContext.current = graphics

	let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824)
	let body = squircle(in: bodyRect)

	// Soft contact shadow under the squircle (suppressed at <=32 px to keep small icons crisp).
	if !isSmall {
		cg.saveGState()
		cg.setShadow(offset: CGSize(width: 0, height: -18), blur: 32, color: color(IcePalette.shadow, 0.26).cgColor)
		color(IcePalette.skyBottom).setFill()
		cg.addPath(body)
		cg.fillPath()
		cg.restoreGState()
	}

	// Ice gradient from windwake-blue.html: x1=0.3 y1=0 -> x2=0.65 y2=1
	cg.saveGState()
	cg.addPath(body)
	cg.clip()
	let start = CGPoint(x: bodyRect.minX + bodyRect.width * 0.30, y: bodyRect.minY)
	let end = CGPoint(x: bodyRect.minX + bodyRect.width * 0.65, y: bodyRect.maxY)
	gradient(
		(IcePalette.skyTop, 0.0, 1.0),
		(IcePalette.skyMid, 0.54, 1.0),
		(IcePalette.skyBottom, 1.0, 1.0)
	).draw(
		from: start,
		to: end,
		options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])

	// Subtle top-left luminosity sheen keeping Ice colors faithful.
	gradient((0xFFFFFF, 0.0, 0.14), (0xFFFFFF, 1.0, 0.0))
		.draw(
			from: CGPoint(x: bodyRect.minX + 120, y: bodyRect.minY + 40),
			to: CGPoint(x: bodyRect.midX + 120, y: bodyRect.midY + 90),
			options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
	cg.restoreGState()

	// Subtle white inner rim stroke matching windwake-blue.html (#FFFFFF55, 1.1 on 100×100).
	cg.saveGState()
	cg.addPath(body)
	cg.clip()
	let rimWidth: CGFloat = isSmall ? 26 : 16
	cg.addPath(body.copy(strokingWithWidth: rimWidth, lineCap: .round, lineJoin: .round, miterLimit: 10))
	cg.clip()
	gradient(
		(IcePalette.rim, 0.0, isSmall ? 0.62 : 0.48),
		(IcePalette.rim, 0.5, isSmall ? 0.36 : 0.24),
		(IcePalette.rim, 1.0, 0.16)
	).draw(
		from: CGPoint(x: bodyRect.midX, y: bodyRect.minY),
		to: CGPoint(x: bodyRect.midX, y: bodyRect.maxY),
		options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
	cg.restoreGState()

	// Highwind (#3) Ice mark mapped from 100×100 into bodyRect.
	cg.saveGState()
	cg.addPath(body)
	cg.clip()
	let markScale = bodyRect.width / 100.0
	cg.translateBy(x: bodyRect.minX, y: bodyRect.minY)
	cg.scaleBy(x: markScale, y: markScale)
	if isSmall {
		// Slight scale-up + optical gap widening at 16–32 px so the crescent & wake stay distinct.
		cg.translateBy(x: 50, y: 50)
		cg.scaleBy(x: 1.03, y: 1.03)
		cg.translateBy(x: -50, y: -50)
	}
	color(IcePalette.sun).setFill()
	cg.addPath(highwindSunPath(yShift: isSmall ? -0.9 : 0))
	cg.fillPath()

	color(IcePalette.wake).setFill()
	cg.addPath(highwindWakePath(opticalMenu: isSmall))
	cg.fillPath()
	cg.restoreGState()

	NSGraphicsContext.restoreGraphicsState()
	cg.restoreGState()
}

// Optically corrected monochrome template mark for 16–22 pt macOS menu bars.
@MainActor
private func drawTemplate(in cg: CGContext, pixelSize: Int, tint: NSColor = .black) {
	cg.saveGState()
	cg.translateBy(x: 0, y: CGFloat(pixelSize))
	cg.scaleBy(x: 1, y: -1)
	cg.setAllowsAntialiasing(true)
	cg.setShouldAntialias(true)
	cg.interpolationQuality = .high

	let graphics = NSGraphicsContext(cgContext: cg, flipped: true)
	NSGraphicsContext.saveGraphicsState()
	NSGraphicsContext.current = graphics

	let s = CGFloat(pixelSize) / 82.0
	cg.scaleBy(x: s, y: s)
	cg.translateBy(x: -9.0, y: -9.0)
	cg.translateBy(x: 50.0, y: 50.0)
	cg.scaleBy(x: 0.955, y: 0.955)
	cg.translateBy(x: -50.0, y: -49.0)

	tint.setFill()
	cg.addPath(highwindSunPath(yShift: -1.0))
	cg.fillPath()
	cg.addPath(highwindWakePath(opticalMenu: true))
	cg.fillPath()

	NSGraphicsContext.restoreGraphicsState()
	cg.restoreGState()
}

@MainActor
private func makeBitmap(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
	let space = CGColorSpace(name: CGColorSpace.sRGB)!
	guard let cg = CGContext(
		data: nil,
		width: width,
		height: height,
		bitsPerComponent: 8,
		bytesPerRow: 0,
		space: space,
		bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
	else {
		fatalError("Unable to create \(width)x\(height) bitmap context.")
	}
	draw(cg)
	guard let image = cg.makeImage() else {
		fatalError("Unable to finalize \(width)x\(height) image.")
	}
	return image
}

private func pngData(from image: CGImage) -> Data {
	let rep = NSBitmapImageRep(cgImage: image)
	guard let data = rep.representation(using: .png, properties: [:]) else {
		fatalError("Unable to encode PNG.")
	}
	return data
}

@MainActor
private func renderPNG(pixelSize: Int) -> Data {
	pngData(from: makeBitmap(width: pixelSize, height: pixelSize) { drawIcon(in: $0, pixelSize: pixelSize) })
}

@MainActor
private func renderTemplatePNG(pixelSize: Int, tint: NSColor = .black) -> Data {
	pngData(from: makeBitmap(width: pixelSize, height: pixelSize) { drawTemplate(in: $0, pixelSize: pixelSize, tint: tint) })
}

// Inspection contact sheet: 1024/128/48/32/16 on light & dark Dock/menu surfaces.
@MainActor
private func renderSheetPNG() -> Data {
	let width = 1200
	let height = 640
	let image = makeBitmap(width: width, height: height) { cg in
		let graphics = NSGraphicsContext(cgContext: cg, flipped: false)
		NSGraphicsContext.saveGraphicsState()
		NSGraphicsContext.current = graphics

		// Top half: light desktop strip. Bottom half: dark desktop strip.
		color(0xE8F3FF).setFill()
		cg.fill(CGRect(x: 0, y: 320, width: width, height: 320))
		color(0x0B192E).setFill()
		cg.fill(CGRect(x: 0, y: 0, width: width, height: 320))

		let sizes = [256, 128, 48, 32, 16]
		for row in 0..<2 {
			let isDark = row == 1
			let baseY: CGFloat = isDark ? 0 : 320
			var x: CGFloat = 56
			for size in sizes {
				let icon = makeBitmap(width: max(size * 2, 32), height: max(size * 2, 32)) {
					drawIcon(in: $0, pixelSize: max(size * 2, 32))
				}
				let rect = CGRect(x: x, y: baseY + 160 - CGFloat(size) / 2, width: CGFloat(size), height: CGFloat(size))
				cg.draw(icon, in: rect)
				x += CGFloat(size) + 46
			}
			// Menu bar pill showing 18×18 pt monochrome template icon on matching bar.
			let pill = CGRect(x: 740, y: baseY + 132, width: 396, height: 56)
			let pillPath = CGPath(roundedRect: pill, cornerWidth: 16, cornerHeight: 16, transform: nil)
			(isDark ? color(0x051020, 0.82) : color(0xFFFFFF, 0.72)).setFill()
			cg.addPath(pillPath)
			cg.fillPath()
			let tint = isDark ? NSColor.white : color(0x142C4A)
			for (offset, menuPx) in [(0, 36), (1, 44), (2, 32)] {
				let tmpl = makeBitmap(width: menuPx, height: menuPx) {
					drawTemplate(in: $0, pixelSize: menuPx, tint: tint)
				}
				let pt = CGFloat(menuPx) / 2.0
				cg.draw(tmpl, in: CGRect(x: 790 + CGFloat(offset) * 90, y: pill.midY - pt / 2, width: pt, height: pt))
			}
			// Recording badge preview (non-color dot silhouette next to mark).
			let rec = makeBitmap(width: 46, height: 36) { ctx in
				drawTemplate(in: ctx, pixelSize: 36, tint: tint)
				ctx.setFillColor(tint.cgColor)
				ctx.fillEllipse(in: CGRect(x: 36.4, y: 24.8, width: 7.6, height: 7.6))
			}
			cg.draw(rec, in: CGRect(x: 1058, y: pill.midY - 9, width: 23, height: 18))
		}
		NSGraphicsContext.restoreGraphicsState()
	}
	return pngData(from: image)
}

private func complain(_ message: String) {
	FileHandle.standardError.write(Data("error: \(message)\n".utf8))
}

private let usageText =
	"usage: generate-icon.swift <output.icns> [--preview <1024.png>] [--template <menu-36.png>] [--template-1x <menu-18.png>] [--sheet <contact-sheet.png>]"

private func writeFile(_ data: Data, to path: String) throws {
	let url = URL(fileURLWithPath: path)
	try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
	try data.write(to: url)
}

@MainActor
private func run(
	outputPath: String,
	previewPath: String?,
	templatePath: String?,
	template1xPath: String?,
	sheetPath: String?
) -> Int32 {
	let fileManager = FileManager.default
	let outputURL = URL(fileURLWithPath: outputPath)
	let iconsetURL = fileManager.temporaryDirectory
		.appendingPathComponent("WindwakeIcon-\(UUID().uuidString).iconset", isDirectory: true)
	defer { try? fileManager.removeItem(at: iconsetURL) }

	let entries: [(name: String, pixels: Int)] = [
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
	let sizes: Set<Int> = [16, 32, 64, 128, 256, 512, 1024]
	let rendered = Dictionary(uniqueKeysWithValues: sizes.map { ($0, renderPNG(pixelSize: $0)) })

	do {
		try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
		for entry in entries {
			try rendered[entry.pixels]!.write(to: iconsetURL.appendingPathComponent(entry.name))
		}
		if let previewPath {
			try writeFile(rendered[1024]!, to: previewPath)
		}
		if let templatePath {
			try writeFile(renderTemplatePNG(pixelSize: 36), to: templatePath)
		}
		if let template1xPath {
			try writeFile(renderTemplatePNG(pixelSize: 18), to: template1xPath)
		}
		if let sheetPath {
			try writeFile(renderSheetPNG(), to: sheetPath)
		}
		try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
	} catch {
		complain("unable to write icon files: \(error.localizedDescription)")
		return 1
	}

	let iconutil = Process()
	iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
	iconutil.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
	let standardError = Pipe()
	iconutil.standardError = standardError
	do {
		try iconutil.run()
	} catch {
		complain("unable to run iconutil: \(error.localizedDescription)")
		return 1
	}
	iconutil.waitUntilExit()
	guard iconutil.terminationStatus == 0 else {
		let detail = String(data: standardError.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
			.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		complain("iconutil failed (status \(iconutil.terminationStatus))\(detail.isEmpty ? "" : ": \(detail)")")
		return 1
	}
	print("Generated Windwake Highwind (Ice) \(outputURL.path) (\(entries.count) PNG representations, 16–1024 px)")
	return 0
}

@MainActor
private func main() -> Int32 {
	var arguments = Array(CommandLine.arguments.dropFirst())
	var outputPath: String?
	var previewPath: String?
	var templatePath: String?
	var template1xPath: String?
	var sheetPath: String?
	while let argument = arguments.first {
		arguments.removeFirst()
		switch argument {
		case "--preview":
			guard !arguments.isEmpty else { complain(usageText); return 2 }
			previewPath = arguments.removeFirst()
		case "--template":
			guard !arguments.isEmpty else { complain(usageText); return 2 }
			templatePath = arguments.removeFirst()
		case "--template-1x":
			guard !arguments.isEmpty else { complain(usageText); return 2 }
			template1xPath = arguments.removeFirst()
		case "--sheet":
			guard !arguments.isEmpty else { complain(usageText); return 2 }
			sheetPath = arguments.removeFirst()
		default:
			guard !argument.hasPrefix("-"), outputPath == nil else {
				complain(usageText)
				return 2
			}
			outputPath = argument
		}
	}
	guard let outputPath else {
		complain(usageText)
		return 2
	}
	return run(
		outputPath: outputPath,
		previewPath: previewPath,
		templatePath: templatePath,
		template1xPath: template1xPath,
		sheetPath: sheetPath)
}

let status = MainActor.assumeIsolated { main() }
if status != 0 {
	exit(status)
}
