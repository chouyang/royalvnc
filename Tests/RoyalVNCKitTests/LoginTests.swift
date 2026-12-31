import Foundation
import Network
@testable import RoyalVNCKit
import XCTest

/// Logins against a server that sends fixed bytes, whatever the client says.
final class LoginTests: XCTestCase {
	/// Version 3.8, VNC authentication and a challenge.
	private let passwordChallenge = Data("RFB 003.008\n".utf8) + [ 1, 2 ] + Data(repeating: 7, count: 16)
	/// Version 3.8, no authentication, and a desktop of 100 by 100 pixels. Its name comes next.
	private let desktopWithoutName = Data("RFB 003.008\n".utf8) + [ 1, 1, 0, 0, 0, 0 ]
		+ [ 0, 100, 0, 100, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0 ]

	/// The whole answer and the end of the connection have arrived by the time
	/// the client reads them. A wrong password must not look like a lost connection.
	func testRefusalIsReportedWhenTheServerHangsUpAtOnce() throws {
		let error = try login(serverSends: passwordChallenge + [ 0, 0, 0, 1 ], thenHangsUp: true, typingTakes: 0.3)

		guard case .authentication(.securityHandshakingFailed(reason: nil)) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}

	func testReasonIsReportedWhenTheServerHangsUpAtOnce() throws {
		let reason = Data("Try again later".utf8)
		let error = try login(serverSends: passwordChallenge + [ 0, 0, 0, 1, 0, 0, 0, UInt8(reason.count) ] + reason,
							  thenHangsUp: true,
							  typingTakes: 0.3)

		guard case .authentication(.securityHandshakingFailed(reason: "Try again later")) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}

	func testHangingUpWithoutAnAnswerIsNotARefusal() throws {
		let error = try login(serverSends: passwordChallenge, thenHangsUp: true)

		guard case .closedDuringHandshake = error as? VNCError.ConnectionError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}

	/// Old servers decide themselves how to sign in, and give no reasons.
	func testOldVersionsOfTheProtocol() throws {
		for version in [ "003.003", "003.005", "003.007" ] {
			let session = try startSession(quality: nil, isMac: false, version: version)
			let desktop = Desktop(width: 300, height: 200, seed: 1)

			session.server.useAskedFormat()
			session.server.send(try session.server.update(showing: desktop))
			try session.expect(desktop)
		}

		let challenge = Data("RFB 003.003\n".utf8) + [ 0, 0, 0, 2 ] + Data(repeating: 7, count: 16)
		let error = try login(serverSends: challenge + [ 0, 0, 0, 1 ], thenHangsUp: true)

		guard case .authentication(.securityHandshakingFailed(reason: nil)) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}

	func testOldServerThatRefusesTheConnection() throws {
		let error = try login(serverSends: Data("RFB 003.003\n".utf8) + [ 0, 0, 0, 0, 0, 0, 0, 4 ] + Data("Full".utf8))

		guard case .authentication(.serverOfferedNoAuthTypes(reason: "Full")) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}

	/// A Mac offers this if a password for VNC viewers was set up on it. The
	/// password alone can't be used for an account.
	func testPasswordOnlySignInOfAMac() throws {
		for (prefersPasswordOnly, expected) in [ (true, UInt8(2)), (false, 30) ] {
			var connection: VNCConnection?
			let (error, answer) = try loginWithAnswer(
				serverSends: Data("RFB 003.889\n".utf8) + [ 4, 30, 33, 36, 2 ] + Data(repeating: 0, count: 16),
				thenHangsUp: true
			) {
				$0.prefersPasswordOnly = prefersPasswordOnly
				connection = $0
			}

			XCTAssertNotNil(error)
			// Its version, and then the choice.
			XCTAssertEqual(answer.dropFirst(12).first, expected)
			XCTAssertEqual(connection?.offeredAuthenticationTypes, [ .appleRemoteDesktop, .vnc ])
		}
	}

	/// A Windows server may send its name as it is in the system's own encoding.
	func testNameThatIsNotInUTF8() throws {
		let name = Data([ 0, 0, 0, 4 ]) + [ 0x42, 0xFC, 0x72, 0x6F ]
		var connection: VNCConnection?

		_ = try login(serverSends: desktopWithoutName + name, thenHangsUp: true) { connection = $0 }

		XCTAssertEqual(connection?.state.desktopName, "Büro")
	}

	/// The name must not take up all of the memory.
	func testNameThatIsFarTooLong() throws {
		let error = try login(serverSends: desktopWithoutName + [ 0xFF, 0xFF, 0xFF, 0xFF ] + Data(repeating: 0x41, count: 1000))

		guard case .closedDuringHandshake(_, let reason) = error as? VNCError.ConnectionError,
			  case .protocol(.invalidData) = reason as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}

