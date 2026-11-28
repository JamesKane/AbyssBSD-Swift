// SPDX-License-Identifier: BSD-2-Clause
// New: the ARC-free replacement for Rust's BTreeSet (docs/design/COLLECTIONS.md): a sorted
// UniqueArray, with the same structure caveat as OrderedMap.

/// An ordered set of `Element`, for `BTreeSet<Element>`.
@frozen
public struct OrderedSet<Element: Comparable & BitwiseCopyable>: ~Copyable {
    @usableFromInline var elements: UniqueArray<Element>

    @inlinable public init() { elements = UniqueArray() }

    @inlinable public var count: Int { elements.count }
    @inlinable public var isEmpty: Bool { elements.isEmpty }

    @inlinable
    func search(_ e: Element) -> (index: Int, found: Bool) {
        var lo = 0, hi = elements.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if elements[mid] < e { lo = mid + 1 } else { hi = mid }
        }
        return (lo, lo < elements.count && elements[lo] == e)
    }

    @inlinable
    func upperIndex(_ e: Element) -> Int {
        var lo = 0, hi = elements.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if elements[mid] <= e { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Inserts `e`; returns whether it was new, as `BTreeSet::insert`.
    @inlinable @discardableResult
    public mutating func insert(_ e: Element) -> Bool {
        let (i, found) = search(e)
        if !found { elements.insert(e, at: i) }
        return !found
    }

    /// Removes `e`; returns whether it was present, as `BTreeSet::remove`.
    @inlinable @discardableResult
    public mutating func remove(_ e: Element) -> Bool {
        let (i, found) = search(e)
        if found { _ = elements.remove(at: i) }
        return found
    }

    @inlinable public func contains(_ e: Element) -> Bool { search(e).found }

    @inlinable public var first: Element? { elements.isEmpty ? nil : elements[0] }
    @inlinable public var last: Element? { elements.isEmpty ? nil : elements[elements.count - 1] }

    /// The smallest element not less than `e`: `range(e..).next()`.
    @inlinable public func first(atLeast e: Element) -> Element? {
        let i = search(e).index
        return i < elements.count ? elements[i] : nil
    }
    /// The smallest element greater than `e`.
    @inlinable public func first(greaterThan e: Element) -> Element? {
        let i = upperIndex(e)
        return i < elements.count ? elements[i] : nil
    }
    /// The largest element not greater than `e`: `range(..=e).next_back()`.
    @inlinable public func last(atMost e: Element) -> Element? {
        let i = upperIndex(e)
        return i > 0 ? elements[i - 1] : nil
    }
    /// The largest element less than `e`.
    @inlinable public func last(lessThan e: Element) -> Element? {
        let i = search(e).index
        return i > 0 ? elements[i - 1] : nil
    }

    /// Removes and returns the smallest element, as `pop_first`.
    @inlinable public mutating func removeFirst() -> Element? {
        elements.isEmpty ? nil : elements.remove(at: 0)
    }
    /// Removes and returns the largest element, as `pop_last`.
    @inlinable public mutating func removeLast() -> Element? { elements.popLast() }

    /// Calls `body` for each element within the bounds, in order (or reversed), until it
    /// returns false: `range(..)`, `iter()`, `.rev()`.
    @inlinable
    public func forEach<E: Error>(from lower: KeyBound<Element> = .unbounded, to upper: KeyBound<Element> = .unbounded,
                                  reversed: Bool = false, _ body: (Element) throws(E) -> Bool) throws(E) {
        checkBounds(lower, upper)
        let start: Int = switch lower {
        case .unbounded: 0
        case .included(let k): search(k).index
        case .excluded(let k): upperIndex(k)
        }
        let end: Int = switch upper {
        case .unbounded: elements.count
        case .included(let k): upperIndex(k)
        case .excluded(let k): search(k).index
        }
        guard start < end else { return }
        if reversed {
            var i = end
            while i > start { i -= 1; if try !body(elements[i]) { return } }
        } else {
            var i = start
            while i < end { if try !body(elements[i]) { return }; i += 1 }
        }
    }

    /// Removes every element for which `shouldRemove` is true: `retain`, inverted. Elements
    /// are visited in ascending order, as Rust's `retain` visits them. One pass: O(n).
    @inlinable
    public mutating func removeAll<E: Error>(where shouldRemove: (Element) throws(E) -> Bool) throws(E) {
        var kept = 0
        var i = 0
        defer {
            // Whatever was not visited (a throw) is kept; then drop the removed tail.
            while i < elements.count { elements[kept] = elements[i]; kept += 1; i += 1 }
            while elements.count > kept { _ = elements.removeLast() }
        }
        while i < elements.count {
            if try !shouldRemove(elements[i]) { elements[kept] = elements[i]; kept += 1 }
            i += 1
        }
    }

    @inlinable public mutating func removeAll() { elements.removeAll() }

    /// Moves the elements not less than `e` into a new set, as `split_off(&e)`.
    @inlinable
    public mutating func split(from e: Element) -> OrderedSet {
        let i = search(e).index
        var tail = OrderedSet()
        tail.elements.reserveCapacity(elements.count - i)
        for j in i..<elements.count { tail.elements.append(elements[j]) }
        while elements.count > i { _ = elements.removeLast() }
        return tail
    }
}
