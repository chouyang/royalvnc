#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Queue Management
extension VNCConnection {
	func enqueueKeyEvent(key: VNCKeyCode,
						 isDown: Bool) {
		guard settings.inputMode != .none else { return }

		if state.isAppleRemoteDesktop, let halves = key.halvesForMac {
			if isDown {
				enqueueKeyEvent(key: halves.first, isDown: true)
				enqueueKeyEvent(key: halves.first, isDown: false)
			}
			enqueueKeyEvent(key: halves.second, isDown: isDown)
			return
		}

		let isARD = state.isAppleRemoteDesktop && settings.remapsModifierKeysForAppleRemoteDesktop
		let keyCode = key.rawValue(forAppleRemoteDesktop: isARD)

		let keyEvent = VNCProtocol.KeyEvent(isDown: isDown,
											key: keyCode)

		logger.logDebug("Enqueuing Key \(keyEvent.description)")

		enqueueClientToServerMessage(keyEvent)
	}

    func enqueueMouseEvent(nonNormalizedX: UInt16,
                           nonNormalizedY: UInt16,
                           isMove: Bool = false) {
        guard settings.inputMode != .none else { return }

        let normalizedPosition = normalizedMousePosition(x: nonNormalizedX,
                                                         y: nonNormalizedY)

        enqueueMouseEvent(buttons: mouseButtonState,
                          position: normalizedPosition,
                          isMove: isMove)
    }

    func enqueueMouseEvent(buttons: VNCProtocol.MousePointerButton,
                           nonNormalizedX: UInt16,
                           nonNormalizedY: UInt16) {
        guard settings.inputMode != .none else { return }

        let normalizedPosition = normalizedMousePosition(x: nonNormalizedX,
                                                         y: nonNormalizedY)

        enqueueMouseEvent(buttons: buttons,
                          position: normalizedPosition)
    }

	func enqueueMouseEvent(buttons: VNCProtocol.MousePointerButton,
						   position: VNCProtocol.MousePosition,
						   isMove: Bool = false) {
		guard settings.inputMode != .none else { return }

		let pointerEvent = VNCProtocol.PointerEvent(buttons: buttons,
													position: position,
													isMove: isMove && buttons.isEmpty)

		if pointerEvent.isMove {
			// Keep only the newest unsent hover/move event. Touch hardware can
			// produce events faster than the socket can write them; retaining
			// every intermediate point makes the remote cursor trail behind.
			// Only a queued *move* may be replaced: a button release has the
			// same empty mask, and replacing it would relocate the release.
			clientToServerMessageQueue.enqueueReplacingLast(pointerEvent) { message in
				guard let previous = message as? VNCProtocol.PointerEvent else {
					return false
				}
				return previous.isMove
			}
			clientToServerMessageSignal.signal()
		} else {
			enqueueClientToServerMessage(pointerEvent)
		}
	}

	/// A Mac scrolls by a single point for every event with only the wheel's
	/// button down, whether it was released in between or not. Following a finger
	/// takes hundreds of them a second, so they are sent as one. While another
	/// button is held, the Mac would take each of them for its release.
	func enqueueWheelEvents(_ wheel: VNCMouseWheel,
							nonNormalizedX: UInt16,
							nonNormalizedY: UInt16,
							steps: UInt32) {
		guard settings.inputMode != .none, mouseButtonState.isEmpty else { return }

		let position = normalizedMousePosition(x: nonNormalizedX,
											   y: nonNormalizedY)

		enqueueClientToServerMessage(VNCProtocol.WheelEvents(
			step: .init(buttons: wheel.mousePointerButton, position: position),
			steps: Int(steps),
			release: .init(buttons: [ ], position: position)
		))
	}

	func enqueueClientCutTextMessage(_ text: String) {
		let clientCutTextMessage = VNCProtocol.ClientCutText(text: text)

		enqueueClientToServerMessage(clientCutTextMessage)
	}

	func enqueueClientToServerMessage(_ message: VNCSendableMessage) {
		clientToServerMessageQueue.enqueue(message)
		clientToServerMessageSignal.signal()
	}

    func normalizedMousePosition(x: UInt16,
                                 y: UInt16) -> VNCProtocol.MousePosition {
        guard let size = framebuffer?.size else { return .init(x: 0, y: 0) }

        // The desktop is never empty.
        return .init(x: min(x, size.width - 1),
                     y: min(y, size.height - 1))
    }
}
