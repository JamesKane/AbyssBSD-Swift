# Collections: ordered maps, sets and deques without ARC

- Status: **Accepted** by the owner, 2026-11-28 (§4: a sorted `UniqueArray` first, a named struct per
  tuple key). Slice `new/collections#1` (PORTING_SPEC §6).
- Module: `Collections` in `abyss-support`, tier lib. 133 slices wait for it.

## 1. What it replaces

`Dictionary` and `Set` are copy-on-write and ARC-backed, so they are forbidden in kernel,
loader and lib code. `UniqueArray` and `UniqueBox` are ARC-free: probed 2026-11-28 on 6.4.0,
both arches, with only `posix_memalign`/`swift_slowAlloc` live. The baseline's use (greps,
2026-11-28):

| Rust | Uses | Where |
|---|---:|---|
| `BTreeMap` | 382 | `kernel` (24 files), `lib/amdgpu` (13), `sys/vfs`, `sys/inet`, `sys/bus`, `lib/ufs`, `sys/net`, `sys/drm`, `sys/acpi`, `sys/vm`, … |
| `BTreeSet` | 69 | the same crates |
| `VecDeque` | 132 | queues: `push_back` 75, `pop_front` 62, `push_front` 16 |
| `HashMap` | 17 | none in `lib/`; decided with the kernel split (PORTING_SPEC §4.4) |

- **Keys** are almost all integers (`u32` 39, `u64` 27, `usize` 23, `i32` 10, `u16` 8),
  tuples of integers (`(u64, u64)`, `(u32, u64)`, …) and id newtypes (`NodeId`, `ObjId`, …).
  `String` keys appear only in test code, plus one map in `lib/devtree` (`classes`), whose port
  defines its own fixed-size name key.
- **Operations:** `entry` / `or_insert` (134 / 12), `range` / `range_mut` (91 / 13),
  `retain` (166, Vec's included), `split_off` (34, Vec's included), reverse iteration (`rev`
  74, `next_back` 7), and `pop_first` (1).

## 2. Design (as proposed; §6 is the API as built, and wins where they differ)

### 2.1 Element rules

- `Key: Comparable & BitwiseCopyable`. That covers integers and id newtypes. A Rust tuple key
  becomes a small `@frozen struct` with a lexicographic `<`, since Swift tuples aren't
  `Comparable` types.
- `Value: ~Copyable` is allowed. Rust's values are often owners (`Box`, `Vec`, structs with
  `Drop`), and the containers move them.
- The containers are themselves `~Copyable`: no implicit copies, like Rust.

### 2.2 `OrderedMap<Key, Value>` (for `BTreeMap`)

```swift
public struct OrderedMap<Key: Comparable & BitwiseCopyable, Value: ~Copyable>: ~Copyable {
    public init()
    public var count: Int { get }
    public var isEmpty: Bool { get }
    @discardableResult mutating func insert(_ k: Key, _ v: consuming Value) -> Value?   // BTreeMap::insert
    mutating func remove(_ k: Key) -> Value?                                           // remove
    func contains(_ k: Key) -> Bool
    func withValue<R, E>(_ k: Key, _ body: (borrowing Value) throws(E) -> R) throws(E) -> R?   // get
    mutating func update<R, E>(_ k: Key, _ body: (inout Value) throws(E) -> R) throws(E) -> R? // get_mut
    mutating func update<R, E>(_ k: Key, orInsert make: () -> Value,                           // entry().or_insert_with()
                               _ body: (inout Value) throws(E) -> R) throws(E) -> R
    func forEach<E>(in r: some RangeExpression<Key>, reversed: Bool = false,                  // range, rev
                    _ body: (Key, borrowing Value) throws(E) -> Bool) throws(E)               //   (false stops)
    mutating func updateEach<E>(in r: …, _ body: (Key, inout Value) throws(E) -> Bool) throws(E) // range_mut
    var first: Key? { get }; var last: Key? { get }                                   // first/last_key_value
    mutating func removeFirst() -> (key: Key, value: Value)?                          // pop_first
    mutating func removeAll(where p: (Key, borrowing Value) -> Bool)                  // retain (inverted)
    mutating func split(from k: Key) -> OrderedMap                                    // split_off
    func lowerBound(_ k: Key) -> Key?; func upperBound(_ k: Key) -> Key?             // range(k..).next()
}
```

- Closures, not iterators. A borrowing closure visits values in place, which `~Copyable` values
  need, and it is the guide's kernel style (no iterator chains). `for … in` over a copyable
  view can come later, if 6.4's `Iterable` makes it cheap.
- Iteration order is key order, the same as `BTreeMap`. Code that depends on that order ports
  unchanged.
- `OrderedSet<Element>` is the same storage with no values.

