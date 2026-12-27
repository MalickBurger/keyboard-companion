import Foundation
import IOKit.hid

/// Finds a keyboard's raw HID interface (QMK's: usage page 0xFF60, usage 0x61) and moves
/// 32-byte reports in and out. Works on the main run loop; callbacks arrive there.
public final class HIDLink {
    public var received: ([UInt8]) -> Void = { _ in }
    public var connected: (String) -> Void = { _ in }
    public var disconnected: () -> Void = {}

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    /// What was found, oldest first.
    private var found: [IOHIDDevice] = []
    private var buffers: [ObjectIdentifier: UnsafeMutablePointer<UInt8>] = [:]
    /// Those of keyboards that went, for the next one.
    private var spareBuffers: [UnsafeMutablePointer<UInt8>] = []
    /// Whether the same keyboard can be here twice, by cable and by Bluetooth, and answers on one of them.
    private let bothWays: Bool
    /// The one the last report came from.
    private var answering: IOHIDDevice?

    public init(vendorID: Int = Layout.vendorID, product: String? = nil, bothWays: Bool = false) {
        self.bothWays = bothWays
        var matching: [String: Any] = [
            kIOHIDVendorIDKey: vendorID,
            kIOHIDPrimaryUsagePageKey: 0xFF60,
            kIOHIDPrimaryUsageKey: 0x61,
        ]
        if let product { matching[kIOHIDProductKey] = product }
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    }

    /// The Toucan2, which has the number and name that ZMK and its board's settings give it.
    public static func toucan() -> HIDLink { HIDLink(vendorID: 0x1D50, product: "Toucan", bothWays: true) }

    deinit { (spareBuffers + buffers.values).forEach { $0.deallocate() } }

    private var inUse: [IOHIDDevice] { bothWays ? found : Array(found.prefix(1)) }
    public var isConnected: Bool { !found.isEmpty }
    public var productName: String? { found.first.flatMap { IOHIDDeviceGetProperty($0, kIOHIDProductKey as CFString) as? String } }

    /// Whether one of them is on the cable.
    public var isWired: Bool { found.contains { IOHIDDeviceGetProperty($0, kIOHIDTransportKey as CFString) as? String == "USB" } }

    public func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDLink>.fromOpaque(context).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDLink>.fromOpaque(context).takeUnretainedValue().detach(device)
        }, context)
        // Common modes: reports keep coming while a menu is open or a view is scrolling.
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func attach(_ device: IOHIDDevice) {
        guard !found.contains(where: { $0 === device }) else { return }
        let buffer = spareBuffers.popLast() ?? .allocate(capacity: 64)
        buffers[ObjectIdentifier(device)] = buffer
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, _, sender, _, _, report, length in
            guard let context, let sender else { return }
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            Unmanaged<HIDLink>.fromOpaque(context).takeUnretainedValue().receive(bytes, from: device)
        }, context)
        change { found.append(device) }
    }

    private func detach(_ device: IOHIDDevice) {
        change { found.removeAll { $0 === device } }
        if let buffer = buffers.removeValue(forKey: ObjectIdentifier(device)) { spareBuffers.append(buffer) }
    }

    /// Another way in, or one less, is a new conversation: it isn't known what was missed.
    private func change(_ change: () -> Void) {
        let before = inUse
        change()
        guard before.count != inUse.count || !zip(before, inUse).allSatisfy({ $0 === $1 }) else { return }
        answering = nil
        if !before.isEmpty { disconnected() }
        if !inUse.isEmpty { connected(productName ?? "keyboard") }
    }

    private func receive(_ report: [UInt8], from device: IOHIDDevice) {
        guard let device = found.first(where: { $0 === device }) ?? found.first, inUse.contains(where: { $0 === device }) else { return }
        answering = device
        received(report)
    }

    /// Sends one 32-byte report; false if no keyboard is attached or the send failed. A hello goes every way
    /// there is, to find the one the keyboard answers on.
    @discardableResult
    public func send(_ report: [UInt8]) -> Bool {
        let hello = report.count > 1 && report[1] == Wire.Command.hello.rawValue
        let devices = hello ? inUse : answering.map { [$0] } ?? inUse
        return devices.map { device in
            report.withUnsafeBufferPointer { IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, $0.baseAddress!, report.count) } == kIOReturnSuccess
        }.contains(true)
    }
}
