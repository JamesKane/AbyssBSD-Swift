// SPDX-License-Identifier: BSD-2-Clause
#if !hasFeature(Embedded)
import Shared
import Synchronization

@main struct Main {
    static func main() {
        var bytes = UniqueArray<UInt8>()
        var i: UInt8 = 0
        while i < 64 { bytes.append(i == 10 || i == 30 ? 0x5b : (i == 40 ? 0x14 : i)); i += 1 }
        do {
            var it = Interp()
            let n = it.load(bytes.span)
            print("after load: live", sharedLive.load(ordering: .relaxed))            // 1
            let rc: Int?? = it.ns.withObject(n) { o in
                switch o { case .method(let m): return m.data.referenceCount; default: return nil }
            }
            print("table refs", rc as Any)                                             // 1
            let made = it.invoke(n, depth: 0)
            print("made", made, "after invoke: live", sharedLive.load(ordering: .relaxed)) // 6, 0 (method removed itself; temps freed)
            let n2 = it.load(bytes.span)
            let a = SharedBytes(copying: bytes.span)
            let b: SharedBytes? = a.clone()
            print("eq", equalConnection(b, a.clone()), "ident", a.isIdentical(to: b!), "refs", a.referenceCount, "live", sharedLive.load(ordering: .relaxed)) // true true 2 2
            _ = n2
        }
        print("end: live", sharedLive.load(ordering: .relaxed))                        // 0
    }
}
#endif
