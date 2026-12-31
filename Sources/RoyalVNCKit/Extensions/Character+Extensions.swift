#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Character {
	/// Also true for spaces, and for marks that come without the letter they belong to.
	/// Thai and Hindi keyboards have keys for those.
	var isPrintable: Bool {
		guard !isASCII else { return true }

		return switch unicodeScalars.first?.properties.generalCategory {
			case .control, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned, nil: false
			default: true
		}
	}
}
