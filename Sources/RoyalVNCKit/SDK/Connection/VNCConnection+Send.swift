#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// MARK: - Client to Server Messages
extension VNCConnection {
	func startSendLoop() {
        logger.logDebug("Starting send loop")

		sendTask = Task(priority: taskPriority) {
			while !state.disconnectRequested.value,
                  connection.isReady {
				do {
					try await send()
				} catch {
					handleBreakingError(error)
				}
			}
		}
	}

	func enqueueFramebufferUpdateRequest() {
		let incremental = state.incrementalUpdatesEnabled

		// Continuous updates only bring changes, not everything again.
		guard let framebuffer,
              !(state.areContinuousUpdatesEnabled && incremental) else {
            return
        }

		enqueueFramebufferUpdateRequest(for: shownRegion(of: framebuffer), incremental: incremental)

		if !incremental {
			state.incrementalUpdatesEnabled = true
		}
	}

	func enqueueFramebufferUpdateRequest(for region: VNCRegion, incremental: Bool) {
		enqueueClientToServerMessage(VNCProtocol.FramebufferUpdateRequest(
			incremental: incremental,
			xPosition: region.x,
			yPosition: region.y,
			width: region.width,
			height: region.height
		))

		if !incremental {
			quality.wholeScreenWasRequested()
		}
	}

	func sendEnableContinuousUpdates() async throws {
		guard let framebuffer,
              state.areContinuousUpdatesSupported,
              !state.areContinuousUpdatesEnabled else {
            return
        }

		let fullFramebufferRegion = VNCRegion(location: .zero,
											  size: framebuffer.size)

		try await sendEnableContinuousUpdates(enable: true,
											  region: fullFramebufferRegion)

		state.areContinuousUpdatesEnabled = true
	}
}

private extension VNCConnection {
	func send() async throws {
		guard !state.disconnectRequested.value,
              connection.isReady else {
			return
		}

		guard let message = clientToServerMessageQueue.dequeue() else {
			// Sleep until a producer enqueues work instead of polling every
			// 10 ms. Pointer-down events can now reach the socket immediately.
			await clientToServerMessageSignal.wait()
			return
		}

		try await sendMessage(message)
	}

	func sendEnableContinuousUpdates(enable: Bool,
									 region: VNCRegion) async throws {
		let message = VNCProtocol.EnableContinuousUpdates(enable: enable,
														  xPosition: region.x,
														  yPosition: region.y,
														  width: region.width,
														  height: region.height)

		try await sendMessage(message)
	}

	func sendMessage(_ message: VNCSendableMessage) async throws {
		try await message.send(connection: connection)
	}
}
