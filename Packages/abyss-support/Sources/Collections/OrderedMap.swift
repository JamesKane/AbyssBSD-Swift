// SPDX-License-Identifier: BSD-2-Clause
// New: the ARC-free replacement for Rust's BTreeMap (docs/design/COLLECTIONS.md).
//
// A sorted UniqueArray of keys beside a UniqueArray of values (the owner's choice,
// 2026-11-28): lookup is a binary search, insertion and removal move the tail (O(n)). The
// API does not reveal the structure, so a B-tree can replace it when a performance gate
// names a map. Iteration is in key order, as BTreeMap's. Access is by borrowing closures,
// because values may be ~Copyable owners.
//
// Allocation failure traps, as Rust's infallible BTreeMap::insert panics through the
// allocation-error handler.

/// A key's position within a range: the lower and upper bounds of a Rust range.
@frozen
public enum KeyBound<Key: Comparable> {
    case unbounded, included(Key), excluded(Key)
}

extension KeyBound: Sendable where Key: Sendable {}

/// Rust's `range` panics when the start is after the end, or when both bounds exclude the
/// same key; so does this (it is a caller's bug, not untrusted input).
@inlinable
func checkBounds<Key: Comparable>(_ lower: KeyBound<Key>, _ upper: KeyBound<Key>) {
    switch (lower, upper) {
    case (.included(let a), .included(let b)), (.included(let a), .excluded(let b)), (.excluded(let a), .included(let b)):
        precondition(a <= b, "range start is greater than range end")
    case (.excluded(let a), .excluded(let b)):
        precondition(a < b, "range start and end are equal and excluded")
    default: break
    }
}

/// An ordered map from `Key` to `Value`, for `BTreeMap<Key, Value>`.
@frozen
public struct OrderedMap<Key: Comparable & BitwiseCopyable, Value: ~Copyable>: ~Copyable {
    @usableFromInline var keys: UniqueArray<Key>
    @usableFromInline var values: UniqueArray<Value>

    /// One key and its value, as `pop_first` returns them.
    @frozen
    public struct Entry: ~Copyable {
        public var key: Key
        public var value: Value
        @inlinable public init(key: Key, value: consuming Value) { self.key = key; self.value = value }
    }

    @inlinable
    public init() {
        keys = UniqueArray()
        values = UniqueArray()
    }

    @inlinable public var count: Int { keys.count }
    @inlinable public var isEmpty: Bool { keys.isEmpty }

