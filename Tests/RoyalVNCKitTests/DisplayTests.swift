import Foundation
@testable import RoyalVNCKit
import XCTest

/// A Mac with two displays of the same size, the main one on the right.
final class DisplayTests: XCTestCase {
	private let displays: [FakeServer.MacDisplay] = [
		.init(id: 1, x: 0, y: 0, width: 300, height: 200, isMain: true),
		.init(id: 7, x: -300, y: -20, width: 300, height: 200)
	]

	private let wholeDisplay = FakeServer.Message.request(incremental: false, width: 300, height: 200)

	/// The fake Mac's first size stands for both displays.
	private func startMacSession(displayID: UInt32? = nil) throws -> Session {
		try startSession(quality: nil, firstDisplay: displayID.map(Int.init)) {
			$0.showSingleDisplay(withID: displayID)
		}
	}

	func testMainDisplayIsAskedForBeforeAnyPicture() throws {
		let session = try startMacSession()
		let server = session.server

		XCTAssertTrue(session.firstEncodings.contains(1101))
		XCTAssertTrue(session.firstEncodings.contains(1105))
		XCTAssertEqual(session.connection.displays, [])

		// The Mac forgets the first request, so there has to be another one.
		server.send(server.displays(displays, shown: nil, width: 600, height: 220))
		XCTAssertEqual(try server.nextMessage(), .display(1))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: false, width: 600, height: 220))

		server.send(server.displays(displays, shown: 1, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)

		let picture = Desktop(width: 300, height: 200, seed: 1)

		server.send(try server.update(showing: picture))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
		try session.expect(picture)

		XCTAssertEqual(session.connection.displays, [
			.init(id: 7, x: -300, y: -20, width: 300, height: 200, isMain: false),
			.init(id: 1, x: 0, y: 0, width: 300, height: 200, isMain: true)
		], "From left to right")
		XCTAssertEqual(session.connection.shownDisplay?.id, 1)
	}

	func testSwitchingBetweenDisplaysOfTheSameSize() throws {
		let session = try startMacSession(displayID: 1)
		let server = session.server
		let first = Desktop(width: 300, height: 200, seed: 2)
		let second = Desktop(width: 300, height: 200, seed: 3)

		server.send(server.displays(displays, shown: 1, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)
		server.send(try server.update(showing: first))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
		try session.expect(first)

		session.connection.showSingleDisplay(withID: 7)
		XCTAssertEqual(session.connection.shownDisplay?.id, 7)
		XCTAssertEqual(try server.nextMessage(), .display(7))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)

		// A picture that was on its way already.
		server.send(try server.update(showing: first))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))

		XCTAssertEqual(session.connection.framebuffer?.displayID, 1, "Not the one that was asked for")

		let framebuffers = session.user.newFramebuffers

		server.send(server.displays(displays, shown: 7, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)
		XCTAssertEqual(session.user.newFramebuffers, framebuffers + 1, "The old picture has to go")
		XCTAssertEqual(session.connection.framebuffer?.displayID, 7)

		server.send(try server.update(showing: second))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
		try session.expect(second)

		// Choosing the same one again does nothing.
		session.connection.showSingleDisplay(withID: 7)
		session.connection.mouseMove(x: 3, y: 4)
		XCTAssertEqual(try server.nextMessage(), .pointer(buttons: 0, x: 3, y: 4))
		XCTAssertNil(session.user.error)
	}

	func testRepeatedListIsAnsweredWithoutClearingTheScreen() throws {
		let session = try startMacSession(displayID: 1)
		let server = session.server

		for _ in 0..<3 {
			server.send(server.displays(displays, shown: 1, width: 300, height: 200))
			XCTAssertEqual(try server.nextMessage(), wholeDisplay)
		}

		XCTAssertEqual(session.user.newFramebuffers, 1)
	}

	func testMainDisplayReplacesOneThatIsGone() throws {
		let session = try startMacSession(displayID: 5)
		let server = session.server

		server.send(server.displays(displays, shown: nil, width: 600, height: 220))
		XCTAssertEqual(try server.nextMessage(), .display(1))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: false, width: 600, height: 220))
		server.send(server.displays(displays, shown: 1, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)

		session.connection.showSingleDisplay(withID: 7)
		XCTAssertEqual(try server.nextMessage(), .display(7))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)
		server.send(server.displays(displays, shown: 7, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)

		// Now that one is unplugged, and comes back later.
		server.send(server.displays([ displays[0] ], shown: 7, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), .display(1))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)
		XCTAssertEqual(session.connection.displays, [], "Nothing to choose from")
		server.send(server.displays(displays, shown: 1, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), .display(7))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)
	}

	func testMacWithOneDisplayIsNotAskedForIt() throws {
		let session = try startMacSession()

		session.server.send(session.server.displays([ displays[0] ], shown: 1, width: 300, height: 200))
		XCTAssertEqual(try session.server.nextMessage(), wholeDisplay)
		XCTAssertEqual(session.connection.displays, [])
		XCTAssertNil(session.connection.shownDisplay)
	}

	func testOlderList() throws {
		let session = try startMacSession()
		let server = session.server

		server.send(server.olderDisplays(displays, width: 600, height: 220))
		XCTAssertEqual(try server.nextMessage(), .display(1))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: false, width: 600, height: 220))
		server.send(server.olderDisplays(displays, width: 300, height: 200))
		XCTAssertEqual(try server.nextMessage(), wholeDisplay)

		let picture = Desktop(width: 300, height: 200, seed: 4)

		server.send(try server.update(showing: picture))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: true, width: 300, height: 200))
		try session.expect(picture)
		XCTAssertEqual(Set(session.connection.displays.map(\.id)), [ 1, 7 ])
	}

	func testAllDisplaysAreShownUnlessOneIsWanted() throws {
		let session = try startSession(quality: nil)

		XCTAssertFalse(session.firstEncodings.contains(1101))
		XCTAssertFalse(session.firstEncodings.contains(1105))
	}

	/// Other servers describe where their screens are in one large picture.
	func testOnlyTheShownScreenOfAnotherServerIsRequested() throws {
		let session = try startSession(quality: nil, isMac: false) { $0.showSingleDisplay(withID: nil) }
		let server = session.server

		XCTAssertFalse(session.firstEncodings.contains(1105))
		server.send(server.screens(width: 500, height: 200, [ (id: 3, x: 0, y: 0, width: 300, height: 200),
															  (id: 4, x: 300, y: 20, width: 200, height: 150) ]))
		XCTAssertEqual(try server.nextMessage(), .request(incremental: false, width: 300, height: 200))

		session.connection.showSingleDisplay(withID: 4)
		XCTAssertEqual(try server.nextMessage(), .request(incremental: false, x: 300, y: 20, width: 200, height: 150))
		XCTAssertEqual(session.connection.displays.map(\.id), [ 3, 4 ])

		let framebuffer = try XCTUnwrap(session.connection.framebuffer)

		XCTAssertEqual(session.connection.shownRegion(of: framebuffer), .init(x: 300, y: 20, width: 200, height: 150))
	}
}
