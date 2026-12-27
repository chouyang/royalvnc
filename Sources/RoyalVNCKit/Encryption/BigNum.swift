#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// MARK: - CryptoSwift Implementation
@_implementationOnly import CryptoSwift
@_implementationOnly import modexp

final class BigNum {
    private var bigInt: BigUInteger

    init() {
        self.bigInt = .init()
    }

    init?(data: Data) {
        self.bigInt = .init(data)
    }
}

extension BigNum {
    var isZero: Bool {
        let isIt = self.bigInt == 0
        
        return isIt
    }

    var bitsCount: Int32 {
        let count = self.bigInt.bitWidth

        return .init(count)
    }

    func rand(range: BigNum) -> Bool {
        self.bigInt = CS.BigUInt.randomInteger(lessThan: range.bigInt)
        
        return true
    }

    static func modExp(y: BigNum,
                       g: BigNum,
                       x: BigNum,
                       p: BigNum) -> Bool {
        // CryptoSwift is far too slow for the 4096-bit numbers macOS uses: a
        // login took over 30 seconds on an iPhone in a debug build. It remains
        // only for even moduli, which the fast version can't handle.
        guard let result = fastModExp(base: g.bigInt.serialize(),
                                      exponent: x.bigInt.serialize(),
                                      modulus: p.bigInt.serialize()) else {
            y.bigInt = g.bigInt.power(x.bigInt, modulus: p.bigInt)

            return true
        }

        y.bigInt = .init(result)

        return true
    }

    /// The number padded with leading zeros to `length` bytes, or nil if it's longer.
    func bigEndianData(length: Int) -> Data? {
        let data = self.bigInt.serialize()

        guard data.count <= length else {
            return nil
        }

        return Data(count: length - data.count) + data
    }

    private static func fastModExp(base: Data,
                                   exponent: Data,
                                   modulus: Data) -> Data? {
        var result = Data(count: modulus.count)

        let success = result.withUnsafeMutableBytes { resultPtr in
            base.withUnsafeBytes { basePtr in
                exponent.withUnsafeBytes { exponentPtr in
                    modulus.withUnsafeBytes { modulusPtr in
                        modexp(basePtr.bindMemory(to: UInt8.self).baseAddress, base.count,
                               exponentPtr.bindMemory(to: UInt8.self).baseAddress, exponent.count,
                               modulusPtr.bindMemory(to: UInt8.self).baseAddress, modulus.count,
                               resultPtr.bindMemory(to: UInt8.self).baseAddress)
                    }
                }
            }
        }

        return success ? result : nil
    }
}


// MARK: - libtommath Implementation
//@_implementationOnly import libtommath
//
//final class BigNum {
//	private let num: UnsafeMutablePointer<BIGNUM>
//	private let backingDataPointer: UnsafeMutablePointer<UInt8>?
//
//	init() {
//		self.num = BN_new()
//		self.backingDataPointer = nil
//	}
//
//	init?(data: Data) {
//		let dataLength = data.count
//
//		let backingDataPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: dataLength)
//		data.copyBytes(to: backingDataPtr, count: dataLength)
//
//		guard let num = BN_bin2bn(backingDataPtr, .init(dataLength), nil) else {
//			backingDataPtr.deallocate()
//
//			return nil
//		}
//
//		self.num = num
//		self.backingDataPointer = backingDataPtr
//	}
//
//	deinit {
//		backingDataPointer?.deallocate()
//
//		BN_free(num)
//	}
//}
//
//extension BigNum {
//	var isZero: Bool {
//		let isItNum = BN_is_zero(num)
//		let isIt = isItNum != 0
//
//		return isIt
//	}
//
//	var bytesCount: Int32 {
//		let count = BN_num_bytes(num)
//
//		return count
//	}
//
//	var bitsCount: Int32 {
//		let count = BN_num_bits(num)
//
//		return count
//	}
//
//	func rand(range: BigNum) -> Bool {
//		let successNum = BN_rand_range(num, range.num)
//		let success = successNum != 0
//
//		return success
//	}
//
//	static func modExp(y: BigNum,
//					   g: BigNum,
//					   x: BigNum,
//					   p: BigNum) -> Bool {
//		let successNum = BN_mod_exp(y.num,
//									g.num,
//									x.num,
//									p.num)
//
//		let success = successNum != 0
//
//		return success
//	}
//
//	func bigEndianData() -> Data? {
//		let expectedLength = bytesCount
//
//		var data = Data(count: .init(expectedLength))
//
//		let actualLength = data.withUnsafeMutableBytes { dataBufferPtr in
//			guard let dataPtr = dataBufferPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
//				return 0
//			}
//
//			let convertedLength = BN_bn2bin(num, dataPtr)
//
//			return .init(convertedLength)
//		}
//
//		guard actualLength == expectedLength else {
//			return nil
//		}
//
//		return data
//	}
//}
