import XCTest
@testable import BrisaKit

final class CodecTests: XCTestCase {
    func testFourCCRoundTrip() {
        XCTAssertEqual(FourCC.encode("FNum"), 0x464E_756D)
        XCTAssertEqual(FourCC.decode(0x464E_756D), "FNum")
        XCTAssertEqual(FourCC.decode(FourCC.encode("FS! ")), "FS! ")
        XCTAssertEqual(FourCC.encode("ui8"), FourCC.encode("ui8 "), "short codes are space padded")
    }

    func testFloatIsLittleEndian() {
        // 2500.0f = 0x451C4000 → little-endian bytes 00 40 1C 45
        XCTAssertEqual(SMCCodec.decode(type: "flt ", bytes: [0x00, 0x40, 0x1C, 0x45]), 2500)
        XCTAssertEqual(SMCCodec.encode(type: "flt ", value: 2500), [0x00, 0x40, 0x1C, 0x45])
    }

    func testFpe2() {
        // 1200 RPM * 4 = 4800 = 0x12C0
        XCTAssertEqual(SMCCodec.decode(type: "fpe2", bytes: [0x12, 0xC0]), 1200)
        XCTAssertEqual(SMCCodec.encode(type: "fpe2", value: 1200), [0x12, 0xC0])
    }

    func testSp78Signed() {
        XCTAssertEqual(SMCCodec.decode(type: "sp78", bytes: [0x2A, 0x80]), 42.5)
        XCTAssertEqual(SMCCodec.decode(type: "sp78", bytes: [0xFF, 0x00]), -1)
        XCTAssertEqual(SMCCodec.encode(type: "sp78", value: 42.5), [0x2A, 0x80])
    }

    func testIntegers() {
        XCTAssertEqual(SMCCodec.decode(type: "ui8 ", bytes: [2]), 2)
        XCTAssertEqual(SMCCodec.decode(type: "ui16", bytes: [0x01, 0x00]), 256)
        XCTAssertEqual(SMCCodec.decode(type: "ui32", bytes: [0, 0, 0x04, 0xD2]), 1234)
        XCTAssertEqual(SMCCodec.decode(type: "si8 ", bytes: [0xFF]), -1)
        XCTAssertEqual(SMCCodec.encode(type: "ui8 ", value: 1), [1])
    }

    func testUnknownTypesReturnNil() {
        XCTAssertNil(SMCCodec.decode(type: "{fds", bytes: [1, 2, 3]))
        XCTAssertNil(SMCCodec.decode(type: "flt ", bytes: [1, 2]))
        XCTAssertNil(SMCCodec.encode(type: "ch8*", value: 1))
    }

    func testNaNIsRejected() {
        let nan = Float.nan.bitPattern
        let bytes = [UInt8(nan & 0xFF), UInt8((nan >> 8) & 0xFF), UInt8((nan >> 16) & 0xFF), UInt8(nan >> 24)]
        XCTAssertNil(SMCCodec.decode(type: "flt ", bytes: bytes))
    }
}

final class ClassifierTests: XCTestCase {
    func testSMCGroups() {
        XCTAssertEqual(SensorClassifier.group(smcKey: "Tp09"), .cpu)
        XCTAssertEqual(SensorClassifier.group(smcKey: "Te05"), .cpu)
        XCTAssertEqual(SensorClassifier.group(smcKey: "Tg0D"), .gpu)
        XCTAssertEqual(SensorClassifier.group(smcKey: "TB0T"), .battery)
        XCTAssertEqual(SensorClassifier.group(smcKey: "TH0x"), .storage)
        XCTAssertEqual(SensorClassifier.group(smcKey: "TaLP"), .airflow)
        XCTAssertEqual(SensorClassifier.group(smcKey: "TQ0Z"), .other, "unknown T keys still appear")
        XCTAssertNil(SensorClassifier.group(smcKey: "F0Ac"))
        XCTAssertNil(SensorClassifier.group(smcKey: "T"))
    }

    func testHIDGroups() {
        XCTAssertEqual(SensorClassifier.group(hidName: "pACC MTR Temp Sensor3"), .cpu)
        XCTAssertEqual(SensorClassifier.group(hidName: "GPU MTR Temp Sensor1"), .gpu)
        XCTAssertEqual(SensorClassifier.group(hidName: "NAND CH0 temp"), .storage)
        XCTAssertEqual(SensorClassifier.group(hidName: "gas gauge battery"), .battery)
        XCTAssertEqual(SensorClassifier.group(hidName: "PMU tdie1"), .soc)
        XCTAssertTrue(SensorClassifier.isCalibration(hidName: "PMU2 tcal"))
        XCTAssertFalse(SensorClassifier.isCalibration(hidName: "PMU tdie1"))
        XCTAssertEqual(SensorClassifier.displayName(hidName: "pACC MTR Temp Sensor3"), "CPU P-core 3")
    }
}
