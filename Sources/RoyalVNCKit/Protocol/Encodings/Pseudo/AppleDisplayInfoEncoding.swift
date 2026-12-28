#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// The displays of a Mac.
struct AppleDisplayList: Equatable {
	enum Shown: Equatable {
		case all
		case one(id: UInt32)
		/// The older version of the list doesn't tell.
		case unknown
	}

	/// Of the whole picture, whether it shows one display or all of them.
	let size: VNCSize
	let displays: [VNCDisplay]
	let shown: Shown
}

extension VNCProtocol {
	/// A Mac sends its list of displays whenever the size of the picture or the
	/// choice of the display changes, instead of a Desktop Size. It then forgets
	/// that it has been asked for a picture.
	///
	/// Apple doesn't document either version of the list. This is what the server
	/// of macOS 27 sends. It sends the second version if the client supports both.
	struct AppleDisplayInfoEncoding: VNCReceivablePseudoEncoding {
		let encodingType = VNCPseudoEncodingType.appleDisplayInfo.rawValue
	}

	struct AppleDisplayInfo2Encoding: VNCReceivablePseudoEncoding {
		let encodingType = VNCPseudoEncodingType.appleDisplayInfo2.rawValue
	}
}

extension VNCProtocol.AppleDisplayInfoEncoding {
	private static let displayLength = 28

	func receive(_ rectangle: VNCProtocol.Rectangle,
				 framebuffer: VNCFramebuffer,
				 connection: NetworkConnectionReading,
				 logger: VNCLogger) async throws {
		// The size without scaling and some flags
		try await connection.readPadding(length: 8)

		let count = Int(try await connection.readUInt16())
		var displays = [VNCDisplay]()

		for index in 0..<count {
			let data = [UInt8](try await connection.readBuffered(length: Self.displayLength))

			// This version doesn't say where the displays are. The main one is the first.
			displays.append(.init(id: data.uint32(at: 0),
								  x: 0,
								  y: 0,
								  width: Int(data.uint16(at: 4)),
								  height: Int(data.uint16(at: 6)),
								  isMain: index == 0))
		}

		framebuffer.updateDisplays(.init(size: rectangle.region.size,
										 displays: displays,
										 shown: .unknown))
	}
}

extension VNCProtocol.AppleDisplayInfo2Encoding {
	private static let headerLength = 20
	private static let displayLength = 56
	private static let allDisplays = UInt32.max

	func receive(_ rectangle: VNCProtocol.Rectangle,
				 framebuffer: VNCFramebuffer,
				 connection: NetworkConnectionReading,
				 logger: VNCLogger) async throws {
		let length = Int(try await connection.readUInt16())
		let data = [UInt8](try await connection.readBuffered(length: length))

		guard data.count >= Self.headerLength else {
			throw VNCError.protocol(.invalidData)
		}

		// Before these: the version, and the size of all displays in points.
		let size = VNCSize(width: data.uint16(at: 6), height: data.uint16(at: 8))
		let shownID = data.uint32(at: 10)
		let count = Int(data.uint16(at: 18))

		guard data.count >= Self.headerLength + count * Self.displayLength else {
			throw VNCError.protocol(.invalidData)
		}

		let displays = (0..<count).map { index in
			let start = Self.headerLength + index * Self.displayLength
			// Top, left, bottom and right in pixels. In points, too, right before.
			let edges = (0..<4).map { Int(Int16(bitPattern: data.uint16(at: start + 28 + $0 * 2))) }

			return VNCDisplay(id: data.uint32(at: start + 16),
							  x: edges[1],
							  y: edges[0],
							  width: edges[3] - edges[1],
							  height: edges[2] - edges[0],
							  isMain: data.uint32(at: start + 36) & 1 != 0)
		}

		framebuffer.updateDisplays(.init(size: size,
										 displays: displays,
										 shown: shownID == Self.allDisplays ? .all : .one(id: shownID)))
	}
}

private extension [UInt8] {
	func uint16(at offset: Int) -> UInt16 {
		UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
	}

	func uint32(at offset: Int) -> UInt32 {
		UInt32(uint16(at: offset)) << 16 | UInt32(uint16(at: offset + 2))
	}
}
