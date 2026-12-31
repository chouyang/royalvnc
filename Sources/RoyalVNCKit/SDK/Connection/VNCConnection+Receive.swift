#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

import Dispatch

// MARK: - Server to Client Messages
extension VNCConnection {
	func startReceiveLoop() {
        logger.logDebug("Starting receive loop")

        receiveTask = Task(priority: taskPriority) {
			while !state.disconnectRequested.value,
                  connection.isReady {
				do {
					try await receive()
				} catch {
					handleBreakingError(error)
				}
			}
		}
	}
}

private extension VNCConnection {
	func receive() async throws {
		guard !state.disconnectRequested.value else {
			// Just ignore, since disconnect has already been requested
			return
		}

        guard connection.isReady else {
			throw VNCError.connection(.notReady)
		}

		let serverToClientMessage = try await VNCProtocol.ServerToClientMessage.receive(connection: connection)

		try await didReceive(messageType: serverToClientMessage.messageType)
	}

	func didReceive(messageType: UInt8) async throws {
		switch messageType {
			case VNCProtocol.FramebufferUpdate.messageType:
				try await handleFramebufferUpdateMessage()

			case VNCProtocol.SetColourMapEntries.messageType:
				try await handleSetColourMapEntriesMessage()

			case VNCProtocol.ServerCutText.messageType:
				try await handleServerCutTextMessage()

			case VNCProtocol.Bell.messageType:
				try await handleBellMessage()

			case VNCProtocol.EndOfContinuousUpdates.messageType:
				try await handleEndOfContinuousUpdatesMessage()

			default:
				throw VNCError.protocol(.unsupportedServerToClientMessage(messageType: messageType))
		}
	}

	func handleFramebufferUpdateMessage() async throws {
		guard let framebuffer = framebuffer else {
			throw VNCError.protocol(.framebufferUpdateReceivedWithoutFramebuffer)
		}

		logger.logDebug("Receiving Framebuffer Update")

		let wantedLevel = quality.wantedLevel
		let newLevel = wantedLevel == quality.level ? nil : wantedLevel

		var isNextUpdateRequested = false
		let start = uptime()
		let framebufferUpdate = try await VNCProtocol.FramebufferUpdate.receive(connection: connection,
																				framebuffer: framebuffer,
																				encodings: encodings,
																				logger: logger) { firstRectangle in
			// Ask for the next update before decoding this one. Otherwise the server
			// waits for the decoding and a whole round trip before it starts on it.
			// A change of quality or of the desktop's size comes with its own request.
			guard newLevel == nil, !firstRectangle.resizesDesktop else { return }

			enqueueFramebufferUpdateRequest()
			isNextUpdateRequested = true
		}

		logger.logDebug("Received Framebuffer Update: \(framebufferUpdate)")

		/*
		// Write out the framebuffer for testing purposes
		try framebuffer.writeSurface()
		*/

		let end = uptime()
		let updatedPixels = framebufferUpdate.rectangles.reduce(0) { $0 + Int($1.width) * Int($1.height) }
		let shownRegion = shownRegion(of: framebuffer)
		let allPixels = max(Int(shownRegion.width) * Int(shownRegion.height), 1)

		quality.pictureArrived(after: end - start,
							   showing: min(Double(updatedPixels) / Double(allPixels), 1),
							   at: end)

		if let newLevel {
			try changePictureQuality(to: newLevel)
		} else if !isNextUpdateRequested || !state.incrementalUpdatesEnabled {
			// If the desktop was resized by a later rectangle, the request above was
			// for changes to the old one, and the new one starts out empty.
			enqueueFramebufferUpdateRequest()
		}
	}

	func handleSetColourMapEntriesMessage() async throws {
		guard let framebuffer = framebuffer else {
			throw VNCError.protocol(.setColourMapEntriesReceivedWithoutFramebuffer)
		}

		logger.logDebug("Receiving Colour Map Entries")

		let colourMapEntries = try await VNCProtocol.SetColourMapEntries.receive(connection: connection,
																				 logger: logger)

		logger.logDebug("Received Colour Map Entries")

		framebuffer.updateColorMap(colourMapEntries)
	}

	func handleServerCutTextMessage() async throws {
		logger.logDebug("Receiving Clipboard Text from Server")

		let serverCutText = try await VNCProtocol.ServerCutText.receive(connection: connection,
																		logger: logger,
																		keepsText: settings.isClipboardRedirectionEnabled)

		let text = serverCutText.text

		logger.logDebug("Received Clipboard Text from Server")

		guard settings.isClipboardRedirectionEnabled else { return }

		clipboard.text = text
	}

	func handleBellMessage() async throws {
		logger.logDebug("Receiving Bell Message from Server")

		_ = try await VNCProtocol.Bell.receive(connection: connection,
											   logger: logger)

		logger.logDebug("Received Bell Message from Server")

		systemSound.play()
	}

	func handleEndOfContinuousUpdatesMessage() async throws {
		let first = !state.areContinuousUpdatesSupported

		state.areContinuousUpdatesSupported = true
		state.areContinuousUpdatesEnabled = false

		if first {
			logger.logDebug("Continuous Updates supported (server sent EndOfContinuousUpdates)")
		} else {
			logger.logDebug("Disabling Continuous Updates")
		}

		enqueueFramebufferUpdateRequest()
	}
}

/// Seconds. ProcessInfo has the same, but Apple wants a reason for its use.
private func uptime() -> Double {
	Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
}

private extension VNCProtocol.Rectangle {
	var resizesDesktop: Bool {
		encodingType == VNCPseudoEncodingType.desktopSize.rawValue.rawValue
			|| encodingType == VNCPseudoEncodingType.extendedDesktopSize.rawValue.rawValue
			|| encodingType == VNCPseudoEncodingType.appleDisplayInfo.rawValue.rawValue
			|| encodingType == VNCPseudoEncodingType.appleDisplayInfo2.rawValue.rawValue
	}
}
