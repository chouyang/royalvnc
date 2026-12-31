#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension VNCProtocol {
	struct Rectangle {
		let xPosition: UInt16
		let yPosition: UInt16

		let width: UInt16
		let height: UInt16

		let encodingType: Int32
	}
}

extension VNCProtocol.Rectangle {
	static func receive(connection: NetworkConnectionReading) async throws -> Self {
		let xPosition = try await connection.readUInt16()
		let yPosition = try await connection.readUInt16()

		let width = try await connection.readUInt16()
		let height = try await connection.readUInt16()

		let encodingType = try await connection.readInt32()

		return .init(xPosition: xPosition,
					 yPosition: yPosition,
					 width: width,
					 height: height,
					 encodingType: encodingType)
	}

	var region: VNCRegion {
		return .init(location: .init(x: xPosition, y: yPosition),
					 size: .init(width: width, height: height))
	}

	/// Where a part of this rectangle is on the desktop.
	func region(ofPartAtX x: UInt16, y: UInt16, width: UInt16, height: UInt16) throws -> VNCRegion {
		guard Int(x) + Int(width) <= Int(self.width),
			  Int(y) + Int(height) <= Int(self.height) else {
			throw VNCError.protocol(.invalidData)
		}

		return .init(x: xPosition + x, y: yPosition + y, width: width, height: height)
	}
}
