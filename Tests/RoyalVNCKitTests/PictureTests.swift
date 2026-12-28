import Foundation
@testable import RoyalVNCKit
import XCTest
import zlib

/// Plays the server step by step, with one compressed stream for the whole
/// connection, like a Mac.
final class PictureTests: XCTestCase {
	func testNextPictureIsRequestedWhileThisOneArrives() throws {
		let session = try startSession(quality: nil)
		let pixels = Desktop(width: 300, height: 200, seed: 1)
		let update = try session.server.update(showing: pixels)

		XCTAssertGreaterThan(update.count, 128 * 1024, "It has to arrive in several pieces")
		session.server.send(update.prefix(update.count / 2))
		XCTAssertEqual(try session.server.nextMessage(), .request(incremental: true, width: 300, height: 200))
		session.server.send(update.dropFirst(update.count / 2))
		try session.expect(pixels)
	}

	func testQualityChangesBetweenPictures() throws {
		let session = try startSession(quality: .balanced)
		let server = session.server

		func change(to quality: VNCConnection.PictureQuality, maximum: Int, seed: UInt64, isBetter: Bool) throws {
			let before = Desktop(width: 300, height: 200, seed: seed)

			session.connection.pictureQuality = quality
			server.send(try server.update(showing: before))
			XCTAssertEqual(try server.nextMessage(), .pixelFormat(bits: 32, maximum: maximum))
			XCTAssertEqual(try server.nextMessage(), .request(incremental: !isBetter, width: 300, height: 200))
			try session.expect(before)

			let after = Desktop(width: 300, height: 200, seed: seed + 100)

			server.useAskedFormat()
			server.send(try server.update(showing: after))
			XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
			try session.expect(after)
		}

		XCTAssertEqual(session.firstPixelFormat, .pixelFormat(bits: 32, maximum: 31))
		server.useAskedFormat()
		try change(to: .best, maximum: 255, seed: 1, isBetter: true)
		try change(to: .fast, maximum: 15, seed: 2, isBetter: false)
		try change(to: .balanced, maximum: 31, seed: 3, isBetter: true)
	}

