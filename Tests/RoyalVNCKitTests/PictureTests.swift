import Foundation
@testable import RoyalVNCKit
import XCTest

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

	func testScrollingWhileDraggingDoesNotDropAnything() throws {
		for isMac in [ true, false ] {
			let session = try startSession(quality: nil, isMac: isMac)

			session.connection.mouseButtonDown(.left, x: 7, y: 9)
			session.connection.mouseWheel(.down, x: 7, y: 9, steps: 1)
			session.connection.mouseButtonUp(.left, x: 7, y: 9)

			for buttons in isMac ? [ 1, 0 ] : [ 1, 17, 1, 0 ] {
				XCTAssertEqual(try session.server.nextMessage(), .pointer(buttons: buttons, x: 7, y: 9))
			}
		}
	}
}

final class ColorDepthTests: XCTestCase {
	func testEveryPictureQualityHasOne() throws {
		for (format, expected) in [
			(PictureQualityLevel.fast.pixelFormat, VNCConnection.Settings.ColorDepth.depth16Bit),
			(PictureQualityLevel.balanced.pixelFormat, .depth16Bit),
			(PictureQualityLevel.best.pixelFormat, .depth24Bit),
			(.init(depth: 8), .depth8Bit)
		] {
			let framebuffer = try VNCFramebuffer(logger: VNCPrintLogger(),
												 size: .init(width: 10, height: 10),
												 screens: [],
												 pixelFormat: format,
												 allocator: nil)

			XCTAssertEqual(framebuffer.colorDepth, expected)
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

	/// A Mac with two displays sends them one after the other.
	func testTheFirstPicturesOfAConnectionOnlyCountIfTheyAreVerySlow() {
		var quality = AdaptivePictureQuality()

		quality.wholeScreenWasRequested()
		quality.pictureArrived(after: 0.15, showing: 0.5, at: time)
		quality.pictureArrived(after: 0.15, showing: 0.5, at: time + 0.15)
		XCTAssertEqual(quality.level, .balanced)
		quality.pictureArrived(after: 0.2, showing: 0.3, at: time + 0.5)
		quality.pictureArrived(after: 0.2, showing: 0.3, at: time + 0.7)
		XCTAssertEqual(quality.level, .fast, "From then on every slow picture counts")

		var verySlow = AdaptivePictureQuality()

		verySlow.wholeScreenWasRequested()
		verySlow.pictureArrived(after: 0.8, showing: 0.5, at: time)
		XCTAssertEqual(verySlow.level, .balanced)
		verySlow.pictureArrived(after: 0.8, showing: 0.5, at: time + 0.8)
		XCTAssertEqual(verySlow.level, .fast)
	}

	/// The second half was sent in the old quality, so it says nothing about the new one.
	func testSlowRefreshInTwoPicturesOnlyCountsOnce() {
		var quality = AdaptivePictureQuality(level: .best)

		quality.wholeScreenWasRequested()
		quality.pictureArrived(after: 1.2, showing: 0.5, at: time)
		XCTAssertEqual(quality.level, .balanced)
		quality.pictureArrived(after: 0.004, showing: 0.01, at: time + 0.1)
		XCTAssertEqual(quality.level, .balanced)
	}

	/// Usual for a distant computer. All colors would still be quick enough.
	func testSlowStartDoesNotRuleOutAllColors() {
		var quality = AdaptivePictureQuality()

		quality.wholeScreenWasRequested()
		quality.pictureArrived(after: 0.3, showing: 1, at: time)
		XCTAssertEqual(watch(&quality, for: 4, pictureTakes: 0.01, share: 0.01), .best)

		var slow = AdaptivePictureQuality()

		slow.wholeScreenWasRequested()
		slow.pictureArrived(after: 0.9, showing: 1, at: time)
		XCTAssertEqual(watch(&slow, for: 60, pictureTakes: 0.01, share: 0.01), .balanced)
	}

	func testFewLatePicturesDoNotRuleOutAllColors() {
		for (interval, expected) in [ (6, PictureQualityLevel.best), (2, .balanced) ] {
			var quality = AdaptivePictureQuality()

			for index in 1...200 {
				time += 0.05
				quality.pictureArrived(after: index % interval == 0 ? 0.03 : 0.005, showing: 0.01, at: time)
			}

			XCTAssertEqual(quality.level, expected, "One in \(interval) is late")
		}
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
