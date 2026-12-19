import CoreMIDI
import Foundation
import LidAwakeCore
import OSLog

/// Both callbacks arrive on the main thread. Keeping CoreMIDI at the boundary
/// lets the same control path run against a simulated device without touching a DAC.
protocol ADI2Transport: AnyObject {
    var isConnected: Bool { get }
    var onConnectionChange: (() -> Void)? { get set }
    var onReceive: (([UInt32]) -> Void)? { get set }
    func connect(force: Bool)
    func send(_ payload: [UInt8]) -> Bool
}

extension ADI2Transport {
    /// A status menu can run a nested event loop inside a main-queue callback.
    /// Queueing the reply on that same queue would stall it until the menu closes,
    /// while the common-mode timeout timer continues to run.
    static func deliver(_ work: @escaping () -> Void) {
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(main)
    }
}

final class ADI2MIDITransport: ADI2Transport {
    private static let endpointNamePrefix = "ADI-2 DAC"
    private static let log = Logger(subsystem: "com.kafeifei.LidAwake", category: "MIDI")
    private(set) var isConnected = false
    var onConnectionChange: (() -> Void)?
    var onReceive: (([UInt32]) -> Void)?

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var outputPort = MIDIPortRef()
    private var source: MIDIEndpointRef = 0
    private var destination: MIDIEndpointRef = 0
    private var connectionID = 0

    private func createPorts() {
        let clientStatus = MIDIClientCreateWithBlock("LidAwake" as CFString, &client) { [weak self] notification in
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            Self.deliver { self?.connect() }
        }
        guard clientStatus == noErr else {
            reportFailure("无法创建 MIDI 客户端", status: clientStatus)
            return
        }
        let outputStatus = MIDIOutputPortCreate(client, "LidAwake ADI-2 out" as CFString, &outputPort)
        let inputStatus = MIDIInputPortCreateWithProtocol(client, "LidAwake ADI-2 in" as CFString, ._1_0, &inputPort) {
            [weak self] eventList, context in
            let id = Int(bitPattern: context)
            let words = Self.words(in: eventList)
            Self.deliver {
                // Ignore packets already queued by a previous connection.
                guard let self, self.isConnected, id == self.connectionID else { return }
                self.onReceive?(words)
            }
        }
        if outputStatus != noErr || inputStatus != noErr {
            reportFailure("无法创建 MIDI 端口", status: outputStatus != noErr ? outputStatus : inputStatus)
            MIDIClientDispose(client)
            client = 0
            inputPort = 0
            outputPort = 0
        }
    }

    deinit {
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Rescans the MIDI endpoints; called at launch and whenever the MIDI setup changes.
    func connect(force: Bool = false) {
        if client == 0 { createPorts() }
        guard inputPort != 0, outputPort != 0 else { return }
        let newSource = Self.endpoint(count: MIDIGetNumberOfSources(), at: MIDIGetSource)
        let newDestination = Self.endpoint(count: MIDIGetNumberOfDestinations(), at: MIDIGetDestination)
        guard force || (newSource ?? 0) != source || (newDestination ?? 0) != destination else { return }

        if source != 0 {
            MIDIPortDisconnectSource(inputPort, source)
        }
        source = newSource ?? 0
        destination = newDestination ?? 0
        connectionID &+= 1
        isConnected = source != 0 && destination != 0
        if isConnected {
            let result = MIDIPortConnectSource(inputPort, source, UnsafeMutableRawPointer(bitPattern: connectionID))
            if result != noErr {
                isConnected = false
                source = 0
                reportFailure("无法连接 MIDI 输入", status: result)
            }
        }
        onConnectionChange?()
    }

    func send(_ payload: [UInt8]) -> Bool {
        guard isConnected else { return false }
        let words = UMPSysEx7.words(for: payload)
        // Each SysEx7 packet is two words; a generous buffer holds every message this app sends.
        let byteCount = 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 8)
        defer { buffer.deallocate() }
        let eventList = buffer.bindMemory(to: MIDIEventList.self, capacity: 1)
        var packet: UnsafeMutablePointer<MIDIEventPacket>? = MIDIEventListInit(eventList, ._1_0)
        for start in stride(from: 0, to: words.count, by: 2) {
            let pair = Array(words[start..<min(start + 2, words.count)])
            guard let current = packet else { break }
            packet = MIDIEventListAdd(eventList, byteCount, current, 0, pair.count, pair)
        }
        guard packet != nil else {
            reportFailure("MIDI 消息过长", status: -1)
            return false
        }
        let status = MIDISendEventList(outputPort, destination, eventList)
        if status != noErr {
            reportFailure("无法发送 MIDI 消息", status: status)
            return false
        }
        return true
    }

    private func reportFailure(_ message: String, status: OSStatus) {
        Self.log.error("\(message, privacy: .public)（\(status)）")
    }

    /// Reads every packet's words straight from the list: a packet may hold more words than the
    /// fixed-size tuple in `MIDIEventPacket`, so copying `pointee` could truncate it.
    private static func words(in eventList: UnsafePointer<MIDIEventList>) -> [UInt32] {
        var words: [UInt32] = []
        let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words) ?? 12
        for packet in eventList.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            let start = UnsafeRawPointer(packet).advanced(by: wordsOffset)
            for index in 0..<count {
                words.append(start.load(fromByteOffset: index * 4, as: UInt32.self))
            }
        }
        return words
    }

    private static func endpoint(
        count: Int,
        at endpoint: (Int) -> MIDIEndpointRef
    ) -> MIDIEndpointRef? {
        for index in 0..<count {
            let candidate = endpoint(index)
            var offline: Int32 = 0
            if MIDIObjectGetIntegerProperty(candidate, kMIDIPropertyOffline, &offline) == noErr, offline != 0 {
                continue
            }
            var name: Unmanaged<CFString>?
            guard MIDIObjectGetStringProperty(candidate, kMIDIPropertyDisplayName, &name) == noErr,
                  let displayName = name?.takeRetainedValue() as String?,
                  displayName.hasPrefix(endpointNamePrefix) else {
                continue
            }
            return candidate
        }
        return nil
    }
}
