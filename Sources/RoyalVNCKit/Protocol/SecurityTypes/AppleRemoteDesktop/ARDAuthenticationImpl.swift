#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

#if canImport(Security)
import Security
#endif

extension VNCProtocol.ARDAuthentication {
    struct Authentication {
        let cipherText: Data
        let publicKey: Data

        private init(cipherText: Data,
                     publicKey: Data) {
            self.cipherText = cipherText
            self.publicKey = publicKey
        }

		/// UTF-8 bytes of `string`, truncated on a Character boundary so the
		/// result never exceeds `maxBytes` and never splits a scalar.
		static func utf8Bytes(of string: String, maxBytes: Int) -> [UInt8] {
			var bytes = [UInt8]()
			bytes.reserveCapacity(maxBytes)

			for character in string {
				let encoded = Array(String(character).utf8)

				guard bytes.count + encoded.count <= maxBytes else { break }

				bytes.append(contentsOf: encoded)
			}

			return bytes
		}

        init?(agreement: DiffieHellmanKeyAgreement,
              username: String,
              password: String) {
            // Get MD5 hash of shared secret
			let secretHash = agreement.secretKey.md5Hash()

            // ciphertext: AES128(shared, username[64]:password[64])
            let credArraySize = 128
            var creds = Data(count: credArraySize)

            let randomCredsDataSuccess = creds.withUnsafeMutableBytes {
                guard let credsBytes = $0.baseAddress else { return false }

#if canImport(Security)
				let randomStatus = SecRandomCopyBytes(kSecRandomDefault, credArraySize, credsBytes)

                guard randomStatus == errSecSuccess else { return false }
#else
				// TODO: Probably not secure
				for i in 0..<credArraySize {
					$0[i] = UInt8.random(in: 0...255)
				}
#endif

                return true
            }

            guard randomCredsDataSuccess else { return nil }

			// Each half of the buffer holds a null terminated C string, so at
			// most 63 bytes of payload. Truncating by Character (as this used
			// to) is unsafe for multi-byte text: `index(offsetBy:)` overruns a
			// short string that happens to encode to more than 63 bytes, and a
			// 63-Character cap can still encode to 252 bytes and overflow the
			// fixed 128-byte buffer below.
			let maxLength = (credArraySize / 2) - 1

			let usernameBytes = Self.utf8Bytes(of: username, maxBytes: maxLength)
			let passwordBytes = Self.utf8Bytes(of: password, maxBytes: maxLength)

			let cappedUsernameLength = usernameBytes.count
			let cappedPasswordLength = passwordBytes.count

			// Merge username and password into single array
			let fillCredsSuccess = creds.withUnsafeMutableBytes {
				guard let credsBytes = $0.baseAddress else { return false }

				let copyUsernameSuccess = usernameBytes.withUnsafeBytes { usernameCBytesPtr in
					guard let usernameCBytes = usernameCBytesPtr.baseAddress else { return cappedUsernameLength == 0 }

					credsBytes.copyMemory(from: usernameCBytes,
										  byteCount: cappedUsernameLength)

					return true
				}

				guard copyUsernameSuccess else { return false }

				let copyPasswordSuccess = passwordBytes.withUnsafeBytes { passwordCBytesPtr in
					guard let passwordCBytes = passwordCBytesPtr.baseAddress else { return cappedPasswordLength == 0 }

					let credsBytesStartingAtPassword = credsBytes.advanced(by: credArraySize / 2)

					credsBytesStartingAtPassword.copyMemory(from: passwordCBytes,
															byteCount: cappedPasswordLength)

					return true
				}

				guard copyPasswordSuccess else { return false }

				return true
			}

			guard fillCredsSuccess else { return nil }

			// Add null bytes to indicate end of c string
			creds[cappedUsernameLength] = 0
			creds[(credArraySize / 2) + cappedPasswordLength] = 0

			guard let cipherText = creds.aes128ECBEncrypted(withKey: secretHash) else {
				return nil
			}

            self.init(cipherText: cipherText,
                      publicKey: agreement.publicKey)
        }
    }
}
