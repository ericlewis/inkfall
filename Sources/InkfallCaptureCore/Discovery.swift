import Foundation

private func unique<T>(_ matches: [T], _ what: String) throws -> T {
    guard matches.count == 1 else {
        throw DiscoveryError("expected exactly one \(what), found \(matches.count)")
    }
    return matches[0]
}

// Only read file-backed instructions in a thin, little-endian arm64 __TEXT.
private func textSegment(_ data: Data) throws -> (base: Int, length: Int) {
    try data.withUnsafeBytes { bytes in
        func read<T: FixedWidthInteger>(_ offset: Int, as: T.Type) -> T {
            T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
        }
        guard bytes.count >= 32, read(0, as: UInt32.self) == 0xfeed_facf,
            read(4, as: UInt32.self) == 0x0100_000c
        else {
            throw DiscoveryError("discovery requires a thin arm64 Mach-O image")
        }
        var offset = 32
        for _ in 0..<read(16, as: UInt32.self) {
            guard offset + 8 <= bytes.count else { break }
            let size = Int(read(offset + 4, as: UInt32.self))
            guard size >= 8, offset + size <= bytes.count else { break }
            if read(offset, as: UInt32.self) == 0x19, size >= 72,  // LC_SEGMENT_64
                bytes[offset + 8..<offset + 24].elementsEqual("__TEXT\0\0\0\0\0\0\0\0\0\0".utf8),
                read(offset + 40, as: UInt64.self) == 0,
                let base = Int(exactly: read(offset + 24, as: UInt64.self)),
                let length = Int(exactly: read(offset + 48, as: UInt64.self)),
                length >= 4, length <= bytes.count,
                base <= Int.max - length - (1 << 33)
            {  // room for signed arm64 page displacements
                return (base, length)
            }
            offset += size
        }
        throw DiscoveryError("missing or invalid __TEXT segment")
    }
}

private func signed(_ bits: UInt32, _ width: Int) -> Int {
    Int(Int32(bitPattern: bits << (32 - width)) >> (32 - width))
}

private func branch(_ pc: Int, _ word: UInt32, link: Bool = false) -> Int? {
    // BL and B use signed 26-bit displacements in instruction units.
    guard word >> 26 == (link ? 0b100101 : 0b000101) else { return nil }
    return pc + 4 * signed(word, 26)
}

package struct MeterSites: Equatable {
    package let update: UInt64
    package let store: UInt64
    package init(update: UInt64, store: UInt64) {
        self.update = update
        self.store = store
    }
}

struct DiscoveryImage {
    let base: Int
    let uuid: String
    private let length: Int
    private let data: Data
    private var methods: [String: [Int]] = [:]
    private var ends: [Int: Int] = [:]
    private var refs: [Int: String] = [:]

    init(_ file: URL) throws {
        // dyld_info resolves relative Objective-C methods and chained bindings.
        let data = try Data(contentsOf: file)
        let report = try discoveryOutput(
            [
                "/usr/bin/xcrun", "dyld_info", "-arch", "arm64", "-uuid", "-objc",
                "-function_starts", "-section", "__DATA", "__objc_selrefs",
                "-section", "__DATA", "__objc_classrefs", "-section", "__DATA_CONST", "__got",
                file.path,
            ], checking: "dyld metadata for \(file.path)", timeout: 15)
        try self.init(data: data, report: report)
    }

