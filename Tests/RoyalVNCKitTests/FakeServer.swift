import Foundation
@testable import RoyalVNCKit
import XCTest
import zlib

struct Desktop {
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

struct Session {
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

extension XCTestCase {
	/// A session whose first picture has been requested but not sent.
	///
	/// - Parameter version: Of the protocol that the server speaks.
	/// - Parameter setUp: Called before connecting.
	/// - Parameter firstDisplay: The display that a Mac should be asked for right away.
	func startSession(quality: VNCConnection.PictureQuality?,
					  isMac: Bool = true,
					  version: String? = nil,
					  firstDisplay: Int? = nil,
					  setUp: (VNCConnection) -> Void = { _ in }) throws -> Session {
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
		setUp(connection)
		connection.connect()
		addTeardownBlock { connection.disconnect() }

		try server.logIn(version: version ?? (isMac ? "003.889" : "003.008"), width: 300, height: 200)

		let pixelFormat = try server.nextMessage()

		guard case .encodings(let encodings) = try server.nextMessage() else { throw FakeServer.Failure.unexpectedMessage }

		if let firstDisplay {
			XCTAssertEqual(try server.nextMessage(), .display(firstDisplay))
		}

		XCTAssertEqual(try server.nextMessage(), .request(incremental: false, width: 300, height: 200))

		return .init(connection: connection,
					 user: user,
					 server: server,
					 firstPixelFormat: pixelFormat,
					 firstEncodings: encodings)
	}
}

final class Spectator: NSObject, VNCConnectionDelegate {
	private(set) var cursor: VNCCursor?
	private(set) var error: Error?
	private(set) var newFramebuffers = 0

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
	func connection(_ connection: VNCConnection, didResizeFramebuffer framebuffer: VNCFramebuffer) { newFramebuffers += 1 }
	func connection(_ connection: VNCConnection, didUpdateCursor cursor: VNCCursor) { self.cursor = cursor }
	func connection(_ connection: VNCConnection,
					didUpdateFramebuffer framebuffer: VNCFramebuffer,
					x: UInt16, y: UInt16,
					width: UInt16, height: UInt16) {}
}

final class FakeServer {
	enum Failure: Error {
		case system(Int32)
		case noAnswer
		case unexpectedMessage
	}

	enum Message: Equatable {
		case pixelFormat(bits: Int, maximum: Int)
		case encodings([Int])
		case request(incremental: Bool, x: Int = 0, y: Int = 0, width: Int, height: Int)
		case display(Int)
		case pointer(buttons: Int, x: Int, y: Int)
	}

	let port: UInt16
	private let listener: Int32
	private var client: Int32 = -1
	private let compressor = Compressor()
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
	}

	deinit {
		if client >= 0 { close(client) }
		close(listener)
	}

	private func setTimeout(of socket: Int32) {
		var timeout = timeval(tv_sec: 5, tv_usec: 0)

		setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
	}

	func logIn(version: String, width: Int, height: Int) throws {
		client = accept(listener, nil, nil)

		guard client >= 0 else { throw Failure.noAnswer }

		var noSignal: Int32 = 1

		setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
		setTimeout(of: client)
		send(Data("RFB \(version)\n".utf8))

		switch String(decoding: try receive(12), as: UTF8.self) {
			case "RFB 003.003\n":
				send(Data([ 0, 0, 0, 1 ]))
			case "RFB 003.007\n":
				send(Data([ 1, 1 ]))
				_ = try receive(1)
			case "RFB 003.008\n":
				send(Data([ 1, 1 ]))
				_ = try receive(1)
				send(Data([ 0, 0, 0, 0 ]))
			default:
				throw Failure.unexpectedMessage
		}

		guard try receive(1) == [ 1 ] else { throw Failure.unexpectedMessage }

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

				return .request(incremental: request[0] == 1,
								x: word(request, 1),
								y: word(request, 3),
								width: word(request, 5),
								height: word(request, 7))
			case 5:
				let event = try receive(5)

				return .pointer(buttons: Int(event[0]), x: word(event, 1), y: word(event, 3))
			case 13:
				let choice = try receive(7)

				guard choice[0] == 0 else { throw Failure.unexpectedMessage }

				return .display(word(choice, 3) << 16 | word(choice, 5))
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

		return Data([ 0, 0, 0, 1 ]) + words(0, 0, desktop.width, desktop.height, 0, 6)
			+ compressor.compressWithLength(Data(pixels))
	}

