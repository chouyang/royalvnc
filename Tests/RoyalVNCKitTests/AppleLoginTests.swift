import CryptoSwift
import Foundation
@testable import RoyalVNCKit
import XCTest

/// The Diffie-Hellman login of macOS Screen Sharing (security type 30). The
/// server's side is calculated with CryptoSwift, so nothing checks itself.
final class AppleLoginTests: XCTestCase {
	private typealias Agreement = VNCProtocol.ARDAuthentication.DiffieHellmanKeyAgreement
	private typealias Authentication = VNCProtocol.ARDAuthentication.Authentication

	func testModularPowerMatchesCryptoSwift() throws {
		for length in [1, 2, 7, 8, 9, 16, 31, 32, 33, 64] {
			for _ in 0..<20 {
				var modulus = randomData(length)
				modulus[length - 1] |= 1
				modulus[length - 1] |= 2
				let base = randomData(length + 3)
				let exponent = randomData(4)
				let expected = BigUInteger(base).power(BigUInteger(exponent), modulus: BigUInteger(modulus))

				XCTAssertEqual(try power(base, exponent, modulus), padded(expected, to: length),
							   "\(base.toHexString()) ^ \(exponent.toHexString()) mod \(modulus.toHexString())")
			}
		}
	}

	func testModularPowerOfMacSizedNumbers() throws {
		let modulus = macSizedPrime
		let base = randomData(512)
		let exponent = Data([ 0x01, 0x00, 0x01 ])
		let expected = BigUInteger(base).power(BigUInteger(exponent), modulus: BigUInteger(modulus))

		XCTAssertEqual(try power(base, exponent, modulus), padded(expected, to: 512))
	}

	func testEvenModulusStillWorks() throws {
		XCTAssertEqual(try power(Data([ 7 ]), Data([ 5 ]), Data([ 0x03, 0xE8 ])), Data([ 0x03, 0x27 ]))
	}

	/// With one of these, a server could end the app or keep it busy forever.
	func testPrimesThatAllowNoKey() {
		for prime in [ Data([ 0, 0 ]), Data([ 0, 1 ]) ] {
			XCTAssertNil(Agreement(prime: prime, generator: Data([ 0, 5 ]), peerKey: Data([ 0, 3 ]), keyLength: 2))
		}
	}

	/// One key and one secret in 256 start with a zero byte. The client used to
	/// give up on such a key and derive the wrong password key from such a secret.
	func testKeysThatStartWithZeroKeepTheirLength() throws {
		let prime = Data([ 0xFF, 0xF1 ])
		let generator = Data([ 0, 17 ])
		var shortKeys = 0
		var shortSecrets = 0

		for _ in 0..<50_000 where shortKeys < 3 || shortSecrets < 3 {
			let serverKey = BigUInteger(randomData(2)) % BigUInteger(prime) + 1
			let peerKey = padded(BigUInteger(generator).power(serverKey, modulus: BigUInteger(prime)), to: 2)
			let agreement = try XCTUnwrap(Agreement(prime: prime, generator: generator, peerKey: peerKey, keyLength: 2))
			let secret = BigUInteger(agreement.publicKey).power(serverKey, modulus: BigUInteger(prime))

			XCTAssertEqual(agreement.publicKey.count, 2)
			XCTAssertEqual(agreement.secretKey, padded(secret, to: 2))
			shortKeys += agreement.publicKey[0] == 0 ? 1 : 0
			shortSecrets += agreement.secretKey[0] == 0 ? 1 : 0
		}

		XCTAssertGreaterThanOrEqual(shortKeys, 3)
		XCTAssertGreaterThanOrEqual(shortSecrets, 3)
	}

	func testServerCanReadTheCredentials() throws {
		let prime = Data([ 0xFF, 0xFF, 0xFF, 0xFB ])
		let generator = Data([ 0, 5 ])
		let serverKey = BigUInteger(randomData(4)) % BigUInteger(prime) + 1
		let peerKey = padded(BigUInteger(generator).power(serverKey, modulus: BigUInteger(prime)), to: 4)
		let agreement = try XCTUnwrap(Agreement(prime: prime, generator: generator, peerKey: peerKey, keyLength: 4))
		let answer = try XCTUnwrap(Authentication(agreement: agreement, username: "zoë", password: "pass word"))

		let secret = padded(BigUInteger(answer.publicKey).power(serverKey, modulus: BigUInteger(prime)), to: 4)
		let decrypted = try AES(key: secret.md5().byteArray, blockMode: ECB(), padding: .noPadding)
			.decrypt(answer.cipherText.byteArray)

		XCTAssertEqual(decrypted.count, 128)
		XCTAssertEqual(cString(decrypted[0..<64]), "zoë")
		XCTAssertEqual(cString(decrypted[64..<128]), "pass word")
	}

	/// CryptoSwift needed 18 seconds for this in a debug build on a fast Mac.
	func testMacSizedLoginIsQuick() throws {
		// Not the time that passes, which depends on what else the computer is doing.
		func usedProcessorTime() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000 }

		let start = usedProcessorTime()
		let agreement = Agreement(prime: macSizedPrime, generator: Data([ 0, 5 ]), peerKey: randomData(512), keyLength: 512)

		XCTAssertNotNil(agreement)
		XCTAssertLessThan(usedProcessorTime() - start, 3)
	}
}

private extension AppleLoginTests {
	/// As long as the prime that macOS sends. It is only odd, not prime, which
	/// makes no difference to the calculation.
	var macSizedPrime: Data {
		var data = Data(repeating: 0xA7, count: 512)
		data[0] = 0xFF

		return data
	}

	func randomData(_ count: Int) -> Data {
		Data((0..<count).map { _ in UInt8.random(in: 0...255) })
	}

	func padded(_ value: BigUInteger, to length: Int) -> Data {
		let bytes = value.serialize()

		return Data(count: length - bytes.count) + bytes
	}

	func power(_ base: Data, _ exponent: Data, _ modulus: Data) throws -> Data {
		let result = BigNum()

		XCTAssertTrue(BigNum.modExp(y: result,
									g: try XCTUnwrap(BigNum(data: base)),
									x: try XCTUnwrap(BigNum(data: exponent)),
									p: try XCTUnwrap(BigNum(data: modulus))))

		return try XCTUnwrap(result.bigEndianData(length: modulus.count))
	}

	func cString(_ bytes: ArraySlice<UInt8>) -> String? {
		String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
	}
}
