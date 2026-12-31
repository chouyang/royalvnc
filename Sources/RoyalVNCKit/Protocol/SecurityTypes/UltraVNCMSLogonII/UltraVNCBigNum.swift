#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension VNCProtocol.UltraVNCMSLogonIIAuthentication.DiffieHellmanKeyAgreement {
	struct UltraVNCBigNum {
		static func dataToBigNum(_ data: Data) -> UInt64 {
			var result = UInt64(0)

			for idx in 0..<8 {
				result <<= 8
				result += .init(data[idx])
			}

			return result
		}

		static func bigNumToData(_ number: UInt64) -> Data {
			var data = Data(repeating: 0, count: 8)

			for idx in 0..<8 {
				let newValue = UInt8(0xff & (number >> (8 * (7 - idx))))

				data[idx] = newValue
			}

			return data
		}

		static func randomBigNum(max: UInt32) -> UInt64 {
			let num = UInt32.random(in: 0..<max)

			return .init(num)
		}

		/// (b ^ e) % m, for numbers below 2^32, so that no product overflows.
		static func powM64(b: UInt64,
						   e: UInt64,
						   m: UInt64) -> UInt64 {
			var power = b % m
			var rest = e
			var result = 1 % m

			while rest > 0 {
				if rest & 1 == 1 {
					result = result * power % m
				}

				power = power * power % m
				rest >>= 1
			}

			return result
		}
	}
}
