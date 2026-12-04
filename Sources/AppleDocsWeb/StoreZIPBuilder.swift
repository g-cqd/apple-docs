/// Minimal STORE-method ZIP builder (matching Bun's `src/lib/zip.js`) for `/api/fonts/family/<id>.zip`.
enum StoreZIPBuilder {
    struct Entry {
        let name: String
        let data: [UInt8]
    }

    static func build(_ entries: [Entry]) -> [UInt8] {
        var local: [UInt8] = []
        var central: [UInt8] = []
        var offset: UInt32 = 0
        for entry in entries {
            let nameBytes = Array(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(truncatingIfNeeded: entry.data.count)
            let nameLen = UInt16(truncatingIfNeeded: nameBytes.count)

            appendCommonHeader(
                &local,
                signature: 0x0403_4B50,
                versionMadeBy: nil,
                crc: crc,
                size: size,
                nameLen: nameLen
            )
            local.append(contentsOf: nameBytes)
            local.append(contentsOf: entry.data)

            appendCommonHeader(
                &central,
                signature: 0x0201_4B50,
                versionMadeBy: 0x031E,
                crc: crc,
                size: size,
                nameLen: nameLen
            )
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE32(&central, 0)
            appendLE32(&central, offset)
            central.append(contentsOf: nameBytes)

            offset &+= UInt32(truncatingIfNeeded: 30 + nameBytes.count + entry.data.count)
        }
        // @dl:disable -- PKZIP EOCD + header binary packing
        let count = UInt16(truncatingIfNeeded: entries.count)
        let centralSize = UInt32(truncatingIfNeeded: central.count)
        var out = local
        out.append(contentsOf: central)
        appendLE32(&out, 0x0605_4B50)
        appendLE16(&out, 0)
        appendLE16(&out, 0)
        appendLE16(&out, count)
        appendLE16(&out, count)
        appendLE32(&out, centralSize)
        appendLE32(&out, offset)
        appendLE16(&out, 0)
        return out
    }

    private static func appendCommonHeader(
        _ out: inout [UInt8],
        signature: UInt32,
        versionMadeBy: UInt16?,
        crc: UInt32,
        size: UInt32,
        nameLen: UInt16
    ) {
        appendLE32(&out, signature)
        if let versionMadeBy { appendLE16(&out, versionMadeBy) }
        appendLE16(&out, 20)
        appendLE16(&out, 0x0800)  // UTF-8 filename flag
        appendLE16(&out, 0)  // STORE
        appendLE16(&out, 0)
        appendLE16(&out, 0x0021)  // fixed DOS date for deterministic ETag
        appendLE32(&out, crc)
        appendLE32(&out, size)
        appendLE32(&out, size)
        appendLE16(&out, nameLen)
        appendLE16(&out, 0)
    }

    // @dl:enable
    private static func appendLE16(_ out: inout [UInt8], _ value: UInt16) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendLE32(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 24) & 0xFF))
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0 ..< 8 {
                crc = (crc & 1) != 0 ? (0xEDB8_8320 ^ (crc >> 1)) : (crc >> 1)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
