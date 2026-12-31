import CoreGraphics
import Foundation
import ImageIO
@testable import RoyalVNCKit
import XCTest

/// Draws pictures in every form that the client offers to servers. They are encoded
/// here as the protocol describes it, in each of the ways that a server may choose.
final class EncodingTests: XCTestCase {
	/// Every pixel has its own color.
	private let photo = Picture(width: 150, height: 100) { x, y in (x * 7919 + y * 104_729 + 1) & 0xFF_FFFF }

	/// Areas with few colors, one, or many, each in a part of its own.
	private let window = Picture(width: 150, height: 100) { x, y in
		let colors = [ [ 2, 3, 11 ], [ 1, 40, 200 ] ][y / 64][x / 64]
		let index = (x / 5 + y / 3 * 7) % colors

		return (colors << 16 | index << 8 | index * 5 & 0xFF) &* 3 & 0xFF_FFFF
	}

	private var pictures: [Picture] { [ photo, window ] }

	func testRawPixels() async throws {
		let screen = try Screen()

		for picture in pictures {
			try await screen.expect(picture, from: 0, picture.data(of: bgrx))
		}
	}

	func testAreasOfASingleColor() async throws {
		let screen = try Screen()

		for picture in pictures {
			let background = picture.colors[0]
			let areas = picture.areas.filter { $0.color != background }
			let start = words(areas.count >> 16, areas.count) + bgrx(background)

			try await screen.expect(picture, from: 2, areas.reduce(into: start) {
				$0 += bgrx($1.color) + words($1.x, $1.y, $1.width, $1.height)
			})
			try await screen.expect(picture, from: 4, areas.reduce(into: start) {
				$0 += bgrx($1.color) + [ $1.x, $1.y, $1.width, $1.height ].map(UInt8.init)
			})
		}
	}

	func testCopies() async throws {
		let screen = try Screen()

		try await screen.expect(photo, x: 20, y: 20, from: 0, photo.data(of: bgrx))

		// The new place covers a part of the old one, in all directions.
		for (x, y) in [ (25, 23), (18, 21), (18, 14), (24, 9), (24, 109) ] {
			try await screen.expect(photo, x: x, y: y, from: 1, words(screen.last.x, screen.last.y))
		}
	}

	func testSmallTiles() async throws {
		let screen = try Screen()
		var kinds = Set<UInt8>()

		for picture in pictures {
			try await screen.expect(picture, from: 5, hextile(picture, kinds: &kinds))
		}

		// Nothing new, a new background, areas of one color and of several, and raw pixels.
		XCTAssertTrue(kinds.isSuperset(of: [ 0, 1, 2, 2 | 4 | 8, 8 | 16 ]), "\(kinds.sorted())")
	}

	func testCompressedPixels() async throws {
		let screen = try Screen()
		let compressor = Compressor()

		for picture in pictures {
			try await screen.expect(picture, from: 6, compressor.compressWithLength(picture.data(of: bgrx)))
		}
	}

	func testCompressedTiles() async throws {
		let screen = try Screen()
		let compressor = Compressor()
		var kinds = Set<UInt8>()

		for picture in pictures {
			for kind in TileKind.allCases {
				let tiles = zrle(picture, preferring: kind, kinds: &kinds)

				try await screen.expect(picture, from: 16, compressor.compressWithLength(tiles))
			}
		}

		// Raw pixels, one color, palettes with an index of 1, 2 and 4 bits, and runs without and with a palette.
		XCTAssertTrue(kinds.isSuperset(of: [ 0, 1, 2, 3, 11, 128, 130, 131, 139, 168 ]), "\(kinds.sorted())")
	}

	func testTight() async throws {
		let screen = try Screen()
		var compressors = (0..<4).map { _ in Compressor() }

		func pixels(_ picture: Picture) -> Data { picture.data(of: rgb) }

		for picture in pictures {
			// Without and with the name of the filter.
			try await screen.expect(picture, from: 7, [ 0 ] + tight(pixels(picture), compressors[0]))
			try await screen.expect(picture, from: 7, [ 0x70, 0 ] + tight(pixels(picture), compressors[3]))
			try await screen.expect(picture, from: 7, [ 0x60, 2 ] + tight(differences(in: picture), compressors[2]))
		}

		// Some tiles have two colors, which take a bit per pixel, and others more.
		for tile in window.tiles(of: 50) where (2...256).contains(tile.picture.palette.count) {
			let palette = tile.picture.palette
			let indices = palette.count == 2
				? tile.picture.packedIndices(bits: 1)
				: Data(tile.picture.indices.map(UInt8.init))

			try await screen.expect(tile.picture, from: 7,
									[ 0x50, 1, UInt8(palette.count - 1) ] + palette.flatMap(rgb) + tight(indices, compressors[1]))
		}

		// The server starts from the beginning with the first two.
		compressors[0] = Compressor()
		compressors[1] = Compressor()
		try await screen.expect(photo, from: 7, [ 0x03 ] + tight(pixels(photo), compressors[0]))

		let small = photo.part(x: 3, y: 3, width: 3, height: 1)

		try await screen.expect(small, from: 7, [ 0 ] + pixels(small))

		let plain = Picture(width: 90, height: 70) { _, _ in 0x20_40_60 }

		try await screen.expect(plain, from: 7, Data([ 0x80 ] + rgb(0x20_40_60)))
	}

