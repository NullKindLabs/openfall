#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Draws the Openfall app icon with AppKit and converts it to .icns with iconutil.
// Usage: scripts/generate-icon.swift <output.icns> [--preview <1024.png>]

private let canvas: CGFloat = 1024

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
private func squircle(in rect: CGRect, exponent: CGFloat = 5, samples: Int = 2048) -> NSBezierPath {
	let path = NSBezierPath()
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
			path.line(to: point)
		}
	}
	path.close()
	return path
}

private func strokedOutline(_ path: NSBezierPath, width: CGFloat) -> CGPath {
	path.cgPath.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

// Half-plane in design space using along/normal axes of the motion cut.
private func halfPlane(origin: CGPoint, along: CGVector, normal: CGVector, distance: ClosedRange<CGFloat>) -> NSBezierPath {
	let extent: CGFloat = 2048
	let path = NSBezierPath()
	let corners: [(CGFloat, CGFloat)] = [
		(-extent, distance.lowerBound),
		(extent, distance.lowerBound),
		(extent, distance.upperBound),
		(-extent, distance.upperBound)
	]
	for (index, corner) in corners.enumerated() {
		let point = CGPoint(
			x: origin.x + along.dx * corner.0 + normal.dx * corner.1,
			y: origin.y + along.dy * corner.0 + normal.dy * corner.1)
		if index == 0 {
			path.move(to: point)
		} else {
			path.line(to: point)
		}
	}
	path.close()
	return path
}

@MainActor
private func drawIcon(in cg: CGContext, pixelSize: Int) {
	let scale = CGFloat(pixelSize) / canvas
	cg.saveGState()
	cg.translateBy(x: 0, y: CGFloat(pixelSize))
	cg.scaleBy(x: scale, y: -scale)
	cg.setAllowsAntialiasing(true)
	cg.setShouldAntialias(true)
	cg.interpolationQuality = .high

	let graphics = NSGraphicsContext(cgContext: cg, flipped: true)
	NSGraphicsContext.saveGraphicsState()
	NSGraphicsContext.current = graphics

	// MARK: Body

	let body = squircle(in: CGRect(x: 100, y: 100, width: 824, height: 824))

	// Soft contact shadow under the squircle.
	cg.saveGState()
	cg.setShadow(offset: CGSize(width: 0, height: -20), blur: 34, color: color(0x000000, 0.42).cgColor)
	color(0x17181D).setFill()
	body.fill()
	cg.restoreGState()

	// Dark graphite interior with a restrained diagonal sheen and lavender bloom.
	cg.saveGState()
	body.addClip()
	gradient((0x353743, 0.0, 1), (0x23252D, 0.42, 1), (0x16171C, 0.78, 1), (0x0C0D11, 1.0, 1))
		.draw(
			from: CGPoint(x: 512, y: 100),
			to: CGPoint(x: 512, y: 924),
			options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
	gradient((0xFFFFFF, 0.0, 0.085), (0xFFFFFF, 1.0, 0.0))
		.draw(
			from: CGPoint(x: 230, y: 130),
			to: CGPoint(x: 640, y: 610),
			options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
	gradient((0x000000, 0.0, 0.0), (0x000000, 1.0, 0.30))
		.draw(
			from: CGPoint(x: 512, y: 690),
			to: CGPoint(x: 512, y: 930),
			options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
	gradient((0x8E98FF, 0.0, 0.13), (0x8E98FF, 1.0, 0.0))
		.draw(
			fromCenter: CGPoint(x: 512, y: 512), radius: 0,
			toCenter: CGPoint(x: 512, y: 512), radius: 340,
			options: [.drawsAfterEndingLocation])
	cg.restoreGState()

	// Crisp inner rim light along the top edge, fading toward the bottom.
	cg.saveGState()
	body.addClip()
	cg.addPath(strokedOutline(body, width: 6))
	cg.clip()
	gradient((0xFFFFFF, 0.0, 0.24), (0xFFFFFF, 0.5, 0.07), (0xFFFFFF, 1.0, 0.03))
		.draw(
			from: CGPoint(x: 512, y: 100),
			to: CGPoint(x: 512, y: 924),
			options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
	cg.restoreGState()

	// MARK: Descending arrow

	let centerX: CGFloat = 512
	let strokeWidth: CGFloat = 94
	let stemTop = CGPoint(x: centerX, y: 292)
	let apex = CGPoint(x: centerX, y: 700)
	let armSpan: CGFloat = 166
	let armY: CGFloat = 700 - armSpan
	let leftArm = CGPoint(x: centerX - armSpan, y: armY)
	let rightArm = CGPoint(x: centerX + armSpan, y: armY)

	let stem = NSBezierPath()
	stem.move(to: stemTop)
	stem.line(to: apex)
	let chevron = NSBezierPath()
	chevron.move(to: leftArm)
	chevron.line(to: apex)
	chevron.line(to: rightArm)

	let stemOutline = strokedOutline(stem, width: strokeWidth)
	let chevronOutline = strokedOutline(chevron, width: strokeWidth)

	// Soft shadow beneath the arrow lifts it off the graphite surface.
	cg.saveGState()
	cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 22, color: color(0x020308, 0.55).cgColor)
	color(0x0B0C11, 0.95).setFill()
	cg.addPath(stemOutline)
	cg.addPath(chevronOutline)
	cg.fillPath()
	cg.restoreGState()

	// Subtle trailing motion cut: a diagonal slice through the upper stem
	// separates a short trailing stub from the rest of the arrow.
	let cutAngle: CGFloat = 18 * .pi / 180
	let cutOrigin = CGPoint(x: centerX, y: 396)
	let cutNormal = CGVector(dx: -sin(cutAngle), dy: cos(cutAngle))
	let cutAlong = CGVector(dx: cos(cutAngle), dy: sin(cutAngle))
	let cutHalfGap: CGFloat = 19
	let trailingClip = halfPlane(origin: cutOrigin, along: cutAlong, normal: cutNormal, distance: -2048...(-cutHalfGap))
	let leadingClip = halfPlane(origin: cutOrigin, along: cutAlong, normal: cutNormal, distance: cutHalfGap...2048)

	let arrowGradient = gradient(
		(0xE7E8FF, 0.0, 1),
		(0xC3C7FF, 0.34, 1),
		(0x949DFF, 0.68, 1),
		(0x6B76E6, 1.0, 1))
	let arrowStart = CGPoint(x: centerX - 150, y: 250)
	let arrowEnd = CGPoint(x: centerX + 150, y: 750)
	let gradientOptions: NSGradient.DrawingOptions = [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]

	// Trailing stub above the cut.
	cg.saveGState()
	cg.addPath(trailingClip.cgPath)
	cg.clip()
	cg.addPath(stemOutline)
	cg.clip()
	arrowGradient.draw(from: arrowStart, to: arrowEnd, options: gradientOptions)
	cg.restoreGState()

	// Leading stem and arrowhead below the cut.
	cg.saveGState()
	cg.addPath(leadingClip.cgPath)
	cg.clip()
	cg.addPath(stemOutline)
	cg.addPath(chevronOutline)
	cg.clip()
	arrowGradient.draw(from: arrowStart, to: arrowEnd, options: gradientOptions)
	cg.restoreGState()

	NSGraphicsContext.restoreGraphicsState()
	cg.restoreGState()
}

@MainActor
private func renderPNG(pixelSize: Int) -> Data {
	let space = CGColorSpace(name: CGColorSpace.sRGB)!
	guard let cg = CGContext(
		data: nil,
		width: pixelSize,
		height: pixelSize,
		bitsPerComponent: 8,
		bytesPerRow: 0,
		space: space,
		bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
	else {
		fatalError("Unable to create a \(pixelSize) px bitmap context.")
	}
	drawIcon(in: cg, pixelSize: pixelSize)
	guard let image = cg.makeImage() else {
		fatalError("Unable to render the \(pixelSize) px icon.")
	}
	let rep = NSBitmapImageRep(cgImage: image)
	guard let data = rep.representation(using: .png, properties: [:]) else {
		fatalError("Unable to encode the \(pixelSize) px icon as PNG.")
	}
	return data
}

private func complain(_ message: String) {
	FileHandle.standardError.write(Data("error: \(message)\n".utf8))
}

private let usageText = "usage: generate-icon.swift <output.icns> [--preview <1024.png>]"

@MainActor
private func run(outputPath: String, previewPath: String?) -> Int32 {
	let fileManager = FileManager.default
	let outputURL = URL(fileURLWithPath: outputPath)
	let iconsetURL = fileManager.temporaryDirectory
		.appendingPathComponent("OpenfallIcon-\(UUID().uuidString).iconset", isDirectory: true)
	// Remove the temporary iconset on every exit path.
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
		("icon_512x512@2x.png", 1024)
	]
	let sizes: Set<Int> = [16, 32, 64, 128, 256, 512, 1024]
	let rendered = Dictionary(uniqueKeysWithValues: sizes.map { ($0, renderPNG(pixelSize: $0)) })

	do {
		try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
		for entry in entries {
			try rendered[entry.pixels]!.write(to: iconsetURL.appendingPathComponent(entry.name))
		}
		if let previewPath {
			let previewURL = URL(fileURLWithPath: previewPath)
			try fileManager.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
			try rendered[1024]!.write(to: previewURL)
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
	print("Generated \(outputURL.path) (\(entries.count) PNG representations, 16–1024 px)")
	return 0
}

@MainActor
private func main() -> Int32 {
	var arguments = Array(CommandLine.arguments.dropFirst())
	var outputPath: String?
	var previewPath: String?
	while let argument = arguments.first {
		arguments.removeFirst()
		switch argument {
		case "--preview":
			guard !arguments.isEmpty else {
				complain(usageText)
				return 2
			}
			previewPath = arguments.removeFirst()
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
	return run(outputPath: outputPath, previewPath: previewPath)
}

let status = MainActor.assumeIsolated { main() }
if status != 0 {
	exit(status)
}
