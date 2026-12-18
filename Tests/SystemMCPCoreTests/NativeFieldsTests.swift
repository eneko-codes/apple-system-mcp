import CoreFoundation
import Darwin
import Foundation
import Testing

@testable import SystemMCPCore

@Suite("Native fields")
struct NativeFieldsTests {
    @Test("A C structure becomes an object under its member names, with text, nested structures and byte arrays")
    func structure() throws {
        var info = proc_bsdshortinfo()
        info.pbsi_pid = 77
        info.pbsi_comm.0 = 0x61
        info.pbsi_comm.1 = 0x62
        info.pbsi_uid = 501
        let record = NativeFields.record(of: info)
        #expect(record["pbsi_pid"] == .int(77))
        #expect(record["pbsi_comm"] == .string("ab"))
        #expect(record["pbsi_uid"] == .int(501))
        #expect(record["pbsi_rfu"] == nil)

        var statistics = statfs()
        statistics.f_blocks = 10
        let volume = NativeFields.record(of: statistics)
        #expect(volume["f_blocks"] == .int(10))
        #expect(volume["f_fstypename"] == .string(""))
        #expect(volume["f_reserved"] == nil)
        #expect(volume["f_fsid"]?.objectValue?["val"]?.arrayValue?.count == 2)

        var usage = rusage_info_v6()
        usage.ri_uuid.0 = 0xab
        #expect(NativeFields.record(of: usage)["ri_uuid"]?.stringValue?.hasPrefix("ab00") == true)
    }

    @Test("An integer too large for Int is kept as decimal text, never wrapped")
    func largeInteger() {
        #expect(NativeFields.integerValue(UInt64.max) == .string("18446744073709551615"))
        #expect(NativeFields.integerValue(UInt64(5)) == .int(5))
        #expect(NativeFields.integerValue(Int32(-5)) == .int(-5))
    }

    @Test("Property-list values keep their types: booleans, negative and large numbers, dates and nested keys")
    func coreFoundation() throws {
        let dictionary: [String: Any] = [
            "Is Charging": true, "Time to Empty": -1, "Big": NSNumber(value: UInt64.max),
            "Voltage": 12.5, "Name": "InternalBattery-0",
            "Hardware Serial Number": "INVENTED", "List": [1, "x"],
            "Nested": ["Inner": false],
        ]
        let record = NativeFields.record(coreFoundation: dictionary, excluding: { $0 == "Hardware Serial Number" })
        #expect(record["Is Charging"] == .bool(true))
        #expect(record["Time to Empty"] == .int(-1))
        #expect(record["Big"] == .string("18446744073709551615"))
        #expect(record["Voltage"] == .double(12.5))
        #expect(record["Hardware Serial Number"] == nil)
        #expect(record["List"] == .array([.int(1), .string("x")]))
        #expect(record["Nested"]?.objectValue?["Inner"] == .bool(false))
        let date = NativeFields.value(coreFoundation: Date(timeIntervalSince1970: 0))
        #expect(date.stringValue?.hasPrefix("19") == true)
    }

    @Test("A dictionary keyed by numbers, as the assertions are by pid, gets text keys")
    func numericKeys() {
        let record = NativeFields.record(coreFoundation: [NSNumber(value: 42): ["a"]] as NSDictionary)
        #expect(record["42"] == .array([.string("a")]))
    }

    @Test("JSON is compact, with sorted keys and unescaped slashes")
    func json() {
        #expect(NativeFields.json(["b": 1, "a": "/x"]) == #"{"a":"/x","b":1}"#)
    }
}
