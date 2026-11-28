// SPDX-License-Identifier: BSD-2-Clause
// Every test lives in this one serialized suite (the files extend it): `Heap.failAfter` and
// `SharedDebug.live` are process-wide, so a failure-injection or live-count test must not
// overlap any test that allocates (docs/design/ALLOC.md §2, SHARED.md §2).
import Testing

@Suite(.serialized) struct AmlSuite {}
