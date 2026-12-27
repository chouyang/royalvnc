#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension VNCProtocol {
	struct PointerEvent: VNCSendableMessage {
		let messageType: UInt8 = 5

		let buttonMask: UInt8

		let xPosition: UInt16
		let yPosition: UInt16

		/// True for pure pointer-motion events (no button state change). Only
		/// these may be coalesced in the send queue; a button release also has
		/// an empty mask but must never be replaced by a later move.
		let isMove: Bool
	}
}

extension VNCProtocol.PointerEvent {
	var data: Data {
		let length = 6

		var data = Data(capacity: length)

		data.append(messageType)
		data.append(buttonMask)
		data.append(xPosition, bigEndian: true)
		data.append(yPosition, bigEndian: true)

		guard data.count == length else {
			fatalError("VNCProtocol.PointerEvent data.count (\(data.count)) != \(length)")
		}

		return data
	}

	init(buttons: VNCProtocol.MousePointerButton,
		 position: VNCProtocol.MousePosition,
		 isMove: Bool = false) {
		self.buttonMask = buttons.rawValue

		self.xPosition = position.x
		self.yPosition = position.y

		self.isMove = isMove
	}

	func send(connection: NetworkConnectionWriting) async throws {
		try await connection.write(data: data)
	}
}

extension VNCProtocol {
	/// Several pointer events that are written at once.
	struct WheelEvents: VNCSendableMessage {
		let messageType: UInt8 = 5

		let step: PointerEvent
		let steps: Int
		let release: PointerEvent
	}
}

extension VNCProtocol.WheelEvents {
	var data: Data {
		var data = Data()
		let stepData = step.data

		for _ in 0..<steps {
			data.append(stepData)
		}

		data.append(release.data)

		return data
	}

	func send(connection: NetworkConnectionWriting) async throws {
		try await connection.write(data: data)
	}
}
