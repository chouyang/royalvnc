#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension VNCProtocol {
    struct ZlibEncoding: VNCFrameEncoding {
		let encodingType = VNCFrameEncodingType.zlib.rawValue

		let zStream: ZlibStream

		private let pixels = PixelMemory()
    }
}

/// Memory for decompressed pixels, kept from one rectangle to the next. Getting
/// and clearing it anew for a large desktop takes as long as filling it.
private final class PixelMemory {
	private var memory = UnsafeMutableRawBufferPointer(start: nil, count: 0)

	func reserve(_ count: Int) -> UnsafeMutableRawBufferPointer {
		if memory.count < count {
			memory.deallocate()
			memory = .allocate(byteCount: count, alignment: 16)
		}

		return .init(rebasing: memory[..<count])
	}

	deinit {
		memory.deallocate()
	}
}

extension VNCProtocol.ZlibEncoding {
	/// Large enough to be worth waking up for, small enough that decompressing
	/// keeps up with the network instead of starting after it.
	private static let pieceSize = 1024 * 64

    func decodeRectangle(_ rectangle: VNCProtocol.Rectangle,
                         framebuffer: VNCFramebuffer,
                         connection: NetworkConnectionReading,
                         logger: VNCLogger) async throws {
		var remainingBytes = Int(try await connection.readUInt32())

		let totalRAWBytes = Int(rectangle.width) * Int(rectangle.height) * framebuffer.sourceProperties.bytesPerPixel

		let output = pixels.reserve(max(totalRAWBytes, 1))
		var count = 0

		while remainingBytes > 0 {
			let length = min(remainingBytes, Self.pieceSize)
			let piece = try await connection.read(minimumLength: length,
												  maximumLength: length)

			remainingBytes -= piece.count

			do {
				try zStream.decompress(piece, into: output, count: &count)
			} catch {
				throw VNCError.protocol(.frameDecode(encodingType: encodingType, underlyingError: error))
			}
		}

        guard count == totalRAWBytes else {
			throw VNCError.protocol(.invalidData)
        }

		let region = rectangle.region

        framebuffer.update(region: region,
                           pixels: .init(output))

		framebuffer.didUpdate(region: region)
    }
}

extension VNCProtocol.ZlibEncoding {
	static func retrieveCompressedData(connection: NetworkConnectionReading,
									   mostBytes: Int,
									   logger: VNCLogger) async throws -> Data {
		let compressedBytesToRead = Int(try await connection.readUInt32())

		guard compressedBytesToRead <= mostBytes else {
			throw VNCError.protocol(.invalidData)
		}

		guard compressedBytesToRead > 0 else {
			logger.logDebug("Nothing to Zlib download, skipping")

			return .init()
		}

		let chunkSize = 1024 * 16

		let compressedData = try await connection.readBuffered(length: compressedBytesToRead,
															   minimumChunkSize: 1,
															   maximumChunkSize: chunkSize)

		guard !compressedData.isEmpty else {
			throw VNCError.protocol(.noData)
		}

		guard compressedData.count == compressedBytesToRead else {
			throw VNCError.protocol(.invalidData)
		}

		return compressedData
	}
}
