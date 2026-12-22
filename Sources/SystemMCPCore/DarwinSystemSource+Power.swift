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
        guard let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            throw SystemSourceError.callFailed(function: "IOPSCopyPowerSourcesList", code: -1)
        }
        let descriptions = sources.compactMap { source in
            IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
        }
        return [
            "IOPSGetProvidingPowerSourceType": IOPSGetProvidingPowerSourceType(blob).map {
                .string($0.takeUnretainedValue() as String)
            } ?? .null,
            "IOPSGetTimeRemainingEstimate": .double(IOPSGetTimeRemainingEstimate()),
            "IOPSGetPowerSourceDescription": .array(
                descriptions.map {
                    NativeFields.value(coreFoundation: $0, excluding: Self.isWithheld)
                }),
            "IOPMCopyBatteryInfo": .orFailure {
                var information: Unmanaged<CFArray>?
                let status = IOPMCopyBatteryInfo(mach_port_t(MACH_PORT_NULL), &information)
                return NativeFields.value(
                    coreFoundation: try Self.published(information, status, by: "IOPMCopyBatteryInfo"),
                    excluding: Self.isWithheld)
            },
        ]
    }

    static func requirePublished(_ status: IOReturn, by function: String) throws {
        if status == kIOReturnNotFound || status == kIOReturnUnsupported {
            throw SystemSourceError.notPublished(function: function)
        }
        guard status == kIOReturnSuccess else {
            throw SystemSourceError.callFailed(function: function, code: status)
        }
    }

    private static func published<Reading>(
        _ reading: Unmanaged<Reading>?, _ status: IOReturn, by function: String
    ) throws -> Reading {
        try requirePublished(status, by: function)
        guard let reading else { throw SystemSourceError.unexpectedShape(function: function) }
        return reading.takeRetainedValue()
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
        [
            "ProcessInfo.thermalState": .string(Self.thermalStateName(ProcessInfo.processInfo.thermalState)),
            "ProcessInfo.isLowPowerModeEnabled": .bool(ProcessInfo.processInfo.isLowPowerModeEnabled),
            "IOPMGetThermalWarningLevel": .orFailure {
                var level: UInt32 = 0
                let status = IOPMGetThermalWarningLevel(&level)
                try Self.requirePublished(status, by: "IOPMGetThermalWarningLevel")
                return .int(Int(level))
            },
            "IOPMCopyCPUPowerStatus": .orFailure {
                var limits: Unmanaged<CFDictionary>?
                let status = IOPMCopyCPUPowerStatus(&limits)
                return NativeFields.value(
                    coreFoundation: try Self.published(limits, status, by: "IOPMCopyCPUPowerStatus"))
            },
        ]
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