	/// A Mac answers a single request with a picture for each display, and with
	/// one of the pointer. So some can still be on their way when the quality
	/// changes.
	func testPicturesFromBeforeAChangeOfQualityDoNoHarm() throws {
		let session = try startSession(quality: .balanced)
		let server = session.server

		server.useAskedFormat()

		for (index, quality) in [ VNCConnection.PictureQuality.best, .fast, .balanced, .best, .balanced, .fast ].enumerated() {
			let picture = Desktop(width: 300, height: 200, seed: UInt64(index + 10))

			session.connection.pictureQuality = quality
			server.send(try server.update(showing: picture))

			guard case .pixelFormat = try server.nextMessage() else { return XCTFail("No new format") }
			guard case .request = try server.nextMessage() else { return XCTFail("No request") }

			// Late, and still in the old format.
			server.send(try server.update(showing: picture))
			XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200), "\(quality)")
			server.send(server.cursor(width: 3, height: 2, mask: [ 0xE0, 0xE0 ]))
			XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))

			server.useAskedFormat()
			server.send(server.cursor(width: 3, height: 2, mask: [ 0xE0, 0xE0 ]))
			XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
			server.send(try server.update(showing: picture))
			XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
			try session.expect(picture)
			XCTAssertNil(session.user.error)
		}
	}

	func testResizedDesktopIsRequestedAsAWhole() throws {
		let session = try startSession(quality: nil)
		let pixels = Desktop(width: 400, height: 120, seed: 4)

		// A request for the old size, too, could be answered with two pictures.
		session.server.send(session.server.resize(width: 400, height: 120))
		XCTAssertEqual(try session.server.nextMessage(), .request(incremental: false, width: 400, height: 120))
		session.server.send(try session.server.update(showing: pixels))
		XCTAssertEqual(try session.server.nextMessage(), .request(incremental: true, width: 400, height: 120))
		try session.expect(pixels)
	}

	/// A pointer image comes in the same colors as the pictures.
	func testPointerIsDrawnWithFewerColors() throws {
		let session = try startSession(quality: .balanced)

		session.server.useAskedFormat()
		session.server.send(session.server.cursor(width: 2, height: 1, mask: [ 0xC0 ]))
		XCTAssertEqual(try session.server.nextMessage(), .request(incremental: true, width: 300, height: 200))

		let deadline = Date(timeIntervalSinceNow: 5)

		while session.user.cursor == nil, Date() < deadline { usleep(5000) }

		let cursor = try XCTUnwrap(session.user.cursor)

		XCTAssertEqual(cursor.size.width, 2)
		XCTAssertEqual([UInt8](cursor.imageData), [ 255, 0, 0, 255, 255, 255, 255, 255 ], "Red, white")
	}

	/// Its decoder can't do fewer colors, which a session may change to at any time.
	func testMacIsNotAskedForAnEncodingWithoutFewerColors() throws {
		let session = try startSession(quality: .best)

		XCTAssertTrue(session.firstEncodings.contains(6))
		XCTAssertFalse(session.firstEncodings.contains(16))
	}

	func testOtherServersCompressMoreInsteadOfDroppingColors() throws {
		let session = try startSession(quality: .best, isMac: false)
		let server = session.server
		let jpegLevels = -32 ... -23

		XCTAssertEqual(session.firstPixelFormat, .pixelFormat(bits: 32, maximum: 255))
		XCTAssertTrue(session.firstEncodings.contains(7))
		XCTAssertFalse(session.firstEncodings.contains(where: jpegLevels.contains), "The best quality has no loss")

		session.connection.pictureQuality = .fast
		server.send(try server.update(showing: Desktop(width: 300, height: 200, seed: 5)))

		guard case .encodings(let encodings) = try server.nextMessage() else { return XCTFail("No new encodings") }

		XCTAssertEqual(encodings.filter(jpegLevels.contains), [ -30 ])
		XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
	}

	func testWheelStepsForAMacAreReleasedOnce() throws {
		for isMac in [ true, false ] {
			let session = try startSession(quality: nil, isMac: isMac)

			session.connection.mouseWheel(.down, x: 7, y: 9, steps: 3)

			let expected = isMac ? [ 16, 16, 16, 0 ] : [ 16, 0, 16, 0, 16, 0 ]

			for buttons in expected {
				XCTAssertEqual(try session.server.nextMessage(), .pointer(buttons: buttons, x: 7, y: 9))
			}
		}
	}
}

final class AdaptivePictureQualityTests: XCTestCase {
	private var time = 100.0

	/// The level after pictures of this kind have arrived for a while.
	private func watch(_ quality: inout AdaptivePictureQuality,
					   for seconds: Double,
					   pictureTakes pictureSeconds: Double,
					   share: Double = 1) -> PictureQualityLevel {
		let end = time + seconds

		while time < end {
			time += max(pictureSeconds, 0.05)
			quality.pictureArrived(after: pictureSeconds, showing: share, at: time)
		}

		return quality.level
	}

	func testFastNetworkGetsAllColors() {
		var quality = AdaptivePictureQuality()

		XCTAssertEqual(watch(&quality, for: 2, pictureTakes: 0.01), .balanced)
		XCTAssertEqual(watch(&quality, for: 2, pictureTakes: 0.01), .best)
	}

	func testSlowNetworkGetsFewerColorsAtOnce() {
		var quality = AdaptivePictureQuality()

		quality.pictureArrived(after: 0.2, showing: 1, at: time)
		XCTAssertEqual(quality.level, .balanced, "One slow picture may be a coincidence")
		quality.pictureArrived(after: 0.2, showing: 1, at: time + 0.2)
		XCTAssertEqual(quality.level, .fast)

		var verySlow = AdaptivePictureQuality()

		verySlow.pictureArrived(after: 1.5, showing: 1, at: time)
		XCTAssertEqual(verySlow.level, .fast, "Nobody should wait for a second one of these")
	}

	func testSmallChangesDoNotHideHowLongTheWholeScreenTakes() {
		var quality = AdaptivePictureQuality()

		quality.pictureArrived(after: 0.3, showing: 1, at: time)
		XCTAssertEqual(watch(&quality, for: 20, pictureTakes: 0.005, share: 0.01), .balanced,
					   "All colors would take more than a second to arrive")
	}

