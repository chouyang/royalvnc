#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public extension VNCConnection {
	/// How much of the picture's quality to give up for speed.
	enum PictureQuality: String, CaseIterable, Codable, Sendable {
		/// As good as the network allows at the moment.
		case automatic
		case fast
		case balanced
		case best
	}

	/// Can be changed at any time. A change takes effect after the next picture.
	/// Nil uses the color depth of the settings and never changes anything.
	var pictureQuality: PictureQuality? {
		get { quality.wanted }
		set { quality.wanted = newValue }
	}
}

extension VNCConnection {
	/// Macs compress without loss, so fewer colors are the only way to a smaller
	/// picture. Other servers keep all colors and compress with more or less loss.
	func pixelFormat(for level: PictureQualityLevel?) -> VNCProtocol.PixelFormat {
		guard let level, state.isAppleRemoteDesktop else {
			return .init(depth: settings.colorDepth.rawValue)
		}

		return level.pixelFormat
	}

	/// Pictures in the format so far can still arrive after this: a Mac answers a
	/// single request with one for each of its displays.
	func changePictureQuality(to level: PictureQualityLevel) throws {
		let isBetter = quality.level.map { level.rawValue > $0.rawValue } ?? true

		logger.logDebug("Changing picture quality to \(level)")
		quality.level = level

		if state.isAppleRemoteDesktop {
			let pixelFormat = pixelFormat(for: level)

			state.pixelFormat = pixelFormat
			framebuffer?.changeSourcePixelFormat(pixelFormat)
			enqueueClientToServerMessage(VNCProtocol.SetPixelFormat(pixelFormat: pixelFormat))
		} else {
			enqueueClientToServerMessage(VNCProtocol.SetEncodings(encodingTypes: try orderedEncodingTypes()))
		}

		if isBetter {
			// What is on the screen already should get better, too.
			state.incrementalUpdatesEnabled = false
		}

		enqueueFramebufferUpdateRequest()
	}
}

enum PictureQualityLevel: Int {
	case fast
	case balanced
	case best
}

extension PictureQualityLevel {
	/// Always 32 bits per pixel, with each color at the top of its own byte. There
	/// is no telling which level's format a picture has that arrives around a
	/// change. This way it can be read as either, and only looks a bit darker or
	/// coarser. The unused bits are zero and compress well.
	var pixelFormat: VNCProtocol.PixelFormat {
		let bits: UInt8 = switch self {
			case .fast: 4
			case .balanced: 5
			case .best: 8
		}
		let max: UInt16 = (1 << bits) - 1
		let unusedBits = 8 - bits

		return .init(bitsPerPixel: 32,
					 depth: bits * 3,
					 bigEndian: false,
					 trueColor: true,
					 redMax: max,
					 greenMax: max,
					 blueMax: max,
					 redShift: 16 + unusedBits,
					 greenShift: 8 + unusedBits,
					 blueShift: unusedBits)
	}

	/// Nil asks for pictures without loss.
	var jpegQualityLevel: VNCPseudoEncodingType? {
		switch self {
			case .fast: .jpegQualityLevel2
			case .balanced: .jpegQualityLevel6
			case .best: nil
		}
	}

	/// About how many times larger pictures are than those of the level below.
	var growth: Double {
		self == .best ? 4 : 2
	}
}

/// The level in use, and the one that should be.
final class PictureQualityControl: @unchecked Sendable {
	private let lock = NSLock()
	private var _wanted: VNCConnection.PictureQuality?

	var wanted: VNCConnection.PictureQuality? {
		get {
			lock.lock()
			defer { lock.unlock() }

			return _wanted
		}
		set {
			lock.lock()
			defer { lock.unlock() }

			_wanted = newValue
		}
	}

	// Everything below is for the task that receives the updates.
	var level: PictureQualityLevel?
	private var adaptive = AdaptivePictureQuality()

	var wantedLevel: PictureQualityLevel? {
		switch wanted {
			case .automatic: adaptive.level
			case .fast: .fast
			case .balanced: .balanced
			case .best: .best
			case nil: level
		}
	}

	func pictureArrived(after seconds: Double,
						showing share: Double,
						at time: Double) {
		guard let level else { return }

		if wanted != .automatic {
			adaptive = .init(level: level)
		} else if adaptive.level == level {
			adaptive.pictureArrived(after: seconds, showing: share, at: time)
		}
	}
}

/// Picks a level by how long the pictures take to arrive.
struct AdaptivePictureQuality {
	private(set) var level = PictureQualityLevel.balanced

	/// A picture that takes longer is one that the user has to wait for.
	private static let slow = 0.1
	/// What a better one would have to stay below. Less, so that the level
	/// doesn't change back and forth.
	private static let quick = 0.06
	private static let shortestPatience = 3.0

	private var slowPictures = 0
	private var lastSlowPicture = -Double.infinity
	/// Since when a better picture would have been quick, too.
	private var quickSince: Double?
	/// How long that has to go on. Doubles each time it was too optimistic.
	private var patience = Self.shortestPatience
	private var lastRaise = -Double.infinity
	private var wholeScreenSeconds = 0.0
	/// The next picture is the whole screen again, for the better level.
	private var expectsRefresh = false

	init(level: PictureQualityLevel = .balanced) {
		self.level = level
	}

	/// - Parameter share: How much of the screen the picture shows, up to 1.
	mutating func pictureArrived(after seconds: Double,
								 showing share: Double,
								 at time: Double) {
		let isRefresh = expectsRefresh

		expectsRefresh = false

		if share > 0.2 {
			wholeScreenSeconds = seconds / share
		}

		if seconds > Self.slow, !isRefresh {
			slowPictures = time - lastSlowPicture < 2 ? slowPictures + 1 : 1
			lastSlowPicture = time

			if slowPictures >= 2 || seconds > 1,
			   let lower = PictureQualityLevel(rawValue: level.rawValue - 1) {
				if time - lastRaise < 15 {
					patience = min(patience * 2, 60)
				}

				level = lower
				slowPictures = 0
				quickSince = nil

				return
			}
		}

		guard let higher = PictureQualityLevel(rawValue: level.rawValue + 1) else {
			if time - lastRaise > 60 {
				patience = Self.shortestPatience
			}

			return
		}

		guard seconds * higher.growth < Self.quick || isRefresh else {
			quickSince = nil

			return
		}

		let start = quickSince ?? time

		quickSince = start

		if time - start >= patience,
		   wholeScreenSeconds * higher.growth < 0.5 {
			level = higher
			lastRaise = time
			quickSince = nil
			expectsRefresh = true
		}
	}
}
