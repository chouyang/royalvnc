#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// A one-consumer asynchronous signal. Signals coalesce, which is sufficient
/// for waking a worker that drains an independently synchronized queue.
final class AsyncSignal: @unchecked Sendable {
	private let lock = NSLock()
	private var isPending = false
	private var continuation: CheckedContinuation<Void, Never>?

	func signal() {
		lock.lock()
		if let continuation {
			self.continuation = nil
			lock.unlock()
			continuation.resume()
		} else {
			isPending = true
			lock.unlock()
		}
	}

	func wait() async {
		await withCheckedContinuation { continuation in
			lock.lock()
			if isPending {
				isPending = false
				lock.unlock()
				continuation.resume()
			} else {
				precondition(self.continuation == nil)
				self.continuation = continuation
				lock.unlock()
			}
		}
	}
}
