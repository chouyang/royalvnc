#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension VNCFramebuffer {
	struct ColorMap {
		let colors: [LocalPixel]
        let colorsCount: Int

		/// - Parameter former: The server may send only the colors that have changed.
		init(entries: VNCProtocol.SetColourMapEntries,
			 former: ColorMap?) {
			let firstIndex = Int(entries.firstColour)
			var colors = former?.colors ?? []

			let missingColors = firstIndex + entries.colors.count - colors.count

			if missingColors > 0 {
				colors += repeatElement(LocalPixel(red: 0, green: 0, blue: 0), count: missingColors)
			}

			for (idx, entry) in entries.colors.enumerated() {
				colors[firstIndex + idx] = LocalPixel(red: entry.redUInt8,
													  green: entry.greenUInt8,
													  blue: entry.blueUInt8)
			}

			self.colors = colors
            self.colorsCount = colors.count
		}
	}
}

extension VNCFramebuffer.ColorMap {
	func colorAt(_ index: Int) -> VNCFramebuffer.LocalPixel? {
		guard index >= 0,
			  index < colorsCount else {
			return nil
		}

		let color = colors[index]

		return color
	}
}