	func testGivesUpOnALevelThatKeepsBeingTooMuch() {
		var quality = AdaptivePictureQuality()
		var raises = 0

		// All colors are too slow whenever the whole screen changes.
		for _ in 0..<20 {
			let before = quality.level

			if watch(&quality, for: 5, pictureTakes: 0.01) == .best, before != .best { raises += 1 }
			_ = watch(&quality, for: 1, pictureTakes: quality.level == .best ? 0.2 : 0.05)
		}

		XCTAssertGreaterThan(raises, 0)
		XCTAssertLessThan(raises, 5)
	}

	func testTheRefreshAfterARaiseDoesNotCount() {
		var quality = AdaptivePictureQuality()

		while quality.level != .best, time < 110 {
			_ = watch(&quality, for: 0.05, pictureTakes: 0.01)
		}

		time += 0.4
		quality.pictureArrived(after: 0.4, showing: 1, at: time)
		time += 0.2
		quality.pictureArrived(after: 0.2, showing: 0.5, at: time)
		XCTAssertEqual(quality.level, .best)
	}
}

// MARK: - Helpers
private struct Desktop {
	let width: Int
	let height: Int
	/// Blue, green, red for each pixel.
	let colors: [UInt8]

	init(width: Int, height: Int, seed: UInt64) {
		var state = seed &* 0x9E37_79B9_7F4A_7C15

		self.width = width
		self.height = height
		self.colors = (0..<width * height * 3).map { index in
			state = state &* 6364136223846793005 &+ 1442695040888963407

			// Some of the darkest and brightest values, too.
			return index % 11 == 0 ? 255 : index % 13 == 0 ? 0 : UInt8(truncatingIfNeeded: state >> 33)
		}
	}

	/// The color as sent with `maximum` shades, scaled the way a Mac does.
	func level(_ index: Int, maximum: Int) -> Int {
		(Int(colors[index]) * maximum + 127) / 255
	}
}

private struct Session {
	let connection: VNCConnection
	let user: Spectator
	let server: FakeServer
	let firstPixelFormat: FakeServer.Message
	let firstEncodings: [Int]

	/// Waits until the screen shows exactly this.
	func expect(_ desktop: Desktop, file: StaticString = #filePath, line: UInt = #line) throws {
		let deadline = Date(timeIntervalSinceNow: 5)

		while !shows(desktop) {
			guard Date() < deadline else {
				return XCTFail("The screen shows something else", file: file, line: line)
			}

			usleep(5000)
		}
	}

	private func shows(_ desktop: Desktop) -> Bool {
		guard let framebuffer = connection.framebuffer,
			  Int(framebuffer.size.width) == desktop.width,
			  Int(framebuffer.size.height) == desktop.height else { return false }

		for y in 0..<desktop.height {
			let row = framebuffer.surfaceAddress + y * framebuffer.destinationProperties.bytesPerRow

			for x in 0..<desktop.width {
				guard row.load(fromByteOffset: x * 4 + 3, as: UInt8.self) == 255 else { return false }

				for channel in 0..<3 {
					let level = desktop.level((y * desktop.width + x) * 3 + channel, maximum: server.maximum)
					let expected = (Double(level) * 255 / Double(server.maximum)).rounded()

					guard Double(row.load(fromByteOffset: x * 4 + channel, as: UInt8.self)) == expected else { return false }
				}
			}
		}

		return true
	}
}