**Probed 2026-11-28** (scratch `omap.swift`, both arches): this shape, with `~Copyable` values
that have a `deinit`, `insert(at:)` on `UniqueArray`, and borrowing range visits, compiles
ARC-free with only the heap allocator live.

### 2.3 `Deque<Element>` (for `VecDeque`)

```swift
public struct Deque<Element: ~Copyable>: ~Copyable {
    mutating func append(_ e: consuming Element)          // push_back
    mutating func prepend(_ e: consuming Element)         // push_front
    mutating func popFirst() -> Element?                  // pop_front
    mutating func popLast() -> Element?                   // pop_back
    var count: Int { get }; var isEmpty: Bool { get }
    func withElement<R>(at i: Int, _ body: (borrowing Element) -> R) -> R   // index
    func forEach<E>(_ body: (borrowing Element) throws(E) -> Bool) throws(E)
    mutating func removeAll(where p: (borrowing Element) -> Bool)           // retain (inverted)
}
```

The implementation is two `UniqueArray`s, a front stack and a back stack. When the front runs
out, the back is reversed into it. That gives amortised O(1) at both ends and O(1) indexing, with
**no `unsafe`**. A ring buffer over raw storage can replace it if profiling asks.

### 2.4 Allocation failure

Rust's `BTreeMap::insert` and `VecDeque::push_back` are infallible: allocation failure goes to
the global allocation-error handler, which panics. **Parity:** the plain operations trap on
allocation failure too, with the same message the Rust panic gives. Where the Rust code used
`try_reserve`, the port calls `reserve(_:) throws(AllocError)` first.

**Amended 2026-11-28 (ADR-0009).** The trap needs the kernel runtime's strong `swift_slowAlloc`
(`lib/rt`, S3). Until then, a failing `posix_memalign` makes Embedded growth dereference null,
because the 6.4.0 runtime's weak `swift_slowAlloc` ignores the failure
(`tools/probes/alloc-failure/`). `AllocError` and the fallible growth live in the `Alloc`
module (docs/design/ALLOC.md). Of these types, only `Deque` needs it, for the 3
`VecDeque::try_reserve` sites. `Deque` is re-based on `Alloc.TryArray` and gains
`reserve(_:) throws(AllocError)`; Collections keeps zero `unsafe`.

## 3. Tests

- Model tests against Swift's own `Dictionary`/`Array` on the host: random operation sequences
  from a fixed seed, checking the contents after every step. Every operation is covered,
  including ranges at their edges, empty and full ranges, `reversed`, and `split`.
- Values with a `deinit` that counts drops: nothing is leaked or dropped twice across `insert`
  (replace), `remove`, `split`, `removeAll(where:)`, and the container's own `deinit`.
- `tools/dev embedded Collections` on both arches, with no ARC.

## 4. Decisions (made 2026-11-28; the chosen option is marked)

1. **Structure of `OrderedMap`/`OrderedSet`.** Choose one:
   - **(a) A sorted `UniqueArray` first. CHOSEN.** Insertion and removal are O(n)
     (`memmove`), lookup is a binary search. It is simple and cache-friendly, and needs no
     `unsafe`. For maps under about 1,000 entries it is usually faster than a B-tree. The API
     above doesn't reveal the structure, so a B-tree can replace it later without touching any
     slice.
   - **(b) A B-tree now**, the same structure as Rust's `BTreeMap`. It is O(log n) everywhere,
     but it is roughly 800 lines of delicate code with `~Copyable` values, needs node storage
     (more `unsafe`), and holds up the 133 slices that wait for this module.
   - The risk in (a) is a large, hot map: a VM map with thousands of entries, or a name cache.
     The performance gates in S4–S7 (2% of FreeBSD) would catch it, so the recommendation is (a)
     plus a benchmark in the module (insert, lookup and range scan at 10, 1,000 and 100,000
     entries). Swap the structure when a phase's gate names a map.
2. **Tuple keys. CHOSEN: a small named struct per key shape** ( the names document the
   meaning, such as `(inode, offset)`), or one generic `Pair<A, B>` key type for all of them.

## 5. Built (2026-11-28)

- `OrderedMap`, `OrderedSet` and `Deque` are in `Packages/abyss-support/Sources/Collections`. The
  model and drop-count tests are in `Tests/CollectionsTests`, and an Embedded client (kernel-style
  uses: owners as values, range walks, a split, a tuple-key struct, a work queue) is in
  `EmbeddedClients/Collections`. It is ARC-free on both arches.
- **Benchmark** (release, random `UInt64` keys, `ABYSS_BENCH=1 swift test -c release --filter
  benchmarkOrderedMap`), per operation:

  | entries | insert | lookup |
  |---:|---:|---:|
  | 10 | 199 ns | 20 ns |
  | 1,000 | 65 ns | 12 ns |
  | 100,000 | 2.2 µs | 39 ns |

  The sorted array is competitive up to a few thousand entries. An insert-heavy map in the
  100,000 range is about 10× a B-tree's insert, and that is the case the S4–S7 performance gates
  will name.
