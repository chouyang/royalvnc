import Foundation
@testable import RoyalVNCKit
import XCTest

/// Whatever a server sends, the app has to survive it.
final class DamagedDataTests: XCTestCase {
	private let picture = Desktop(width: 300, height: 200, seed: 1)

	// MARK: - Things that end the connection

	func testRectanglesFarOutsideTheDesktop() throws {
		for encoding in [ 0, 1, 2, 4, 5, 6, 7, 16 ] {
			try expectInvalidData(from: rectangle(x: 0xFFF0, y: 0xFFF0, width: 0xFFFF, height: 0xFFFF, encoding: encoding))
		}
	}

	func testPartsOutsideTheirRectangle() throws {
		let pixel = Data([ 1, 2, 3, 4 ])

		try expectInvalidData(from: rectangle(x: 10, y: 10, width: 20, height: 20, encoding: 2)
			+ words(0, 1) + pixel + pixel + words(0xFFFF, 0xFFFF, 1, 1))
		try expectInvalidData(from: rectangle(x: 10, y: 10, width: 20, height: 20, encoding: 4)
			+ words(0, 1) + pixel + pixel + [ 255, 255, 1, 1 ])
	}

	func testPaletteWithTooFewColors() throws {
		// Three colors, and two bits for each pixel that can also name a fourth.
		let tile = Data([ 3 ] + [UInt8](repeating: 9, count: 9) + [UInt8](repeating: 0xFF, count: 16))

		guard case .protocol(.zrlePaletteIndexOverflow(paletteIndex: 3, paletteSize: 3)) = try errorAfter(
			rectangle(x: 0, y: 0, width: 8, height: 8, encoding: 16) + Compressor().compressWithLength(tile)
		) as? VNCError else { return XCTFail("Another error") }
	}

	func testTileThatStopsInTheMiddle() throws {
		guard case .protocol(.noData) = try errorAfter(
			rectangle(x: 0, y: 0, width: 8, height: 8, encoding: 16) + Compressor().compressWithLength(Data([ 0, 1, 2, 3 ]))
		) as? VNCError else { return XCTFail("Another error") }
	}

	func testHugePointer() throws {
		try expectInvalidData(from: rectangle(x: 0, y: 0, width: 0xFFFF, height: 0xFFFF, encoding: -239))
	}

	func testHugeDesktop() throws {
		guard case .protocol(.unsupportedDesktopSize(width: 0xFFFF, height: 0xFFFF)) = try errorAfter(
			rectangle(x: 0, y: 0, width: 0xFFFF, height: 0xFFFF, encoding: -223)
		) as? VNCError else { return XCTFail("Another error") }
	}

	// MARK: - Things that don't

	func testRectanglesThatDoNotFitAreSkipped() throws {
		let session = try startSession(quality: nil, isMac: false)
		let outside = Desktop(width: 40, height: 40, seed: 5)
		var update = try session.server.update(showing: outside)

		// The position of the rectangle is right after the header.
		update.replaceSubrange(4..<8, with: words(290, 190))
		session.server.send(update)
		try expectWorking(session)
	}

	func testMessagesThatNobodyNeedsAreSkipped() throws {
		let session = try startSession(quality: nil, isMac: false)
		let text = Data(repeating: 0x61, count: 300_000)

		// A clipboard, one of the extended kind, and colors that don't start with the first.
		session.server.send(Data([ 3, 0, 0, 0 ]) + words(text.count >> 16, text.count & 0xFFFF) + text)
		session.server.send(Data([ 3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xF6 ]) + Data(repeating: 7, count: 10))
		session.server.send(Data([ 1, 0 ]) + words(16, 2) + words(1, 2, 3, 4, 5, 6))
		try expectWorking(session)
	}

	/// For example while a computer has no display.
	func testDesktopThatIsGoneForAWhile() throws {
		let session = try startSession(quality: nil, isMac: false)
		let server = session.server
		let whole = FakeServer.Message.request(incremental: false, width: 300, height: 200)

		try expectWorking(session)
		server.send(server.resize(width: 0, height: 0))
		_ = try server.nextMessage()
		server.send(server.resize(width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), whole)
		XCTAssertEqual(session.user.newFramebuffers, 1)
		try expectWorking(session)
	}

	func testPointerStaysOnTheDesktop() throws {
		let session = try startSession(quality: nil, isMac: false)

		session.connection.mouseMove(x: 300, y: 5000)
		XCTAssertEqual(try session.server.nextMessage(), .pointer(buttons: 0, x: 299, y: 199))
	}

