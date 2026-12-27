import Foundation
import Network
@testable import RoyalVNCKit
import XCTest

/// Logins against a server that sends fixed bytes, whatever the client says.
final class LoginTests: XCTestCase {
	/// Version 3.8, VNC authentication and a challenge.
	private let passwordChallenge = Data("RFB 003.008\n".utf8) + [ 1, 2 ] + Data(repeating: 7, count: 16)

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

	func testSilentServerEndsTheLogin() throws {
		let start = ProcessInfo.processInfo.systemUptime
		let error = try login(serverSends: Data(), timeLimit: 0.5)

		guard case .connection(.loginTimedOut) = error as? VNCError else {
			return XCTFail("Got \(String(describing: error))")
		}
		XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - start, 0.45)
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
			   typingTakes typingTime: TimeInterval = 0) throws -> Error? {
		let server = try ScriptedServer(script: script, hangsUp: hangsUp)
		defer { server.stop() }

		let settings = VNCConnection.Settings(isDebugLoggingEnabled: false,
											  hostname: "127.0.0.1",
											  port: try server.start(),
											  isShared: true,
											  isScalingEnabled: false,
											  useDisplayLink: false,
											  inputMode: .none,
											  isClipboardRedirectionEnabled: false,
											  colorDepth: .depth24Bit,
											  frameEncodings: .default)
		let connection = VNCConnection(settings: settings)
		let user = User(typingTime: typingTime, disconnected: expectation(description: "Disconnected"))

		connection.loginTimeLimit = timeLimit
		connection.delegate = user
		connection.connect()
		wait(for: [ user.disconnected ], timeout: 8)

		return user.error
	}
}

private final class User: NSObject, VNCConnectionDelegate {
	let typingTime: TimeInterval
	let disconnected: XCTestExpectation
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

	func connection(_ connection: VNCConnection, didCreateFramebuffer framebuffer: VNCFramebuffer) {}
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

	func stop() {
		queue.sync { client?.cancel() }
		listener.cancel()
	}
}