	/// The sign-in of UltraVNC with a Windows account. Both sides have to arrive
	/// at the same key, and nobody else may be able to guess it.
	func testKeyExchangeOfUltraVNC() throws {
		typealias Agreement = VNCProtocol.UltraVNCMSLogonIIAuthentication.DiffieHellmanKeyAgreement

		func power(_ base: UInt64, _ exponent: UInt64, _ modulus: UInt64) -> UInt64 {
			(0..<exponent).reduce(1) { result, _ in result * base % modulus }
		}
		func bytes(_ number: UInt64) -> Data {
			Data((0..<8).map { UInt8(truncatingIfNeeded: number >> (56 - 8 * $0)) })
		}
		func number(_ bytes: Data) -> UInt64 {
			bytes.reduce(0) { $0 << 8 | UInt64($1) }
		}

		let generator: UInt64 = 5
		let modulus: UInt64 = 2_147_483_629
		var keys = Set<Data>()

		for serverSecret: UInt64 in [ 1, 2, 77, 54_321 ] {
			let agreement = try XCTUnwrap(Agreement(generator: bytes(generator),
													modulus: bytes(modulus),
													resp: bytes(power(generator, serverSecret, modulus))))

			XCTAssertEqual(number(agreement.secretKey), power(number(agreement.publicKey), serverSecret, modulus))
			keys.insert(agreement.secretKey)
		}

		XCTAssertEqual(keys.count, 4)
		XCTAssertNil(Agreement(generator: bytes(generator), modulus: bytes(0), resp: bytes(1)))
	}

	/// Left to itself, the connection would go on asking for this name.
	func testNameThatNobodyAnswersTo() throws {
		let connection = VNCConnection(settings: settings(hostname: "nobody-has-this-name.local", port: 5900))
		let user = User(typingTime: 0, disconnected: expectation(description: "Disconnected"))

		connection.connectTimeLimit = 0.5
		connection.delegate = user
		connection.connect()
		wait(for: [ user.disconnected ], timeout: 5)

		guard case .connection(.timedOut) = user.error as? VNCError else {
			return XCTFail("Got \(String(describing: user.error))")
		}
	}

	func testSilentServerEndsTheLogin() throws {
		let start = ProcessInfo.processInfo.systemUptime
		let error = try login(serverSends: Data(), timeLimit: 0.5)

		guard case .connection(.loginTimedOut) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
		XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - start, 0.45)
	}

	/// Somebody at the computer may be about to allow the connection. A Mac never asks.
	func testServerMayTakeItsTimeAfterTheFirstAnswer() throws {
		for (version, seconds) in [ ("003.008", 1.5), ("003.889", 0.3) ] {
			let start = ProcessInfo.processInfo.systemUptime
			let error = try login(serverSends: Data("RFB \(version)\n".utf8), timeLimit: 0.3) {
				$0.permissionTimeLimit = 1.5
			}
			let took = ProcessInfo.processInfo.systemUptime - start

			guard case .connection(.loginTimedOut) = error as? VNCError else {
				return XCTFail("Got \(String(describing: error))")
			}
			XCTAssertGreaterThan(took, seconds - 0.05, version)
			XCTAssertLessThan(took, seconds + 1, version)
		}
	}

	func testDisconnectingBeforeTheLoginIsOverIsFinal() throws {
		let server = try ScriptedServer(script: desktopWithoutName + [ 0, 0, 0, 1, 0x41 ], hangsUp: false)
		defer { server.stop() }

		let connection = VNCConnection(settings: settings(hostname: "127.0.0.1", port: try server.start()))
		let user = User(typingTime: 0, disconnected: expectation(description: "Disconnected"))

		user.framebufferCreated = { $0.disconnect() }
		connection.delegate = user
		connection.connect()
		wait(for: [ user.disconnected ], timeout: 5)
		// It would come right after that.
		Thread.sleep(forTimeInterval: 0.3)
		XCTAssertEqual(connection.connectionState.status, .disconnected)
	}

	/// The answer to such a key would take the phone hours, or minutes for the second one.
	func testKeysThatNoMacSendsAreRefused() throws {
		func words(_ numbers: Int...) -> Data { Data(numbers.flatMap { [ UInt8($0 >> 8), UInt8($0 & 0xFF) ] }) }

		let start = Data("RFB 003.889\n".utf8) + [ 1, 30 ] + words(2)

		for key in [ words(65_535) + Data(repeating: 0xFF, count: 131_070), words(512) + Data(repeating: 0xFE, count: 1024) ] {
			let error = try login(serverSends: start + key)

			guard case .protocol(.invalidData) = error as? VNCError else {
				return XCTFail("Got \(String(describing: error))")
			}
		}
	}

	func testTypingAPasswordDoesNotUseUpTheTimeLimit() throws {
		let error = try login(serverSends: passwordChallenge + [ 0, 0, 0, 1, 0, 0, 0, 0 ],
							  timeLimit: 0.5,
							  typingTakes: 1.5)

		guard case .authentication(.securityHandshakingFailed) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}

	func testTimeLimitAppliesAgainAfterTyping() throws {
		let error = try login(serverSends: passwordChallenge, timeLimit: 0.5, typingTakes: 1)

		guard case .connection(.loginTimedOut) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
	}
}

