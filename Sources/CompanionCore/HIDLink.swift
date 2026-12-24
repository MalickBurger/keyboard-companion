import Foundation
import IOKit.hid

/// Finds the keyboard's raw HID interface (QMK: usage page 0xFF60, usage 0x61) and moves
/// 32-byte reports in and out. Works on the main run loop; callbacks arrive there.
public final class HIDLink {
    public var received: ([UInt8]) -> Void = { _ in }
    public var connected: (String) -> Void = { _ in }
    public var disconnected: () -> Void = {}
    public private(set) var productName: String?

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var device: IOHIDDevice?
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

    public init(vendorID: Int = Layout.vendorID) {
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: vendorID,
            kIOHIDPrimaryUsagePageKey: 0xFF60,
            kIOHIDPrimaryUsageKey: 0x61,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    }

    deinit {
        buffer.deallocate()
    }

    public var isConnected: Bool { device != nil }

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
        guard self.device == nil else { return }
        self.device = device
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, _, _, _, _, report, length in
            guard let context else { return }
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            Unmanaged<HIDLink>.fromOpaque(context).takeUnretainedValue().received(bytes)
        }, context)
        productName = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
        connected(productName ?? "keyboard")
    }

    private func detach(_ device: IOHIDDevice) {
        guard self.device === device else { return }
        self.device = nil
        productName = nil
        disconnected()
    }

    /// Sends one 32-byte report; false if no keyboard is attached or the send failed.
    @discardableResult
    public func send(_ report: [UInt8]) -> Bool {
        guard let device else { return false }
        let result = report.withUnsafeBufferPointer { pointer in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, pointer.baseAddress!, report.count)
        }
        return result == kIOReturnSuccess
    }
}