	/// The third byte of a length has no mark, unlike the first two.
	func testLongTightRectangle() async throws {
		let encoding = VNCProtocol.TightEncoding()

		for (bytes, length) in [ ([ 0x7F ], 0x7F), ([ 0xFF, 0x7F ], 0x3FFF), ([ 0xFF, 0xFF, 0xFF ], 0x3FFFFF) ] as [([UInt8], Int)] {
			let read = try await encoding.readCompactLength(connection: Script(data: Data(bytes)),
															logger: VNCPrintLogger())

			XCTAssertEqual(read, length)
		}
	}

	// MARK: - Anything

	/// Rectangles of every kind with content that makes no sense.
	func testRandomPictures() async throws {
		let encodings = [ 0, 1, 2, 4, 5, 6, 7, 16, -223, -224, -239, -307, -308, 1101, 1105 ]
		var random = Random(state: 1)
		var errors = 0

		for _ in 0..<3000 {
			let connection = VNCConnection(settings: .init(isDebugLoggingEnabled: false,
														   hostname: "",
														   port: 1,
														   isShared: true,
														   isScalingEnabled: false,
														   useDisplayLink: false,
														   inputMode: .none,
														   isClipboardRedirectionEnabled: false,
														   colorDepth: .depth24Bit,
														   frameEncodings: .default))
			let framebuffer = try VNCFramebuffer(logger: connection.logger,
												 size: .init(width: 100, height: 70),
												 screens: [],
												 pixelFormat: .init(depth: 24),
												 allocator: nil)
			var message = Data([ 0 ]) + words(3)

			framebuffer.delegate = connection
			connection.framebuffer = framebuffer

			for _ in 0..<3 {
				let encoding = encodings.randomElement(using: &random)!
				let edges = (0..<4).map { _ in
					Bool.random(using: &random) ? Int.random(in: 0..<70, using: &random)
						: [ 0, 1, 64, 100, 16_384, 0xFFFF ].randomElement(using: &random)!
				}
				// Small numbers more often: they stand for counts and kinds.
				let content = Data((0..<Int.random(in: 0..<600, using: &random)).map { _ in
					UInt8.random(in: 0...(Int.random(in: 0..<4, using: &random) == 0 ? 255 : 4), using: &random)
				})
				let isCompressed = [ 6, 16 ].contains(encoding) && Int.random(in: 0..<5, using: &random) > 0

				message += rectangle(x: edges[0], y: edges[1], width: edges[2], height: edges[3], encoding: encoding).dropFirst(4)
				message += isCompressed ? Compressor().compressWithLength(content) : content
			}

			do {
				_ = try await VNCProtocol.FramebufferUpdate.receive(connection: Script(data: message),
																	framebuffer: framebuffer,
																	encodings: connection.encodings,
																	logger: connection.logger) { _ in }
			} catch {
				errors += 1
			}
		}

		XCTAssertGreaterThan(errors, 2000)
	}
}

private extension DamagedDataTests {
	/// An update with one rectangle, without its content.
	func rectangle(x: Int, y: Int, width: Int, height: Int, encoding: Int) -> Data {
		Data([ 0, 0, 0, 1 ]) + words(x, y, width, height, encoding >> 16, encoding)
	}

	func errorAfter(_ message: Data) throws -> Error? {
		let session = try startSession(quality: nil, isMac: false)
		let deadline = Date(timeIntervalSinceNow: 20)

		session.server.send(message)

		while session.user.error == nil, Date() < deadline { usleep(2000) }

		return session.user.error
	}

	func expectInvalidData(from message: Data, line: UInt = #line) throws {
		let error = try errorAfter(message)

		guard case .protocol(.invalidData) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))", line: line)
		}
	}

	func expectWorking(_ session: Session, line: UInt = #line) throws {
		session.server.useAskedFormat()
		session.server.send(try session.server.update(showing: picture))
		try session.expect(picture, line: line)
		XCTAssertNil(session.user.error, line: line)

		// Skips the requests so far.
		session.connection.mouseMove(x: 1, y: 1)
		while try session.server.nextMessage() != .pointer(buttons: 0, x: 1, y: 1) {}
	}
}

private struct Random: RandomNumberGenerator {
	var state: UInt64

	mutating func next() -> UInt64 {
		state = state &* 6364136223846793005 &+ 1442695040888963407

		return state ^ state >> 29
	}
}
