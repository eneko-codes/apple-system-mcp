import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

extension DarwinSystemSource {

    static let withheldKeys: Set<String> = [
        kIOPSHardwareSerialNumberKey, kIOPSPowerAdapterSerialNumberKey, kIOPSVendorDataKey,
        kIOPMPSSerialKey,
    ]

    static func isWithheld(_ key: String) -> Bool {
        withheldKeys.contains(key) || key.localizedCaseInsensitiveContains("serial")
    }

    public func powerSources() throws -> Record {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            throw SystemSourceError.callFailed(function: "IOPSCopyPowerSourcesInfo", code: -1)
        }
        let sources = (IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]) ?? []
        let descriptions = sources.compactMap { source in
            IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
        }
        var record: Record = [
            "IOPSGetProvidingPowerSourceType": IOPSGetProvidingPowerSourceType(blob).map {
                .string($0.takeUnretainedValue() as String)
            } ?? .null,
            "IOPSGetTimeRemainingEstimate": .double(IOPSGetTimeRemainingEstimate()),
            "IOPSGetPowerSourceDescription": .array(
                descriptions.map {
                    NativeFields.value(coreFoundation: $0, excluding: Self.isWithheld)
                }),
        ]
        var batteryInfo: Unmanaged<CFArray>?
        if IOPMCopyBatteryInfo(mach_port_t(MACH_PORT_NULL), &batteryInfo) == kIOReturnSuccess,
            let info = batteryInfo?.takeRetainedValue()
        {
            record["IOPMCopyBatteryInfo"] = NativeFields.value(coreFoundation: info, excluding: Self.isWithheld)
        } else {
            record["IOPMCopyBatteryInfo"] = .null
        }
        return record
    }

    public func powerAdapter() throws -> Record? {
        guard let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() else { return nil }
        return NativeFields.record(coreFoundation: details, excluding: Self.isWithheld)
    }

    public func powerAssertions() throws -> (status: Record, byProcess: [Int32: [Value]]) {
        var status: Unmanaged<CFDictionary>?
        let statusResult = IOPMCopyAssertionsStatus(&status)
        guard statusResult == kIOReturnSuccess, let status = status?.takeRetainedValue() else {
            throw SystemSourceError.callFailed(function: "IOPMCopyAssertionsStatus", code: statusResult)
        }
        var byProcess: Unmanaged<CFDictionary>?
        let processResult = IOPMCopyAssertionsByProcess(&byProcess)
        guard processResult == kIOReturnSuccess, let byProcess = byProcess?.takeRetainedValue() else {
            throw SystemSourceError.callFailed(function: "IOPMCopyAssertionsByProcess", code: processResult)
        }
        var grouped: [Int32: [Value]] = [:]
        for (key, entry) in byProcess as NSDictionary {
            guard let number = key as? NSNumber else { continue }
            grouped[number.int32Value] = (entry as? [Any])?.map { NativeFields.value(coreFoundation: $0) } ?? []
        }
        return (NativeFields.record(coreFoundation: status), grouped)
    }

    public func scheduledPowerEvents() throws -> [Value] {
        guard let events = IOPMCopyScheduledPowerEvents()?.takeRetainedValue() else { return [] }
        return ((events as [AnyObject]) as [Any]).map { NativeFields.value(coreFoundation: $0) }
    }

    public func thermal() throws -> Record {
        var record: Record = [
            "ProcessInfo.thermalState": .string(Self.thermalStateName(ProcessInfo.processInfo.thermalState))
        ]
        var level: UInt32 = 0
        record["IOPMGetThermalWarningLevel"] =
            IOPMGetThermalWarningLevel(&level) == kIOReturnSuccess ? .int(Int(level)) : .null
        var cpuPower: Unmanaged<CFDictionary>?
        if IOPMCopyCPUPowerStatus(&cpuPower) == kIOReturnSuccess, let status = cpuPower?.takeRetainedValue() {
            record["IOPMCopyCPUPowerStatus"] = NativeFields.value(coreFoundation: status)
        } else {
            record["IOPMCopyCPUPowerStatus"] = .null
        }
        return record
    }

    static func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