    init(data: Data, report: Data) throws {
        self.data = data
        (base, length) = try textSegment(data)
        var ids = [UUID]()
        var inStarts = false
        var previous: Int?
        for line in [UInt8](report).split(separator: 10) {
            let text = line.drop { $0 == 32 || $0 == 9 }
            if text.elementsEqual("-function_starts:".utf8) {
                inStarts = true
                continue
            }
            if text.elementsEqual("-objc:".utf8) {
                inStarts = false
                continue
            }
            if text.count == 36, let id = UUID(uuidString: String(decoding: text, as: UTF8.self)) {
                ids.append(id)
                continue
            }
            guard text.starts(with: "0x".utf8), let space = text.firstIndex(of: 32),
                let pc = Int(String(decoding: text[..<space].dropFirst(2), as: UTF8.self), radix: 16)
            else {
                continue
            }
            if inStarts {
                guard pc % 4 == 0, pc >= base, pc < base + length,
                    previous.map({ $0 < pc }) ?? true
                else {
                    throw DiscoveryError("invalid function bounds in image text")
                }
                if let previous { ends[previous] = pc }
                previous = pc
                continue
            }
            let name = String(decoding: text[space...].drop { $0 == 32 }, as: UTF8.self)
            if line.first == 48 {  // Unindented addresses are section bindings.
                guard refs.updateValue(name, forKey: pc) == nil else {
                    throw DiscoveryError("duplicate image binding")
                }
            } else if name.hasPrefix("-["), let end = name.firstIndex(of: "]") {
                methods[String(name[..<end].dropFirst(2)), default: []].append(pc)
            }
        }
        let id = try unique(ids, "image UUID")
        uuid = id.uuidString.replacingOccurrences(of: "-", with: "")
        guard uuid.contains(where: { $0 != "0" }) else { throw DiscoveryError("zero image UUID") }
    }

    func requireProtocolMarkers() throws {
        for marker in ["computer.commands", "command_id", "text1", "upsert_tasks", "spoken_summary"] {
            guard data.range(of: Data("\0\(marker)\0".utf8), in: 0..<length) != nil else {
                throw DiscoveryError("missing Skydive event marker: \(marker)")
            }
        }
    }

    private func method(_ name: String) throws -> Int {
        let start = try unique(methods[name] ?? [], name)
        guard ends[start] != nil else { throw DiscoveryError("no function bounds for \(name)") }
        return start
    }