    /// The first index whose key is not less than `key`, and whether that key is `key`.
    @inlinable
    func search(_ key: Key) -> (index: Int, found: Bool) {
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if keys[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        return (lo, lo < keys.count && keys[lo] == key)
    }

    /// The first index whose key is greater than `key`.
    @inlinable
    func upperIndex(_ key: Key) -> Int {
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if keys[mid] <= key { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The indices of the keys within the bounds.
    @inlinable
    func indices(_ lower: KeyBound<Key>, _ upper: KeyBound<Key>) -> Range<Int> {
        checkBounds(lower, upper)
        let start: Int = switch lower {
        case .unbounded: 0
        case .included(let k): search(k).index
        case .excluded(let k): upperIndex(k)
        }
        let end: Int = switch upper {
        case .unbounded: keys.count
        case .included(let k): upperIndex(k)
        case .excluded(let k): search(k).index
        }
        return start..<max(start, end)
    }

    // MARK: Lookup and update

    /// Inserts `value` for `key`, and returns the value it replaced, as `BTreeMap::insert`.
    @inlinable @discardableResult
    public mutating func insert(_ key: Key, _ value: consuming Value) -> Value? {
        let (i, found) = search(key)
        if found {
            // Not `swap(&values[i], &value)`: that shape is the 6.4 hazard (PORTING_SPEC §4.4).
            // Remove and insert keep the capacity, so this never allocates.
            let old = values.remove(at: i)
            values.insert(value, at: i)
            return old
        }
        keys.insert(key, at: i)
        values.insert(value, at: i)
        return nil
    }

    /// Removes `key` and returns its value, as `BTreeMap::remove`.
    @inlinable @discardableResult
    public mutating func remove(_ key: Key) -> Value? {
        let (i, found) = search(key)
        guard found else { return nil }
        _ = keys.remove(at: i)
        return values.remove(at: i)
    }

    @inlinable
    public func contains(_ key: Key) -> Bool { search(key).found }

    /// Calls `body` with `key`'s value, as `BTreeMap::get`; nil if there is none.
    @inlinable
    public func withValue<R, E: Error>(_ key: Key, _ body: (borrowing Value) throws(E) -> R) throws(E) -> R? {
        let (i, found) = search(key)
        guard found else { return nil }
        return try body(values[i])
    }

    /// Calls `body` with `key`'s value to change it, as `BTreeMap::get_mut`; nil if there is none.
    @inlinable
    public mutating func update<R, E: Error>(_ key: Key, _ body: (inout Value) throws(E) -> R) throws(E) -> R? {
        let (i, found) = search(key)
        guard found else { return nil }
        return try body(&values[i])
    }

    /// Calls `body` with `key`'s value, inserting `make()` first if there is none:
    /// `entry(key).or_insert_with(make)` and then the change.
    @inlinable
    public mutating func update<R, E: Error>(_ key: Key, orInsert make: () -> Value,
                                            _ body: (inout Value) throws(E) -> R) throws(E) -> R {
        let (i, found) = search(key)
        if !found {
            // Make the value before touching the map, so the map is whole whatever `make` does.
            let value = make()
            keys.insert(key, at: i)
            values.insert(value, at: i)
        }
        return try body(&values[i])
    }

    // MARK: Ordered access

    /// The smallest key, as `first_key_value`.
    @inlinable public var firstKey: Key? { keys.isEmpty ? nil : keys[0] }
    /// The largest key, as `last_key_value`.
    @inlinable public var lastKey: Key? { keys.isEmpty ? nil : keys[keys.count - 1] }

    /// The smallest key not less than `key`: `range(key..).next()`.
    @inlinable public func firstKey(atLeast key: Key) -> Key? {
        let i = search(key).index
        return i < keys.count ? keys[i] : nil
    }
    /// The smallest key greater than `key`: `range((Excluded(key), Unbounded)).next()`.
    @inlinable public func firstKey(greaterThan key: Key) -> Key? {
        let i = upperIndex(key)
        return i < keys.count ? keys[i] : nil
    }
    /// The largest key not greater than `key`: `range(..=key).next_back()`.
    @inlinable public func lastKey(atMost key: Key) -> Key? {
        let i = upperIndex(key)
        return i > 0 ? keys[i - 1] : nil
    }
    /// The largest key less than `key`: `range(..key).next_back()`.
    @inlinable public func lastKey(lessThan key: Key) -> Key? {
        let i = search(key).index
        return i > 0 ? keys[i - 1] : nil
    }

    /// Removes and returns the entry with the smallest key, as `pop_first`.
    @inlinable
    public mutating func removeFirst() -> Entry? {
        guard !keys.isEmpty else { return nil }
        let k = keys.remove(at: 0)
        return Entry(key: k, value: values.remove(at: 0))
    }

    /// Removes and returns the entry with the largest key, as `pop_last`.
    @inlinable
    public mutating func removeLast() -> Entry? {
        guard let v = values.popLast() else { return nil }
        return Entry(key: keys.removeLast(), value: v)
    }

    // MARK: Visiting

    /// Calls `body` for each entry within the bounds, in key order (or reversed), until it
    /// returns false: `range(..)` and `range(..).rev()`.
    @inlinable
    public func forEach<E: Error>(from lower: KeyBound<Key> = .unbounded, to upper: KeyBound<Key> = .unbounded,
                                  reversed: Bool = false,
                                  _ body: (Key, borrowing Value) throws(E) -> Bool) throws(E) {
        let r = indices(lower, upper)
        if reversed {
            var i = r.upperBound
            while i > r.lowerBound { i -= 1; if try !body(keys[i], values[i]) { return } }
        } else {
            var i = r.lowerBound
            while i < r.upperBound { if try !body(keys[i], values[i]) { return }; i += 1 }
        }
    }

    /// The same, changing each value: `range_mut(..)`.
    @inlinable
    public mutating func updateEach<E: Error>(from lower: KeyBound<Key> = .unbounded, to upper: KeyBound<Key> = .unbounded,
                                             reversed: Bool = false,
                                             _ body: (Key, inout Value) throws(E) -> Bool) throws(E) {
        let r = indices(lower, upper)
        if reversed {
            var i = r.upperBound
            while i > r.lowerBound { i -= 1; if try !body(keys[i], &values[i]) { return } }
        } else {
            var i = r.lowerBound
            while i < r.upperBound { if try !body(keys[i], &values[i]) { return }; i += 1 }
        }
    }

    /// Removes every entry for which `shouldRemove` is true: `retain` / `retain_mut` with the
    /// test inverted. Entries are visited in ascending key order, as Rust's `retain` visits
    /// them, so ordered side effects in the closure port unchanged. The closure may change the
    /// values it keeps. One compaction pass: O(n). Unlike Rust's, the removed values are
    /// dropped after the pass, not as it goes (Deque's drop as it goes): it shows only when a
    /// value's `deinit` has side effects that interleave with the closure's.
    @inlinable
    public mutating func removeAll<E: Error>(where shouldRemove: (Key, inout Value) throws(E) -> Bool) throws(E) {
        var kept = 0
        var i = 0
        defer {
            // Whatever was not visited (a throw) is kept; then drop the removed tail.
            while i < keys.count { if kept != i { keys.swapAt(kept, i); values.swapAt(kept, i) }; kept += 1; i += 1 }
            while keys.count > kept { _ = keys.removeLast(); _ = values.removeLast() }
        }
        while i < keys.count {
            let remove = try shouldRemove(keys[i], &values[i])
            if !remove {
                if kept != i { keys.swapAt(kept, i); values.swapAt(kept, i) }
                kept += 1
            }
            i += 1
        }
    }

    /// Removes every entry.
    @inlinable
    public mutating func removeAll() {
        keys.removeAll()
        values.removeAll()
    }

    /// Moves the entries with keys not less than `key` into a new map and returns it,
    /// as `split_off(&key)`.
    @inlinable
    public mutating func split(from key: Key) -> OrderedMap {
        let i = search(key).index
        var tail = OrderedMap()
        // Pop the tail (reversed), then reverse it in place: O(n), and no element is copied.
        while keys.count > i {
            tail.keys.append(keys.removeLast())
            tail.values.append(values.removeLast())
        }
        var a = 0, b = tail.keys.count - 1
        while a < b { tail.keys.swapAt(a, b); tail.values.swapAt(a, b); a += 1; b -= 1 }
        return tail
    }
}

extension OrderedMap where Value: Copyable {
    /// `key`'s value, as `BTreeMap::get(..).copied()`.
    @inlinable
    public subscript(key: Key) -> Value? {
        let (i, found) = search(key)
        return found ? values[i] : nil
    }
}

extension OrderedMap.Entry: Copyable where Value: Copyable {}
