@testable import RoyalVNCKit
import XCTest

final class KeyTests: XCTestCase {
	func testCharactersAreSentWithTheNumbersOfX11() {
		func numbers(_ text: String) -> [UInt32] {
			VNCKeyCode.keyCodesFrom(characters: text).map(\.rawValue)
		}

		XCTAssertEqual(numbers("a~ éÿ"), [ 0x61, 0x7E, 0x20, 0xE9, 0xFF ])
		XCTAssertEqual(numbers("€"), [ 0x20AC ])
		XCTAssertEqual(numbers("“—д中（"), [ 0x100_201C, 0x100_2014, 0x100_0434, 0x100_4E2D, 0x100_FF08 ])
		XCTAssertEqual(numbers("\t"), [ 0xFF09 ])
	}

	/// The server of macOS ignores the numbers of characters after U+FFFF.
	func testLaterCharactersAreHalvedForAMac() throws {
		func halves(_ character: Character) throws -> [UInt32]? {
			let key = try XCTUnwrap(VNCKeyCode.withCharacter(character).first)
			return key.halvesForMac.map { [ $0.first.rawValue, $0.second.rawValue ] }
		}

		XCTAssertEqual(try halves("𠮷"), [ 0x100_D842, 0x100_DFB7 ])
		XCTAssertEqual(try halves("👍"), [ 0x100_D83D, 0x100_DC4D ])
		XCTAssertNil(try halves("你"))
		XCTAssertNil(try halves("a"))
		XCTAssertNil(VNCKeyCode.return.halvesForMac)
	}

	/// Swift calls none of these a letter or a symbol when they come alone.
	func testSpacesAndMarksOfOtherScripts() {
		func numbers(_ character: Unicode.Scalar) -> [UInt32] {
			VNCKeyCode.withCharacter(Character(character)).map(\.rawValue)
		}

		XCTAssertEqual(numbers("\u{A0}"), [ 0x20 ], "Option-Space")
		XCTAssertEqual(numbers("\u{202F}"), [ 0x20 ])
		// The space of Japanese, one in Persian words, and marks of Thai, Hindi and Tamil.
		for mark: Unicode.Scalar in [ "\u{3000}", "\u{200C}", "\u{E48}", "\u{94D}", "\u{BCD}" ] {
			XCTAssertEqual(numbers(mark), [ 0x100_0000 | mark.value ])
		}
		// A line ending, a control character, and Apple's number for an arrow key.
		for other: Unicode.Scalar in [ "\n", "\u{2028}", "\u{85}", "\u{F700}" ] {
			XCTAssertEqual(numbers(other), [], "\(other.value)")
		}
	}
}
