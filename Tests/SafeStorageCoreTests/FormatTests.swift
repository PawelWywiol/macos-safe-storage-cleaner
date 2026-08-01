import Foundation
import Testing

@testable import SafeStorageCore

@Suite("Format")
struct FormatTests {

    /// The bug this guards: on a Mac set to English with a Polish region (`en_PL`) the system
    /// formatter wrote "0 bytes" into Polish sentences while still using a Polish decimal comma.
    @Test("Byte units are Polish regardless of the system locale")
    func bytesAreLocalised() {
        #expect(
            Format.bytes(0)
                == 0.formatted(.byteCount(style: .file).locale(.init(identifier: "pl_PL"))))
        #expect(!Format.bytes(0).contains("byte"))
        #expect(!Format.bytes(512).contains("byte"))
        #expect(Format.bytes(3_770_000_000).contains("GB"))
    }

    @Test(
        "Polish picks one of three forms",
        arguments: [
            (1, "pozycja"), (2, "pozycje"), (3, "pozycje"), (4, "pozycje"),
            (5, "pozycji"), (11, "pozycji"),
            // The teens take the "many" form even though they end in 2–4.
            (12, "pozycji"), (13, "pozycji"), (14, "pozycji"),
            (22, "pozycje"), (25, "pozycji"), (101, "pozycji"), (102, "pozycje"),
            (0, "pozycji"),
        ])
    func plurals(count: Int, expected: String) {
        #expect(Format.form(count, "pozycja", "pozycje", "pozycji") == expected)
        #expect(Format.count(count, "pozycja", "pozycje", "pozycji") == "\(count) \(expected)")
    }
}