- **6.4 limits porters will meet** (record new ones here):
  - optional chaining on a `~Copyable` optional (`map.remove(k)?.id`) is refused ("consumed
    more than once"). Bind it with `if let`, or use `withValue`;
  - `Optional.map` needs a copyable payload;
  - `#expect` can't take an expression over a `~Copyable` value. Compute into a local first
    (idioms guide §8.3).

## 6. API as built (authoritative for porters)

The independent review (cycle 1, 2026-11-28) changed the following from §2:

| Rust | `OrderedMap` / `OrderedSet` |
|---|---|
| `insert`, `remove`, `contains_key`, `get`, `get_mut` | `insert(k, v) -> Value?`, `remove(k) -> Value?`, `contains(k)`, `withValue(k) { }`, `update(k) { }` (and `map[k]` for copyable values) |
| `entry(k).or_insert_with(f)` then a change | `update(k, orInsert: { f() }) { v in … }`. `make` is non-throwing, as Rust's `FnOnce` is, and runs before the map changes |
| `range(a..b)`, `range(..=b)`, `range((Excluded(a), Unbounded))`, `.rev()` | `forEach(from: .included(a), to: .excluded(b), reversed:) { k, v in …; return true }` (`false` stops); `updateEach(...)` for `range_mut`. Inverted bounds, or `excluded(x)` to `excluded(x)`, trap, as Rust's `range` panics |
| `first_key_value`, `last_key_value`, `pop_first`, `pop_last` | `firstKey`, `lastKey`, `removeFirst() -> Entry?`, `removeLast()`; the set's are `first`, `last`, `removeFirst()`, `removeLast()` |
| `range(k..).next()`, `range(..k).next_back()` | `firstKey(atLeast:)`, `firstKey(greaterThan:)`, `lastKey(atMost:)`, `lastKey(lessThan:)`; the set's drop `Key` (`first(atLeast:)`, …) |
| `retain(f)` / `retain_mut(f)` | `removeAll { k, v in !f(k, v) }`: **the test is inverted**, it visits in **ascending** order as Rust's does, the value is `inout`, and it may throw (what was not visited is kept) |
| `split_off(&k)` | `split(from: k)` |

| Rust | `Deque` |
|---|---|
| `push_back`, `push_front`, `pop_front`, `pop_back` | `append`, `prepend`, `popFirst`, `popLast`. **Pops never allocate** |
| `front()`, `back()`, `front_mut()`, `back_mut()` | `withFirst { }`, `withLast { }`, `updateFirst { }`, `updateLast { }` (nil if empty) |
| `d[i]`, `get_mut(i)` | `withElement(at: i) { }`, `updateElement(at: i) { }` |
| `iter()`, `.rev()` | `forEach(reversed:) { e in …; return true }` |
| `retain` / `retain_mut` | `removeAll { e in !f(e) }`, front to back, in place, with no allocation |
| `with_capacity`, `reserve(n)` | `Deque(capacity:)`, `reserveCapacity(count + n)`: the argument is a **total**, not Rust's additional. Only a push that grows allocates |
| `try_reserve(n)` | `try reserve(n)`: additional, as Rust's; throws `AllocError.noMemory` and leaves the deque unchanged |

- `Deque` is a ring buffer over `Alloc.TryArray<Element?>`, not the two stacks of §2.3: the two
  stacks allocated during refills, which kernel code popping under a lock must never do. The
  `QueuePops.swift` Embedded client proves pops, peeks and `removeAll(where:)` allocate nothing on
  both arches.
- §2.4's `reserve(_:) throws(AllocError)` was not built with the first version: 6.4's
  `UniqueArray` has no fallible growth to build it on. Since `new/alloc` (ADR-0009,
  docs/design/ALLOC.md), `Deque` is re-based on `Alloc.TryArray` and has it, with the failure
  tests of ALLOC.md §5.

### 6.4 compiler hazards found while building (porters: avoid these shapes)

- **In generic `~Copyable` code, swapping a `UniqueArray` element with a fresh local
  miscompiles**: a double drop and a crash at `-Onone`, a leak when the local is just dropped,
  and a compiler crash at `-O`. Concrete code, `take()`, a consuming parameter, slot-to-slot
  swaps, and plain `inout` swaps are all correct. The reproducer and the results table are in
  `tools/probes/` (reduced after review cycle 2). The module now has no `swap` at all.
- `#expect(throws:)` around a typed-throws closure that mutates a captured `~Copyable` value
  crashes the compiler ("failed to produce diagnostic"). Use `do throws(E) { } catch { }`.
- One typed-throws `E` shared by two closure parameters doesn't infer. Keep one of them
  non-throwing, or annotate the closure's type.
