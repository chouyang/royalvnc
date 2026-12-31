#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// A value that several threads use.
final class Locked<Value>: @unchecked Sendable {
	private let lock = NSLock()
	private var _value: Value

	init(_ value: Value) {
		_value = value
	}

	var value: Value {
		get {
			lock.lock()
			defer { lock.unlock() }

			return _value
		}
		set {
			_ = exchange(newValue)
		}
	}

	/// - Returns: The value before.
	func exchange(_ newValue: Value) -> Value {
		lock.lock()
		defer { lock.unlock() }

		let former = _value

		_value = newValue

		return former
	}
}
