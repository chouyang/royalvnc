#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

final class Queue<T>: @unchecked Sendable {
	private var list = [T]()
	private var head = 0
	private let lock = NSLock()

	func enqueue(_ element: T) {
		lock.lock()
		defer { lock.unlock() }

		if head == list.count {
			list.removeAll(keepingCapacity: true)
			head = 0
		}
		list.append(element)
	}

	func enqueueReplacingLast(
		_ element: T,
		where shouldReplace: (T) -> Bool
	) {
		lock.lock()
		defer { lock.unlock() }

		if head < list.count, shouldReplace(list[list.count - 1]) {
			list[list.count - 1] = element
			return
		}

		if head == list.count {
			list.removeAll(keepingCapacity: true)
			head = 0
		}
		list.append(element)
	}

	func dequeue() -> T? {
		lock.lock()
		defer { lock.unlock() }

		guard head < list.count else { return nil }
		let element = list[head]
		head += 1

		if head > 32, head * 2 >= list.count {
			list.removeFirst(head)
			head = 0
		}

		return element
	}

	func clear() {
		lock.lock()
		defer { lock.unlock() }
		list.removeAll()
		head = 0
	}

	func peek() -> T? {
		lock.lock()
		defer { lock.unlock() }

		guard head < list.count else { return nil }
		return list[head]
	}

	var isEmpty: Bool {
		lock.lock()
		defer { lock.unlock() }
		return head >= list.count
	}
}
