#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// One of the displays of a computer that has several.
public struct VNCDisplay: Equatable, Sendable {
	public let id: UInt32

	/// Its place among the others, in pixels. Negative for one to the left of or
	/// above a Mac's main display.
	public let x: Int
	public let y: Int

	public let width: Int
	public let height: Int

	public let isMain: Bool
}

extension VNCDisplay {
	init(screen: VNCScreen, isMain: Bool) {
		self.init(id: screen.id,
				  x: Int(screen.frame.x),
				  y: Int(screen.frame.y),
				  width: Int(screen.frame.width),
				  height: Int(screen.frame.height),
				  isMain: isMain)
	}
}