	func resize(width: Int, height: Int) -> Data {
		Data([ 0, 0, 0, 1 ]) + words(0, 0, width, height, 0xFFFF, 0xFFFF & -223)
	}

	/// The screens of a server that isn't a Mac.
	func screens(width: Int, height: Int, _ screens: [(id: Int, x: Int, y: Int, width: Int, height: Int)]) -> Data {
		screens.reduce(Data([ 0, 0, 0, 1 ]) + words(0, 0, width, height, 0xFFFF, 0xFFFF & -308)
						+ Data([ UInt8(screens.count), 0, 0, 0 ])) {
			$0 + words(0, $1.id, $1.x, $1.y, $1.width, $1.height, 0, 0)
		}
	}

	struct MacDisplay {
		let id: Int
		let x: Int
		let y: Int
		let width: Int
		let height: Int
		var isMain = false
	}

	/// The newer list of a Mac, copied from what the server of macOS 27 sends.
	func displays(_ displays: [MacDisplay], shown: Int?, width: Int, height: Int) -> Data {
		let list = words(5, width / 2, height / 2, width, height)
			+ (shown.map { words(0, $0) } ?? words(0xFFFF, 0xFFFF))
			+ words(0, 0x10, displays.count)

		return displays.reduce(Data([ 0, 0, 0, 1 ]) + words(0, 0, 0, 0, 0, 1105, list.count + displays.count * 56) + list) {
			let edges = [ $1.y, $1.x, $1.y + $1.height, $1.x + $1.width ]

			return $0 + words(0x4000, 0, 0, 0, 0x3FF0, 0, 0, 0, 0, $1.id)
				+ edges.map { words($0 / 2) }.joined()
				+ edges.map { words($0) }.joined()
				+ words(0, $1.isMain ? 1 : 0)
				+ Data([ 32, 32, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0 ])
		}
	}

	/// The list of older Macs. The main display comes first.
	func olderDisplays(_ displays: [MacDisplay], width: Int, height: Int) -> Data {
		displays.reduce(Data([ 0, 0, 0, 1 ]) + words(0, 0, width, height, 0, 1101, width, height, 0, 0x10, displays.count)) {
			$0 + words(0, $1.id, $1.width, $1.height, 0, 0)
				+ Data([ 32, 32, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0 ])
		}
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
}

/// Two bytes for each, the way the protocol sends numbers.
func words(_ values: Int...) -> Data {
	Data(values.flatMap { [ UInt8($0 >> 8 & 0xFF), UInt8($0 & 0xFF) ] })
}

/// Like a server's, it goes on where it stopped the last time.
final class Compressor {
	private var stream = z_stream()

	init() {
		deflateInit_(&stream, 1, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
	}

	deinit {
		deflateEnd(&stream)
	}

	func compress(_ data: Data) -> Data {
		var input = [UInt8](data)
		var output = [UInt8](repeating: 0, count: input.count + 65_536)
		let capacity = output.count

		input.withUnsafeMutableBufferPointer { input in
			output.withUnsafeMutableBufferPointer { output in
				stream.next_in = input.baseAddress
				stream.avail_in = UInt32(input.count)
				stream.next_out = output.baseAddress
				stream.avail_out = UInt32(capacity)
				deflate(&stream, Z_SYNC_FLUSH)
			}
		}

		return Data(output[..<(capacity - Int(stream.avail_out))])
	}

	func compressWithLength(_ data: Data) -> Data {
		let compressed = compress(data)

		return words(compressed.count >> 16, compressed.count) + compressed
	}
}

/// A connection that has received everything already.
final class Script: NetworkConnectionReading {
	private(set) var rest: Data

	init(data: Data) {
		rest = data
	}

	func read(minimumLength: Int, maximumLength: Int) async throws -> Data {
		guard rest.count >= minimumLength else { throw VNCError.connection(.closed) }

		let part = Data(rest.prefix(maximumLength))

		rest = rest.dropFirst(maximumLength)

		return part
	}
}
