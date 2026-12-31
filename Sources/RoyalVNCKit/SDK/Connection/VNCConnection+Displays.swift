#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public extension VNCConnection {
	/// Shows one display of a computer that has several: the one with this ID, or
	/// the main one if there is none. The others aren't sent then.
	///
	/// Call this before connecting, or all displays are shown side by side. Call
	/// it again to switch.
	func showSingleDisplay(withID id: UInt32?) {
		guard displayChoice.choose(id), let framebuffer else { return }

		logger.logDebug("Switching to display \(id ?? 0)")

		if state.isAppleRemoteDesktop, let id {
			enqueueClientToServerMessage(VNCProtocol.SetAppleDisplay(displayID: id))
		}

		enqueueFramebufferUpdateRequest(for: shownRegion(of: framebuffer), incremental: false)
	}

	/// From left to right. Empty unless there are several and the server lets a
	/// client show one of them.
	var displays: [VNCDisplay] {
		displayChoice.displays
	}

	/// The one that is shown or about to be.
	var shownDisplay: VNCDisplay? {
		displayChoice.shownDisplay
	}

	/// The part of the framebuffer with the shown display. The rest is out of date.
	func shownRegion(of framebuffer: VNCFramebuffer) -> VNCRegion {
		guard !state.isAppleRemoteDesktop,
			  let display = displayChoice.shownDisplay,
			  display.width > 0, display.x + display.width <= Int(framebuffer.size.width),
			  display.height > 0, display.y + display.height <= Int(framebuffer.size.height) else {
			return framebuffer.fullRegion
		}

		// Another server's screens come with positions that can't be negative.
		return VNCRegion(x: .init(display.x),
						 y: .init(display.y),
						 width: .init(display.width),
						 height: .init(display.height))
	}
}

extension VNCConnection {
	/// Called for every list that a Mac sends.
	func appleDisplaysDidChange(_ list: AppleDisplayList, in framebuffer: VNCFramebuffer) {
		let (showsAnotherDisplay, idToAskFor) = displayChoice.update(with: list)

		if let idToAskFor {
			enqueueClientToServerMessage(VNCProtocol.SetAppleDisplay(displayID: idToAskFor))
		}

		if showsAnotherDisplay || list.size != framebuffer.size,
		   list.size.width > 0, list.size.height > 0 {
			// Black until its picture arrives. Clicks on the old one would hit the new one.
			framebuffer.resize(to: list.size, evenIfUnchanged: true)
		}

		// The Mac has forgotten the last request, even if the picture stays the same.
		state.incrementalUpdatesEnabled = false
		displaysDidChange?()
	}
}

/// Which display the user wants to see, and which ones there are.
final class DisplayChoice: @unchecked Sendable {
	private let lock = NSLock()
	private var _isSingle = false
	private var wantedID: UInt32?
	/// The one a Mac was told to show last.
	private var askedID: UInt32?
	private var shownByMac = AppleDisplayList.Shown.all
	private var _displays = [VNCDisplay]()

	private func locked<Result>(_ body: () -> Result) -> Result {
		lock.lock()
		defer { lock.unlock() }

		return body()
	}

	var isSingle: Bool { locked { _isSingle } }

	var displays: [VNCDisplay] {
		locked { _isSingle && _displays.count > 1 ? _displays : [] }
	}

	var shownDisplay: VNCDisplay? {
		locked { _isSingle && _displays.count > 1 ? wantedDisplay : nil }
	}

	/// Nil if it shows all of them.
	var idShownByMac: UInt32? {
		locked { if case .one(let id) = shownByMac { id } else { nil } }
	}

	private var wantedDisplay: VNCDisplay? {
		_displays.first { $0.id == wantedID } ?? _displays.first(where: \.isMain) ?? _displays.first
	}

	/// - Returns: Whether the server has to be told now.
	func choose(_ id: UInt32?) -> Bool {
		locked {
			let before = wantedDisplay?.id

			_isSingle = true
			wantedID = id

			guard let id, id != before, _displays.contains(where: { $0.id == id }) else { return false }

			askedID = id

			return true
		}
	}

	/// For the start of a connection: the display to ask a Mac for even before
	/// it has said which ones it has.
	func firstIDForMac() -> UInt32? {
		locked {
			askedID = _isSingle ? wantedID : nil

			return askedID
		}
	}

	func update(with list: AppleDisplayList) -> (showsAnotherDisplay: Bool, idToAskFor: UInt32?) {
		locked {
			let shownBefore = shownByMac

			_displays = list.displays.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
			shownByMac = list.shown == .unknown ? askedID.map { .one(id: $0) } ?? .all : list.shown

			let showsAnotherDisplay = shownByMac != shownBefore

			// A Mac with a single display already shows it, unless it was asked
			// for another one that is gone.
			guard _isSingle, _displays.count > 1 || askedID != nil,
				  let id = wantedDisplay?.id, id != askedID else { return (showsAnotherDisplay, nil) }

			askedID = id

			return (showsAnotherDisplay, id)
		}
	}

	func update(with screens: [VNCScreen]) {
		locked {
			let first = screens.first?.id

			_displays = screens
				.map { VNCDisplay(screen: $0, isMain: $0.id == first) }
				.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
		}
	}
}
