import CoreMIDI
import Foundation

/// Control-change messages from every connected MIDI source, including ones plugged
/// in later. (The OF app opened port 0 only.) Messages arrive on a CoreMIDI thread
/// and wait here until the main thread collects them once per frame, as
/// ofApp::processMidiEvents() did.
public final class MidiInput: @unchecked Sendable {
    public struct ControlChange: Equatable, Sendable {
        public var channel: Int
        public var control: Int
        public var value: Int

        public init(channel: Int, control: Int, value: Int) {
            self.channel = channel
            self.control = control
            self.value = value
        }
    }

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let lock = NSLock()
    private var pending: [ControlChange] = []
    private var connected: Set<MIDIEndpointRef> = []

    /// Bound on the backlog if nobody is draining it; the oldest are dropped first.
    private let capacity = 1024

    public init() {}

    deinit {
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Returns false if CoreMIDI is not available.
    @discardableResult
    public func start() -> Bool {
        guard client == 0 else { return true }
        let created = MIDIClientCreateWithBlock("Wallpaper Scope" as CFString, &client) { [weak self] notification in
            if notification.pointee.messageID == .msgSetupChanged { self?.rescan() }
        }
        guard created == noErr else { return false }

        let opened = MIDIInputPortCreateWithProtocol(client, "input" as CFString, ._1_0, &port) { [weak self] list, _ in
            self?.receive(list)
        }
        guard opened == noErr else { return false }
        rescan()
        return true
    }

    /// Names of the sources currently being listened to.
    public var sourceNames: [String] {
        lock.withLock { Array(connected) }.map(Self.name)
    }

    /// Hands over everything received since the last call, oldest first.
    public func drain() -> [ControlChange] {
        lock.withLock {
            defer { pending.removeAll(keepingCapacity: true) }
            return pending
        }
    }

    /// Connects to any sources that have appeared. Happens by itself when CoreMIDI
    /// announces a change, which it does on the run loop of the thread that called
    /// start(): the main thread, in the app.
    public func rescan() {
        let sources = Set((0..<MIDIGetNumberOfSources()).map(MIDIGetSource))
        let fresh = lock.withLock { () -> Set<MIDIEndpointRef> in
            let fresh = sources.subtracting(connected)
            connected = sources
            return fresh
        }
        for source in fresh where MIDIPortConnectSource(port, source, nil) == noErr {
            print("midi: listening to \(Self.name(source))")
        }
    }

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        var changes: [ControlChange] = []
        for packet in list.unsafeSequence() {
            // `words` is declared as a fixed tuple but is really wordCount long.
            let words = UnsafeRawPointer(packet)
                .advanced(by: MemoryLayout<MIDIEventPacket>.offset(of: \.words)!)
                .assumingMemoryBound(to: UInt32.self)
            // Step message by message: the later words of a long message (SysEx,
            // say) are data and must not be mistaken for messages themselves.
            var index = 0
            while index < Int(packet.pointee.wordCount) {
                if let change = Self.controlChange(fromUMP: words[index]) { changes.append(change) }
                index += Self.wordCount(ofUMP: words[index])
            }
        }
        guard !changes.isEmpty else { return }
        lock.withLock {
            pending.append(contentsOf: changes)
            if pending.count > capacity { pending.removeFirst(pending.count - capacity) }
        }
    }

    /// Length in words of the Universal MIDI Packet starting with `word`, by message type.
    static func wordCount(ofUMP word: UInt32) -> Int {
        switch word >> 28 {
        case 0x0, 0x1, 0x2, 0x6, 0x7: return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        default: return 4
        }
    }

    /// Decodes a Universal MIDI Packet word holding a MIDI 1.0 channel voice message
    /// (message type 2), if it is a control change.
    static func controlChange(fromUMP word: UInt32) -> ControlChange? {
        guard word >> 28 == 0x2 else { return nil }
        let status = (word >> 16) & 0xFF
        guard status & 0xF0 == 0xB0 else { return nil }
        return ControlChange(
            channel: Int(status & 0x0F), control: Int((word >> 8) & 0x7F), value: Int(word & 0x7F))
    }

    private static func name(_ endpoint: MIDIEndpointRef) -> String {
        var name: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name)
        return (name?.takeRetainedValue() as String?) ?? "unnamed source"
    }
}
