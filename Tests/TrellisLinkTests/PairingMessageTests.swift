import Foundation
import XCTest

@testable import TrellisLink

final class PairingMessageTests: XCTestCase {
    func testHelloRoundTripsWithStableKeys() throws {
        let hello = PairingHello(deviceName: "Work iPhone", platform: .iPhone, appVersion: "1.0 (1)")
        let data = try hello.encoded()
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"appVersion":"1.0 (1)","deviceName":"Work iPhone","linkVersion":1,"platform":"iPhone"}"#)
        XCTAssertEqual(try PairingHello.decode(data), hello)
    }

    func testHelloRefusesOversizedInputBeforeDecoding() {
        let huge = PairingHello(deviceName: String(repeating: "x", count: PairingHello.maximumEncodedSize), platform: .iPad, appVersion: "1")
        XCTAssertThrowsError(try huge.encoded()) { XCTAssertEqual($0 as? PairingMessageError, .tooLarge) }
        XCTAssertThrowsError(try PairingHello.decode(Data(count: PairingHello.maximumEncodedSize + 1))) { XCTAssertEqual($0 as? PairingMessageError, .tooLarge) }
    }

    func testHelloRefusesUnknownPlatform() {
        let data = Data(#"{"appVersion":"1","deviceName":"x","linkVersion":1,"platform":"watch"}"#.utf8)
        XCTAssertThrowsError(try PairingHello.decode(data))
    }

    func testOutcomeRawValuesAreStable() {
        XCTAssertEqual(PairingOutcome.allRawValues, ["approved", "declined", "expired", "alreadyUsed", "unsupportedVersion"])
    }

    func testDeviceNameRemovesControlsAndBidiOverrides() {
        XCTAssertEqual(DeviceName.display("Work\u{1B}[31m iPhone"), "Work [31m iPhone")
        XCTAssertEqual(DeviceName.display("evil\u{202E}gnp.exe"), "evilgnp.exe")
        XCTAssertEqual(DeviceName.display("  Work \n\t iPhone  "), "Work iPhone")
        XCTAssertEqual(DeviceName.display("a\u{200B}b\u{FEFF}c"), "abc")
        XCTAssertEqual(DeviceName.display("evil\u{061C}\u{2067}gnp\u{2069}.exe\u{E0041}\u{AD}"), "evilgnp.exe", "every format character goes")
        XCTAssertEqual(DeviceName.display("👨‍👩‍👧 iPad"), "👨‍👩‍👧 iPad", "zero-width joiners in emoji stay")
        XCTAssertNil(DeviceName.display("\u{0}\u{7}\u{202E} \n"))
    }

    func testDeviceNameTruncatesByCharacter() {
        let long = String(repeating: "é", count: 100)
        let shown = DeviceName.display(long)
        XCTAssertEqual(shown?.count, DeviceName.maximumCharacters)
        XCTAssertEqual(shown?.last, "…")
        XCTAssertEqual(DeviceName.display(String(repeating: "a", count: DeviceName.maximumCharacters)), String(repeating: "a", count: DeviceName.maximumCharacters))
    }
}

extension PairingOutcome {
    fileprivate static var allRawValues: [String] { [PairingOutcome.approved, .declined, .expired, .alreadyUsed, .unsupportedVersion].map(\.rawValue) }
}
