import Foundation
import IOKit

private struct SMCVersion {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCPowerLimits {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpu: UInt32 = 0
    var gpu: UInt32 = 0
    var memory: UInt32 = 0
}

private struct SMCKeyInfo {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var attributes: UInt8 = 0
}

private struct SMCKeyData {
    typealias Bytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    var key: UInt32 = 0
    var version = SMCVersion()
    var powerLimits = SMCPowerLimits()
    var keyInfo = SMCKeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var command: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: Bytes = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )
}

final class SystemPowerSensor {
    private static let readBytesCommand: UInt8 = 5
    private static let readKeyAtIndexCommand: UInt8 = 8
    private static let readKeyInfoCommand: UInt8 = 9
    private static let kernelSelector: UInt32 = 2
    private static let floatDataType = fourCharacterCode("flt ")
    private static let fixedTemperatureType = fourCharacterCode("sp78")
    private static let fixedRPMType = fourCharacterCode("fpe2")
    private static let fanCountType = fourCharacterCode("ui8 ")
    private static let systemTotalKey = fourCharacterCode("PSTR")
    private static let powerSupplyKey = fourCharacterCode("PD0R")
    private static let externalInputKey = fourCharacterCode("PDTR")
    private static let batteryRailKey = fourCharacterCode("PPBR")

    // On the M5 Ultra Studio, PSTR and PDTR can both stay at zero. PD0R
    // measures its internal PSU's DC output, after AC conversion losses.
    // Never substitute this on notebooks, where input can charge a battery.
    private static let hasStudioPowerSupply: Bool = {
        var model = [CChar](repeating: 0, count: 64)
        var length = model.count
        guard sysctlbyname("hw.model", &model, &length, nil, 0) == 0 else { return false }
        return String(cString: model) == "Mac17,15"
    }()

    private let connection: io_connect_t
    private var keyInfoByKey: [UInt32: SMCKeyInfo] = [:]

    init?() {
        guard let matching = IOServiceMatching("AppleSMC") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
                == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        var matchingService: io_object_t = IO_OBJECT_NULL
        while service != IO_OBJECT_NULL {
            var name = [CChar](repeating: 0, count: 128)
            if IORegistryEntryGetName(service, &name) == KERN_SUCCESS,
               String(cString: name) == "AppleSMCKeysEndpoint" {
                matchingService = service
                break
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }

        guard matchingService != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(matchingService) }

        var connection: io_connect_t = 0
        guard IOServiceOpen(matchingService, mach_task_self_, 0, &connection) == KERN_SUCCESS else {
            return nil
        }
        self.connection = connection
    }

    deinit {
        IOServiceClose(connection)
    }

    func readSystemWatts() -> Double? {
        if let total = readWatts(key: Self.systemTotalKey), total > 0 { return total }
        guard Self.hasStudioPowerSupply,
              let dc = readWatts(key: Self.powerSupplyKey), dc > 0 else { return nil }
        return dc
    }

    func readExternalInputWatts() -> Double? {
        readWatts(key: Self.externalInputKey)
    }

    func readBatteryDischargeWatts() -> Double? {
        readWatts(key: Self.batteryRailKey)
    }

    // Read only the key directory during discovery. Never fetch a value for
    // an unknown key and never scan the directory on the one-second tick.
    func temperatureKeys() -> [UInt32]? {
        guard let (_, bytes) = readData(key: Self.fourCharacterCode("#KEY"),
                                        requiredType: Self.fourCharacterCode("ui32")) else { return nil }
        let count = withUnsafeBytes(of: bytes) { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) }
        guard (1...16_384).contains(count) else { return nil }
        var keys: [UInt32] = []
        for index in 0..<count {
            var request = SMCKeyData()
            request.command = Self.readKeyAtIndexCommand
            request.data32 = index
            guard let result = call(request), result.result == 0 else { return nil }
            if result.key >> 24 == 0x54 { keys.append(result.key) } // T
        }
        return keys
    }

    func readSensor(_ key: UInt32) -> Double? {
        guard let (info, bytes) = readData(key: key) else { return nil }
        return withUnsafeBytes(of: bytes) { buffer in
            let payload = UnsafeRawBufferPointer(rebasing: buffer.prefix(Int(info.dataSize)))
            return Self.decodeSensor(type: info.dataType, bytes: payload)
        }
    }

    static func decodeSensor(type: UInt32, bytes: UnsafeRawBufferPointer) -> Double? {
        switch (type, bytes.count) {
        case (floatDataType, 4):
            let value = bytes.loadUnaligned(as: Float.self)
            return value.isFinite ? Double(value) : nil
        case (fixedTemperatureType, 2):
            return Double(Int16(bigEndian: bytes.loadUnaligned(as: Int16.self))) / 256
        case (fixedRPMType, 2):
            return Double(UInt16(bigEndian: bytes.loadUnaligned(as: UInt16.self))) / 4
        case (fanCountType, 1):
            return Double(bytes[0])
        default:
            return nil
        }
    }

    private func readWatts(key: UInt32) -> Double? {
        guard let (_, bytes) = readData(key: key, requiredType: Self.floatDataType) else { return nil }
        return withUnsafeBytes(of: bytes) { buffer in
            let value = buffer.loadUnaligned(as: Float.self)
            return value.isFinite ? Double(value) : nil
        }
    }

    private func readData(key: UInt32, requiredType: UInt32? = nil) -> (SMCKeyInfo, SMCKeyData.Bytes)? {
        let info: SMCKeyInfo
        if let keyInfo = keyInfoByKey[key] {
            info = keyInfo
        } else {
            var request = SMCKeyData()
            request.key = key
            request.command = Self.readKeyInfoCommand
            guard let response = call(request),
                  response.result == 0,
                  (1...4).contains(response.keyInfo.dataSize) else {
                return nil
            }
            info = response.keyInfo
            keyInfoByKey[key] = info
        }

        if let requiredType, info.dataType != requiredType || info.dataSize != 4 { return nil }
        var request = SMCKeyData()
        request.key = key
        request.keyInfo = info
        request.command = Self.readBytesCommand
        guard let response = call(request), response.result == 0 else { return nil }

        return (info, response.bytes)
    }

    private func call(_ request: SMCKeyData) -> SMCKeyData? {
        var request = request
        var response = SMCKeyData()
        var responseSize = MemoryLayout<SMCKeyData>.stride
        let result = withUnsafePointer(to: &request) { requestPointer in
            withUnsafeMutablePointer(to: &response) { responsePointer in
                IOConnectCallStructMethod(
                    connection,
                    Self.kernelSelector,
                    requestPointer,
                    MemoryLayout<SMCKeyData>.stride,
                    responsePointer,
                    &responseSize
                )
            }
        }
        return result == KERN_SUCCESS ? response : nil
    }

    static func fourCharacterCode(_ value: String) -> UInt32 {
        value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
