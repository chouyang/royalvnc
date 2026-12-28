#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension VNCProtocol {
	/// Makes a Mac send the picture of a single display. Positions of the pointer
	/// then count from that display's corner. The Mac answers with its list of
	/// displays, and does nothing if it doesn't have this one.
	struct SetAppleDisplay: VNCSendableMessage {
		let messageType: UInt8 = 13

		let displayID: UInt32
	}
}

extension VNCProtocol.SetAppleDisplay {
	var data: Data {
		let length = 8

		var data = Data(capacity: length)

		data.append(messageType)
		// Not all displays together
		data.append(false)
		data.appendPadding(length: 2)
		data.append(displayID, bigEndian: true)

		guard data.count == length else {
			fatalError("VNCProtocol.SetAppleDisplay data.count (\(data.count)) != \(length)")
		}

		return data
	}

	func send(connection: NetworkConnectionWriting) async throws {
		try await connection.write(data: data)
	}
}