private extension LoginTests {
	/// Returns the error that ended the login.
	func login(serverSends script: Data,
			   thenHangsUp hangsUp: Bool = false,
			   timeLimit: TimeInterval = 10,
			   typingTakes typingTime: TimeInterval = 0,
			   connected: (VNCConnection) -> Void = { _ in }) throws -> Error? {
		try loginWithAnswer(serverSends: script,
							thenHangsUp: hangsUp,
							timeLimit: timeLimit,
							typingTakes: typingTime,
							connected: connected).error
	}

	/// Also returns what the client has said.
	func loginWithAnswer(serverSends script: Data,
						 thenHangsUp hangsUp: Bool = false,
						 timeLimit: TimeInterval = 10,
						 typingTakes typingTime: TimeInterval = 0,
						 connected: (VNCConnection) -> Void = { _ in }) throws -> (error: Error?, answer: Data) {
		let server = try ScriptedServer(script: script, hangsUp: hangsUp)
		defer { server.stop() }

		let connection = VNCConnection(settings: settings(hostname: "127.0.0.1", port: try server.start()))
		let user = User(typingTime: typingTime, disconnected: expectation(description: "Disconnected"))

		connection.loginTimeLimit = timeLimit
		connection.permissionTimeLimit = timeLimit
		connection.delegate = user
		connected(connection)
		connection.connect()
		wait(for: [ user.disconnected ], timeout: 8)

		return (user.error, server.answer)
	}

	func settings(hostname: String, port: UInt16) -> VNCConnection.Settings {
		.init(isDebugLoggingEnabled: false,
			  hostname: hostname,
			  port: port,
			  isShared: true,
			  isScalingEnabled: false,
			  useDisplayLink: false,
			  inputMode: .none,
			  isClipboardRedirectionEnabled: false,
			  colorDepth: .depth24Bit,
			  frameEncodings: .default)
	}
}

private final class User: NSObject, VNCConnectionDelegate {
	let typingTime: TimeInterval
	let disconnected: XCTestExpectation
	var framebufferCreated: (VNCConnection) -> Void = { _ in }
	private(set) var error: Error?

	init(typingTime: TimeInterval, disconnected: XCTestExpectation) {
		self.typingTime = typingTime
		self.disconnected = disconnected
	}

	func connection(_ connection: VNCConnection, stateDidChange connectionState: VNCConnection.ConnectionState) {
		guard connectionState.status == .disconnected else { return }

		error = connectionState.error
		disconnected.fulfill()
	}

	func connection(_ connection: VNCConnection,
					credentialFor authenticationType: VNCAuthenticationType,
					completion: @escaping (VNCCredential?) -> Void) {
		DispatchQueue.main.asyncAfter(deadline: .now() + typingTime) {
			completion(VNCPasswordCredential(password: "secret"))
		}
	}

	func connection(_ connection: VNCConnection, didCreateFramebuffer framebuffer: VNCFramebuffer) {
		framebufferCreated(connection)
	}
	func connection(_ connection: VNCConnection, didResizeFramebuffer framebuffer: VNCFramebuffer) {}
	func connection(_ connection: VNCConnection, didUpdateCursor cursor: VNCCursor) {}
	func connection(_ connection: VNCConnection,
					didUpdateFramebuffer framebuffer: VNCFramebuffer,
					x: UInt16, y: UInt16,
					width: UInt16, height: UInt16) {}
}

private final class ScriptedServer {
	private let listener: NWListener
	private let queue = DispatchQueue(label: "ScriptedServer")
	private let script: Data
	private let hangsUp: Bool
	private var client: NWConnection?
	private var received = Data()

	/// Everything that the client has said so far.
	var answer: Data { queue.sync { received } }

	init(script: Data, hangsUp: Bool) throws {
		let parameters = NWParameters.tcp
		parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)

		self.listener = try .init(using: parameters)
		self.script = script
		self.hangsUp = hangsUp
	}

	func start() throws -> UInt16 {
		let ready = DispatchSemaphore(value: 0)

		listener.stateUpdateHandler = { state in
			if case .ready = state { ready.signal() }
		}
		listener.newConnectionHandler = { [weak self] client in
			guard let self else { return }

			self.client = client
			client.start(queue: self.queue)
			self.receive(from: client)
			client.send(content: self.script,
						contentContext: self.hangsUp ? .finalMessage : .defaultMessage,
						isComplete: true,
						completion: .contentProcessed { _ in })
		}
		listener.start(queue: queue)

		guard ready.wait(timeout: .now() + 5) == .success,
			  let port = listener.port else {
			throw POSIXError(.EADDRNOTAVAIL)
		}

		return port.rawValue
	}

	private func receive(from client: NWConnection) {
		client.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, isComplete, error in
			self?.received += data ?? Data()

			if !isComplete, error == nil {
				self?.receive(from: client)
			}
		}
	}

	func stop() {
		queue.sync { client?.cancel() }
		listener.cancel()
	}
}