	func testTightPhoto() async throws {
		let screen = try Screen()
		// A color for each quarter, so that it can't be upside down or mirrored.
		let quarters = Picture(width: 90, height: 70) { x, y in
			[ 0xC8_64_32, 0x32_64_C8, 0x40_A0_40, 0xA0_A0_A0 ][(x < 45 ? 0 : 1) + (y < 35 ? 0 : 2)]
		}
		let photo = try jpeg(quarters)

		try await screen.draw(quarters, x: 4, y: 6, encoding: 7, content: [ 0x90 ] + compactLength(photo.count) + photo)

		let shown = screen.shown(x: 4, y: 6, width: 90, height: 70)

		// The format mixes colors that are up to 16 pixels apart.
		for y in 0..<70 where abs(y - 35) > 16 {
			for x in 0..<90 where abs(x - 45) > 16 {
				for (shown, sent) in zip(rgb(shown[x, y]), rgb(quarters[x, y])) {
					XCTAssertEqual(Double(shown), Double(sent), accuracy: 4, "\(x), \(y)")
				}
			}
		}
	}
}

// MARK: - The client

/// A client that gets its pictures without a network.
private final class Screen {
	private let connection: VNCConnection
	private let framebuffer: VNCFramebuffer
	private(set) var last = (x: 0, y: 0)

	init() throws {
		connection = VNCConnection(settings: .init(isDebugLoggingEnabled: false,
												   hostname: "",
												   port: 1,
												   isShared: true,
												   isScalingEnabled: false,
												   useDisplayLink: false,
												   inputMode: .none,
												   isClipboardRedirectionEnabled: false,
												   colorDepth: .depth24Bit,
												   frameEncodings: .default))
		framebuffer = try VNCFramebuffer(logger: connection.logger,
										 size: .init(width: 300, height: 220),
										 screens: [],
										 pixelFormat: .init(depth: 24),
										 allocator: nil)
		framebuffer.delegate = connection
		connection.framebuffer = framebuffer
	}

	/// `size` is a picture as large as the rectangle.
	func draw(_ size: Picture, x: Int, y: Int, encoding: Int, content: Data, line: UInt = #line) async throws {
		let script = Script(data: [ 0 ] + words(1, x, y, size.width, size.height, 0, encoding) + content)

		_ = try await VNCProtocol.FramebufferUpdate.receive(connection: script,
															framebuffer: framebuffer,
															encodings: connection.encodings,
															logger: connection.logger) { _ in }
		XCTAssertEqual(script.rest.count, 0, "Not all of it was read", line: line)
		last = (x, y)
	}

	/// Draws the picture from what the server says, and compares every pixel. The place
	/// is in the middle of a tile, and what is around it has to stay.
	func expect(_ picture: Picture, x: Int = 21, y: Int = 13,
				from encoding: Int, _ content: Data, line: UInt = #line) async throws {
		let before = shown(x: 0, y: 0, width: 300, height: 220)

		try await draw(picture, x: x, y: y, encoding: encoding, content: content, line: line)

		let after = shown(x: 0, y: 0, width: 300, height: 220)
		let wrong = after.colors.indices.filter { index in
			let column = index % 300 - x
			let row = index / 300 - y
			let isInside = (0..<picture.width).contains(column) && (0..<picture.height).contains(row)

			return after.colors[index] != (isInside ? picture[column, row] : before.colors[index])
		}

		XCTAssertEqual(wrong.count, 0, "Encoding \(encoding): the first is \(wrong.first.map { ($0 % 300 - x, $0 / 300 - y) } ?? (0, 0))",
					   line: line)
	}

