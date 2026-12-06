import Foundation

public struct LoadedDocument: Sendable {
    public let text: String
    public let wasTruncated: Bool
    public let originalByteCount: Int?
    public let maxBytes: Int

    public init(text: String, wasTruncated: Bool, originalByteCount: Int?, maxBytes: Int) {
        self.text = text
        self.wasTruncated = wasTruncated
        self.originalByteCount = originalByteCount
        self.maxBytes = maxBytes
    }
}

public enum DocumentLoader {
    public static let defaultMaxBytes = 4 * 1024 * 1024 // 4 MiB

    /// Reads up to `maxBytes` from `url` safely (detecting truncation via `maxBytes + 1`),
    /// honoring UTF-8/UTF-16 BOMs and trimming incomplete trailing multibyte sequences so
    /// truncated UTF-8 never falls back to garbled UTF-16.
    public static func load(from url: URL, maxBytes: Int = defaultMaxBytes) throws -> LoadedDocument {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let rawRead = try handle.read(upToCount: maxBytes + 1) ?? Data()
        let wasTruncated = rawRead.count > maxBytes
        var data = wasTruncated ? rawRead.prefix(maxBytes) : rawRead[...]

        var originalByteCount: Int?
        if wasTruncated {
            var st = stat()
            if fstat(handle.fileDescriptor, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
                originalByteCount = Int(st.st_size)
            }
        }

        let text = decodeSafely(data: &data, wasTruncated: wasTruncated)
        return LoadedDocument(
            text: text,
            wasTruncated: wasTruncated,
            originalByteCount: originalByteCount,
            maxBytes: maxBytes
        )
    }

    /// Exposed for unit tests to verify truncation decoding directly on raw byte buffers.
    public static func decodeSafely(data slice: inout Data.SubSequence, wasTruncated: Bool) -> String {
        let bytes = [UInt8](slice.prefix(3))

        // UTF-8 BOM
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            var body = slice.dropFirst(3)
            if wasTruncated { trimIncompleteUTF8Tail(&body) }
            if let s = String(data: Data(body), encoding: .utf8) { return s }
            return String(decoding: body, as: UTF8.self)
        }

        // UTF-16 LE BOM
        if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
            var body = slice.dropFirst(2)
            if wasTruncated && body.count % 2 == 1 { body = body.dropLast() }
            if let s = String(data: Data(body), encoding: .utf16LittleEndian) { return s }
        }

        // UTF-16 BE BOM
        if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
            var body = slice.dropFirst(2)
            if wasTruncated && body.count % 2 == 1 { body = body.dropLast() }
            if let s = String(data: Data(body), encoding: .utf16BigEndian) { return s }
        }

        // Default: UTF-8 (trim incomplete trailing multibyte sequence if truncated)
        var utf8Slice = slice
        if wasTruncated {
            trimIncompleteUTF8Tail(&utf8Slice)
        }
        if let utf8 = String(data: Data(utf8Slice), encoding: .utf8) {
            return utf8
        }

        // Fallback to ISO-Latin-1 (lossless byte-to-char, never misinterprets UTF-8 as CJK UTF-16)
        if let latin1 = String(data: Data(slice), encoding: .isoLatin1) {
            return latin1
        }
        return String(decoding: slice, as: UTF8.self)
    }

    private static func trimIncompleteUTF8Tail(_ data: inout Data.SubSequence) {
        guard !data.isEmpty else { return }

        // Look back up to 4 bytes for the start of the final UTF-8 sequence.
        let maxLookback = min(4, data.count)
        let tailStart = data.index(data.endIndex, offsetBy: -maxLookback)
        let tail = [UInt8](data[tailStart..<data.endIndex])

        var idx = tail.count - 1
        var continuationCount = 0
        while idx >= 0 && (tail[idx] & 0xC0) == 0x80 {
            continuationCount += 1
            idx -= 1
        }

        // Trailing orphaned continuation bytes with no lead byte in window
        if idx < 0 {
            data = data.dropLast(continuationCount)
            return
        }

        let lead = tail[idx]
        let expectedLength: Int
        if lead < 0x80 {
            expectedLength = 1
        } else if (lead & 0xE0) == 0xC0 {
            expectedLength = 2
        } else if (lead & 0xF0) == 0xE0 {
            expectedLength = 3
        } else if (lead & 0xF8) == 0xF0 {
            expectedLength = 4
        } else {
            // Invalid lead byte at end of truncated slice
            data = data.dropLast(continuationCount + 1)
            return
        }

        let actualLength = continuationCount + 1
        if actualLength < expectedLength {
            data = data.dropLast(actualLength)
        }
    }
}