private extension PictureTests {
	/// A session whose first picture has been requested but not sent.
	func startSession(quality: VNCConnection.PictureQuality?, isMac: Bool = true) throws -> Session {
		let server = try FakeServer()
		let settings = VNCConnection.Settings(isDebugLoggingEnabled: false,
											  hostname: "127.0.0.1",
											  port: server.port,
											  isShared: true,
											  isScalingEnabled: false,
											  useDisplayLink: false,
											  inputMode: .forwardKeyboardShortcutsIfNotInUseLocally,
											  isClipboardRedirectionEnabled: false,
											  colorDepth: .depth24Bit,
											  frameEncodings: .default)
		let connection = VNCConnection(settings: settings)
		let user = Spectator()

		connection.pictureQuality = quality
		connection.delegate = user
		connection.connect()
		addTeardownBlock { connection.disconnect() }

		try server.logIn(isMac: isMac, width: 300, height: 200)

		let pixelFormat = try server.nextMessage()

		guard case .encodings(let encodings) = try server.nextMessage() else { throw FakeServer.Failure.unexpectedMessage }

		XCTAssertEqual(try server.nextMessage(), .request(incremental: false, width: 300, height: 200))

		return .init(connection: connection,
					 user: user,
					 server: server,
					 firstPixelFormat: pixelFormat,
					 firstEncodings: encodings)
	}
}

private final class Spectator: NSObject, VNCConnectionDelegate {
	private(set) var cursor: VNCCursor?
	private(set) var error: Error?

	func connection(_ connection: VNCConnection, stateDidChange connectionState: VNCConnection.ConnectionState) {
		if let error = connectionState.error {
			self.error = error
			print("Disconnected: \(error.localizedDescription)")
		}
	}
	func connection(_ connection: VNCConnection,
					credentialFor authenticationType: VNCAuthenticationType,
					completion: @escaping (VNCCredential?) -> Void) { completion(nil) }
	func connection(_ connection: VNCConnection, didCreateFramebuffer framebuffer: VNCFramebuffer) {}
	func connection(_ connection: VNCConnection, didResizeFramebuffer framebuffer: VNCFramebuffer) {}
	func connection(_ connection: VNCConnection, didUpdateCursor cursor: VNCCursor) { self.cursor = cursor }
	func connection(_ connection: VNCConnection,
					didUpdateFramebuffer framebuffer: VNCFramebuffer,
					x: UInt16, y: UInt16,
					width: UInt16, height: UInt16) {}
}

private final class FakeServer {
	enum Failure: Error {
		case system(Int32)
		case noAnswer
		case unexpectedMessage
	}

	enum Message: Equatable {
		case pixelFormat(bits: Int, maximum: Int)
		case encodings([Int])
		case request(incremental: Bool, width: Int, height: Int)
		case pointer(buttons: Int, x: Int, y: Int)
	}

	let port: UInt16
	private let listener: Int32
	private var client: Int32 = -1
	private var stream = z_stream()
	private var format = Format()
	private var askedFormat = Format()

	/// Shades per color of what it sends.
	var maximum: Int { format.maximum }

	private struct Format {
		var bits = 32
		var maximum = 255
		/// Of blue, green, red.
		var shifts = [ 0, 8, 16 ]
	}