	func shown(x: Int, y: Int, width: Int, height: Int) -> Picture {
		.init(width: width, height: height) { column, row in
			let pixel = framebuffer.surfaceAddress + (y + row) * framebuffer.destinationProperties.bytesPerRow + (x + column) * 4

			return (0..<3).reduce(0) { $0 | Int(pixel.load(fromByteOffset: $1, as: UInt8.self)) << ($1 * 8) }
		}
	}
}

// MARK: - The server

/// Each color is 0xRRGGBB.
private struct Picture {
	let width: Int
	let height: Int
	let colors: [Int]

	init(width: Int, height: Int, color: (_ x: Int, _ y: Int) -> Int) {
		self.width = width
		self.height = height
		self.colors = (0..<width * height).map { color($0 % width, $0 / width) }
	}

	subscript(x: Int, y: Int) -> Int { colors[y * width + x] }

	func data(of pixel: (Int) -> [UInt8]) -> Data { Data(colors.flatMap(pixel)) }

	func part(x: Int, y: Int, width: Int, height: Int) -> Picture {
		.init(width: width, height: height) { self[x + $0, y + $1] }
	}

	func tiles(of size: Int) -> [(x: Int, y: Int, picture: Picture)] {
		stride(from: 0, to: height, by: size).flatMap { y in
			stride(from: 0, to: width, by: size).map { x in
				(x, y, part(x: x, y: y, width: min(size, width - x), height: min(size, height - y)))
			}
		}
	}

	/// The colors, in the order in which they first come.
	var palette: [Int] {
		var known = Set<Int>()

		return colors.filter { known.insert($0).inserted }
	}

	/// Of each pixel, in the palette.
	var indices: [Int] {
		let numbers = Dictionary(uniqueKeysWithValues: palette.enumerated().map { ($1, $0) })

		return colors.map { numbers[$0]! }
	}

	/// The first pixel is in the highest bits, and each row starts with a new byte.
	func packedIndices(bits: Int) -> Data {
		let indices = indices
		var bytes = Data()

		for y in 0..<height {
			var row = [UInt8](repeating: 0, count: (width * bits + 7) / 8)

			for x in 0..<width {
				row[x * bits / 8] |= UInt8(indices[y * width + x] << (8 - bits - x * bits % 8))
			}

			bytes += row
		}

		return bytes
	}

	/// How often each color comes in a row, going on in the next line.
	var runs: [(color: Int, length: Int)] {
		colors.reduce(into: []) { runs, color in
			if runs.last?.color == color {
				runs[runs.count - 1].length += 1
			} else {
				runs.append((color, 1))
			}
		}
	}

	/// Rectangles of a single color that make up the picture.
	var areas: [(x: Int, y: Int, width: Int, height: Int, color: Int)] {
		var isCovered = [Bool](repeating: false, count: colors.count)
		var areas = [(x: Int, y: Int, width: Int, height: Int, color: Int)]()

		for y in 0..<height {
			for x in 0..<width where !isCovered[y * width + x] {
				let color = self[x, y]
				var right = x + 1
				var bottom = y + 1

				func isFree(_ x: Int, _ y: Int) -> Bool { !isCovered[y * width + x] && self[x, y] == color }

				while right < width, isFree(right, y) { right += 1 }
				while bottom < height, (x..<right).allSatisfy({ isFree($0, bottom) }) { bottom += 1 }

				for row in y..<bottom {
					for column in x..<right { isCovered[row * width + column] = true }
				}

				areas.append((x, y, right - x, bottom - y, color))
			}
		}

		return areas
	}
}

private func bgr(_ color: Int) -> [UInt8] { [ 0, 8, 16 ].map { UInt8(color >> $0 & 0xFF) } }
private func bgrx(_ color: Int) -> [UInt8] { bgr(color) + [ 0 ] }
private func rgb(_ color: Int) -> [UInt8] { bgr(color).reversed() }

private enum TileKind: CaseIterable {
	case raw, palette, runs, paletteRuns
}

