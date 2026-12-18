import Foundation
import IOKit

extension DarwinSystemSource {

    public func disks() throws -> [Record] {
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator)
        guard status == KERN_SUCCESS else {
            throw SystemSourceError.callFailed(function: "IOServiceGetMatchingServices", code: status)
        }
        defer { IOObjectRelease(iterator) }

        var devices: [Record] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS,
                let statistics = IORegistryEntryCreateCFProperty(
                    service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                let name = Self.bsdName(beneath: service),
                (statistics as? [String: Any])?["Bytes (Read)"] != nil
            else { continue }
            devices.append([
                Field.busName: .string(name),
                "IORegistryEntryGetRegistryEntryID": NativeFields.integerValue(entryID),
                "Statistics": NativeFields.value(coreFoundation: statistics),
            ])
        }
        return devices
    }

    private static func bsdName(beneath driver: io_registry_entry_t) -> String? {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(driver, kIOServicePlane, &children) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            if let name = IORegistryEntryCreateCFProperty(
                child, Field.busName as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            {
                return name
            }
        }
        return nil
    }
}