    private func word(_ pc: Int) throws -> UInt32 {
        guard pc % 4 == 0, pc >= base, pc <= base + length - 4 else {
            throw DiscoveryError("instruction outside image text")
        }
        return data.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: pc - base, as: UInt32.self))
        }
    }

    // Address loaded by ADRP Xn, page followed by LDR Xregister, [Xn, #imm].
    private func reference(_ pc: Int, _ register: UInt32) throws -> String? {
        let page = try word(pc)
        let load = try word(pc + 4)
        guard page & 0x9f00_0000 == 0x9000_0000, load & 0xffc0_0000 == 0xf940_0000,
            (load >> 5) & 31 == page & 31, load & 31 == register
        else { return nil }
        let pages = ((page >> 5) & 0x7ffff) << 2 | ((page >> 29) & 3)
        let slot = (pc & ~4095) + signed(pages, 21) * 4096 + Int((load >> 10) & 4095) * 8
        return refs[slot]
    }

    private func stub(_ pc: Int?, _ symbol: String) throws -> Bool {
        // Only x16 may be written before BR x16. Preserve arguments and LR.
        guard let pc, try word(pc) & 31 == 16, try reference(pc, 16) == symbol else { return false }
        return try word(pc + 8) == 0xd61f_0200
    }

    private func calls(_ start: Int) throws -> [(pc: Int, target: Int)] {
        var result = [(Int, Int)]()
        for pc in stride(from: start, to: ends[start]!, by: 4) {
            if let target = branch(pc, try word(pc), link: true) { result.append((pc, target)) }
        }
        return result
    }

    // A separate, optional capability. A compiler change here must never
    // prevent the verified WebRTC receive path from handling new requests.
    func meterSites() throws -> MeterSites {
        let draw = try method("_TtC7Skydive16BlossomMetalView drawInMTKView:")
        for marker in [
            "MicrophoneMeter", "SpeechEnvelope", "speechLevel", "speakingThreshold",
            "idleThreshold", "speaking",
        ] {
            guard data.range(of: Data("\0\(marker)\0".utf8)) != nil else {
                throw DiscoveryError("missing orb metadata")
            }
        }
        var matches = [MeterSites]()
        for (_, callee) in try calls(draw) {
            guard let end = ends[callee], end - callee <= 16_384 else { continue }
            let ops = try stride(from: callee, to: end, by: 4).map(word)
            func find(_ sequence: [UInt32]) -> Int? {
                let hits = ops.indices.filter { ops[$0...].starts(with: sequence) }
                return hits.count == 1 ? hits[0] : nil
            }
            // Read the previous bit, choose 8 or 4 percent, then compare
            // d13 with d12. Only the resulting Boolean in w8 may be sampled.
            guard let load = find([0x3876_6b19]), ops[..<load].contains(0xd63f_0320),
                let threshold = find([
                    0x7100_033f, 0x5280_0108, 0x5280_0089, 0x9a88_1134,
                    0x9e62_0280, 0xd2e8_0b28, 0x9e67_0101, 0x1e61_180d,
                    0x1e6c_21a0, 0x1a9f_87e1,
                ]),
                let store = find([0x1e6c_21a0, 0x1a9f_87e8, 0x3836_6b08]),
                load < threshold, threshold + 10 < store
            else { continue }

            // Both tests enter the material update. The steady redraw path
            // must skip it and jump directly back to the same FCMP/CSET.
            let updates = ((threshold + 10)..<store).filter { i in
                guard i >= 7, ops[i - 7] == 0x3600_00e0, ops[i - 4] == 0x3700_0088,
                    ops[i - 3] == 0x3940_2328, ops[i - 2] == 0x7100_051f,
                    ops[i - 1] & 0xff00_001f == 0x5400_0001,
                    ops[i...].starts(with: [0xad45_9a70, 0xad44_9e71, 0xad00_1e86, 0xad01_4690])
                else { return false }
                let bypass = i - 1 + signed(ops[i - 1] >> 5, 19)
                guard bypass > store + 2, bypass + 5 < ops.count,
                    ops[bypass...].starts(with: [0x4eae_1dc0, 0x4eab_1d61, 0xad45_9a70, 0xad44_9e71, 0xf940_4676])
                else { return false }
                return branch((bypass + 5) * 4, ops[bypass + 5]) == store * 4
            }
            guard updates.count == 1, let update = updates.first else { continue }
            matches.append(
                MeterSites(
                    update: UInt64(callee - base + update * 4),
                    store: UInt64(callee - base + (store + 2) * 4)))
        }
        return try unique(matches, "orb update and speaking store")
    }

    // x0 must carry the original buffer on every supported path to the call.
    // A join retains only register copies common to all incoming paths.
    private func verifyReceiver(_ start: Int, call: Int, argument: UInt32) throws {
        var paths = [start: Set([argument])]
        for pc in stride(from: start, to: ends[start]!, by: 4) {
            let op = try word(pc)
            let direct = branch(pc, op)
            var jump = direct
            if op & 0xff00_0000 == 0x5400_0000 || op & 0x7e00_0000 == 0x3400_0000 {  // B.cond / CBZ
                jump = pc + 4 * signed(op >> 5, 19)
            } else if op & 0x7e00_0000 == 0x3600_0000 {  // TBZ / TBNZ
                jump = pc + 4 * signed(op >> 5, 14)
            }
            // Even after the call, reject jumps that could re-enter it.
            if jump.map({ (start...min(pc, call)).contains($0) }) == true || op & 0xffff_fc1f == 0xd61f_0000 {
                throw DiscoveryError("unsupported receive-path loop or indirect jump")
            }
            guard pc < call, var copies = paths.removeValue(forKey: pc) else { continue }
            let rd = op & 31
            let rn = (op >> 5) & 31
            let rm = (op >> 16) & 31
            let target = branch(pc, op, link: true)
            var next = [pc + 4]
            if op & 0xffe0_ffe0 == 0xaa00_03e0 {  // MOV Xd, Xm
                if copies.contains(rm), rd != 31 { copies.insert(rd) } else { copies.remove(rd) }
            } else if target != nil || op & 0xffff_fc1f == 0xd63f_0000 {  // BL / BLR
                let retained = try copies.contains(0) && stub(target, "_objc_retain")
                copies.formIntersection(19...28)  // callee-saved registers
                if retained { copies.insert(0) }
            } else if let jump {
                next = direct != nil ? [jump] : [pc + 4, jump]
            } else if rn == 31, [0xa980_0000, 0xa900_0000, 0x6d80_0000].contains(op & 0xffc0_0000) {
                // STP to the stack preserves register values.
            } else if op & 0x9f00_0000 == 0x9000_0000  // ADRP
                || [0x1100_0000, 0x1200_0000, 0x0b00_0000].contains(op & 0x1f00_0000)  // ALU
                || op & 0x3b00_0000 == 0x3900_0000 || [0x3800_0000, 0x3820_0800].contains(op & 0x3b20_0c00)
            {
                copies.remove(rd)  // Treat Rt as written, even on stores.
            } else {
                throw DiscoveryError("unsupported receive-path instruction")
            }
            for dest in next where (start...call).contains(dest) {
                paths[dest] = paths[dest]?.intersection(copies) ?? copies
            }
        }
        guard paths[call]?.contains(0) == true else {
            throw DiscoveryError("unverified receive-path buffer argument")
        }
    }

    func receiveReturn() throws -> Int {
        let entry = try method("_TtC18SkydiveTransceiver15TransceiverPeer dataChannel:didReceiveMessageWithBuffer:")
        // Search only the delegate and its immediate local callees.
        var paths: [(via: Int?, start: Int)] = [(nil, entry)]
        for (pc, target) in try calls(entry) where ends[target] != nil { paths.append((pc, target)) }
        var sites: [(Int?, Int, Int, Int)] = []
        for (via, start) in paths {
            for (pc, dest) in try calls(start) where try reference(dest, 1) == "\"data\"" {
                sites.append((via, start, pc, dest))
            }
        }
        let (via, start, call, dest) = try unique(sites, "receive-path call to data")
        let page = try word(dest) & 31
        guard page == 1 || (8...17).contains(page), try stub(dest + 8, "_objc_msgSend"),
            call + 4 < ends[start]!
        else {
            throw DiscoveryError("unverified receive-path data dispatch")
        }
        if let via { try verifyReceiver(entry, call: via, argument: 3) }
        try verifyReceiver(start, call: call, argument: via == nil ? 3 : 0)
        return call + 4
    }

    func getterDispatch() throws -> Int {
        let start = try method("LKRTCDataBuffer data")
        let site = ends[start]! - 4
        guard site == start + 56,
            try reference(start + 4, 0) == "_OBJC_CLASS_$_NSData",
            try reference(site - 8, 1) == "\"dataWithBytes:length:\"",
            try stub(branch(site, word(site)), "_objc_msgSend")
        else {
            throw DiscoveryError("unrecognized LKRTCDataBuffer data tail dispatch")
        }
        // Accept only the known leaf shape. Field offsets, binding addresses
        // and scratch registers can move, while the argument roles stay fixed.
        let words = try stride(from: start, to: site, by: 4).map(word)
        let buf = words[0] & 31
        let storage = words[4] & 31
        let offset = words[7] & 31
        let classPage = words[1] & 31
        let selectorPage = words[12] & 31
        func load(_ i: Int, _ dst: UInt32, _ src: UInt32) -> Bool {
            words[i] & 0xffc0_03ff == 0xf940_0000 | (src << 5) | dst
        }
        guard Set([buf, storage, offset]).count == 3,
            [buf, storage, offset, classPage].allSatisfy({ (8...17).contains($0) }),
            classPage != buf, selectorPage == 1 || (8...17).contains(selectorPage),
            words[0] == 0xaa00_03e0 | buf,  // MOV buf, x0
            load(3, buf, buf), load(4, storage, buf),
            words[5] == 0xb400_00a0 | storage,  // CBZ storage, empty
            load(6, storage, storage), load(7, offset, buf),
            words[8] == 0x8b00_0002 | (storage << 5) | (offset << 16),  // ADD x2, storage, offset
            words[9] == 0x1400_0002, words[10] == 0xd280_0002,  // B length / empty: MOV x2, #0
            load(11, 3, buf), Set([4, 7, 11].map { words[$0] >> 10 }).count == 3
        else {
            throw DiscoveryError("unrecognized getter arguments or link register")
        }
        return site
    }
}