private extension EncodingTests {
	/// - Parameter kinds: Gets the byte that each tile starts with.
	func hextile(_ picture: Picture, kinds: inout Set<UInt8>) -> Data {
		var content = Data()
		// What the client still knows from the tile before.
		var background: Int?
		var foreground: Int?

		for (_, _, tile) in picture.tiles(of: 16) {
			let palette = tile.palette
			let areas = tile.areas.filter { $0.color != palette[0] }
			var kind: UInt8 = 0
			var tileContent = Data()

			if areas.count > 100 {
				kind = 1
				tileContent = tile.data(of: bgrx)
				background = nil
				foreground = nil
			} else {
				if background != palette[0] {
					kind |= 2
					tileContent += bgrx(palette[0])
					background = palette[0]
				}
				if palette.count == 2, foreground != palette[1] {
					kind |= 4
					tileContent += bgrx(palette[1])
					foreground = palette[1]
				}
				if !areas.isEmpty {
					kind |= 8
					tileContent.append(UInt8(areas.count))
				}
				if palette.count > 2 {
					kind |= 16
					foreground = nil
				}
				for area in areas {
					tileContent += palette.count > 2 ? bgrx(area.color) : []
					tileContent += [ UInt8(area.x << 4 | area.y), UInt8((area.width - 1) << 4 | (area.height - 1)) ]
				}
			}

			kinds.insert(kind)
			content += [ kind ] + tileContent
		}

		return content
	}

	/// - Parameter preferredKind: Used for the tiles that allow it. The others are sent as they are.
	/// - Parameter kinds: Gets the byte that each tile starts with.
	func zrle(_ picture: Picture, preferring preferredKind: TileKind, kinds: inout Set<UInt8>) -> Data {
		func length(_ length: Int) -> [UInt8] {
			[UInt8](repeating: 255, count: (length - 1) / 255) + [ UInt8((length - 1) % 255) ]
		}

		var content = Data()

		for (_, _, tile) in picture.tiles(of: 64) {
			let palette = tile.palette
			let kind: Int
			let tileContent: Data

			switch (preferredKind, palette.count) {
				case (.palette, 1):
					kind = 1
					tileContent = Data(bgr(palette[0]))
				case (.palette, 2...16):
					kind = palette.count
					tileContent = Data(palette.flatMap(bgr))
						+ tile.packedIndices(bits: palette.count == 2 ? 1 : palette.count <= 4 ? 2 : 4)
				case (.runs, _):
					kind = 128
					tileContent = Data(tile.runs.flatMap { bgr($0.color) + length($0.length) })
				case (.paletteRuns, 2...127):
					kind = 128 + palette.count
					tileContent = Data(palette.flatMap(bgr)) + tile.runs.flatMap { run -> [UInt8] in
						let index = UInt8(palette.firstIndex(of: run.color)!)

						return run.length == 1 ? [ index ] : [ index | 128 ] + length(run.length)
					}
				default:
					kind = 0
					tileContent = tile.data(of: bgr)
			}

			kinds.insert(UInt8(kind))
			content += [ UInt8(kind) ] + tileContent
		}

		return content
	}

	/// What Tight adds to compressed data. Little data stays as it is.
	func tight(_ data: Data, _ compressor: Compressor) -> Data {
		guard data.count >= 12 else { return data }

		let compressed = compressor.compress(data)

		return compactLength(compressed.count) + compressed
	}

	func compactLength(_ length: Int) -> Data {
		if length < 1 << 7 { return Data([ UInt8(length) ]) }
		if length < 1 << 14 { return Data([ UInt8(length & 0x7F | 0x80), UInt8(length >> 7) ]) }

		return Data([ UInt8(length & 0x7F | 0x80), UInt8(length >> 7 & 0x7F | 0x80), UInt8(length >> 14) ])
	}

	/// Between each pixel and what its neighbors let expect, for Tight's gradient filter.
	func differences(in picture: Picture) -> Data {
		var bytes = Data()

		func level(_ x: Int, _ y: Int, _ channel: Int) -> Int {
			x < 0 || y < 0 ? 0 : Int(rgb(picture[x, y])[channel])
		}

		for y in 0..<picture.height {
			for x in 0..<picture.width {
				for channel in 0..<3 {
					let expected = level(x - 1, y, channel) + level(x, y - 1, channel) - level(x - 1, y - 1, channel)

					bytes.append(UInt8(truncatingIfNeeded: level(x, y, channel) - min(max(expected, 0), 255)))
				}
			}
		}

		return bytes
	}

	func jpeg(_ picture: Picture) throws -> Data {
		let provider = try XCTUnwrap(CGDataProvider(data: picture.data(of: rgb) as CFData))
		let image = try XCTUnwrap(CGImage(width: picture.width, height: picture.height,
										  bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: picture.width * 3,
										  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: [],
										  provider: provider, decode: nil, shouldInterpolate: false,
										  intent: .defaultIntent))
		let data = NSMutableData()
		let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))

		CGImageDestinationAddImage(destination, image, nil)
		XCTAssertTrue(CGImageDestinationFinalize(destination))

		return data as Data
	}
}