	init() throws {
		listener = socket(AF_INET, SOCK_STREAM, 0)

		var address = sockaddr_in()
		var length = socklen_t(MemoryLayout<sockaddr_in>.size)

		address.sin_family = sa_family_t(AF_INET)
		address.sin_addr.s_addr = inet_addr("127.0.0.1")

		let listener = listener
		let result = withUnsafeMutablePointer(to: &address) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				bind(listener, $0, length) | listen(listener, 1) | getsockname(listener, $0, &length)
			}
		}

		guard result == 0 else { throw Failure.system(errno) }

		port = UInt16(bigEndian: address.sin_port)
		setTimeout(of: listener)
		deflateInit_(&stream, 1, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
	}

	deinit {
		deflateEnd(&stream)
		if client >= 0 { close(client) }
		close(listener)
	}

	private func setTimeout(of socket: Int32) {
		var timeout = timeval(tv_sec: 5, tv_usec: 0)

		setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
	}

	func logIn(isMac: Bool, width: Int, height: Int) throws {
		client = accept(listener, nil, nil)

		guard client >= 0 else { throw Failure.noAnswer }

		var noSignal: Int32 = 1

		setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
		setTimeout(of: client)
		send(Data((isMac ? "RFB 003.889\n" : "RFB 003.008\n").utf8))
		_ = try receive(12)
		send(Data([ 1, 1 ]))
		_ = try receive(1)
		send(Data([ 0, 0, 0, 0 ]))
		_ = try receive(1)
		send(words(width, height) + Data([ 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0 ])
			+ Data([ 0, 0, 0, 4 ]) + Data("Test".utf8))
	}

	/// Sends pictures the way the client asked for last from now on.
	func useAskedFormat() {
		format = askedFormat
	}

	func nextMessage() throws -> Message {
		switch try receive(1)[0] {
			case 0:
				let asked = try receive(19)

				askedFormat = .init(bits: Int(asked[3]),
									maximum: word(asked, 7),
									shifts: asked[13...15].reversed().map(Int.init))

				return .pixelFormat(bits: askedFormat.bits, maximum: askedFormat.maximum)
			case 2:
				let count = word(try receive(3), 1)
				let types = try receive(count * 4)

				return .encodings((0..<count).map { index in
					Int(Int32(bitPattern: UInt32(word(types, index * 4)) << 16 | UInt32(word(types, index * 4 + 2))))
				})
			case 3:
				let request = try receive(9)

				return .request(incremental: request[0] == 1, width: word(request, 5), height: word(request, 7))
			case 5:
				let event = try receive(5)

				return .pointer(buttons: Int(event[0]), x: word(event, 1), y: word(event, 3))
			default:
				throw Failure.unexpectedMessage
		}
	}

	func update(showing desktop: Desktop) throws -> Data {
		var pixels = [UInt8]()

		pixels.reserveCapacity(desktop.width * desktop.height * format.bits / 8)

		for index in 0..<desktop.width * desktop.height {
			let value = (0..<3).reduce(0) { $0 | desktop.level(index * 3 + $1, maximum: maximum) << format.shifts[$1] }

			for byte in 0..<format.bits / 8 { pixels.append(UInt8(truncatingIfNeeded: value >> (byte * 8))) }
		}

		var compressed = [UInt8](repeating: 0, count: pixels.count + 65536)
		let capacity = compressed.count

		pixels.withUnsafeMutableBufferPointer { input in
			compressed.withUnsafeMutableBufferPointer { output in
				stream.next_in = input.baseAddress
				stream.avail_in = UInt32(input.count)
				stream.next_out = output.baseAddress
				stream.avail_out = UInt32(capacity)
				deflate(&stream, Z_SYNC_FLUSH)
			}
		}

		let count = capacity - Int(stream.avail_out)

		return Data([ 0, 0, 0, 1 ]) + words(0, 0, desktop.width, desktop.height, 0, 6, count >> 16, count & 0xFFFF)
			+ Data(compressed[..<count])
	}

	func resize(width: Int, height: Int) -> Data {
		Data([ 0, 0, 0, 1 ]) + words(0, 0, width, height, 0xFFFF, 0xFFFF & -223)
	}

	/// Red and white in turns.
	func cursor(width: Int, height: Int, mask: [UInt8]) -> Data {
		let red = maximum << format.shifts[2]
		let white = format.shifts.reduce(0) { $0 | maximum << $1 }
		let pixels = (0..<width * height).flatMap { index in
			(0..<format.bits / 8).map { UInt8(truncatingIfNeeded: (index % 2 == 0 ? red : white) >> ($0 * 8)) }
		}

		return Data([ 0, 0, 0, 1 ]) + words(0, 0, width, height, 0xFFFF, 0xFFFF & -239) + Data(pixels) + Data(mask)
	}

	func send(_ data: Data) {
		var rest = Data(data)

		while !rest.isEmpty {
			let sent = rest.withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, 0) }

			guard sent > 0 else { return }

			rest = Data(rest.dropFirst(sent))
		}
	}

	private func receive(_ count: Int) throws -> [UInt8] {
		var bytes = [UInt8](repeating: 0, count: count)

		guard count == 0 || recv(client, &bytes, count, MSG_WAITALL) == count else { throw Failure.noAnswer }

		return bytes
	}

	private func word(_ bytes: [UInt8], _ offset: Int) -> Int {
		Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
	}

	private func words(_ values: Int...) -> Data {
		Data(values.flatMap { [ UInt8($0 >> 8 & 0xFF), UInt8($0 & 0xFF) ] })
	}
}
