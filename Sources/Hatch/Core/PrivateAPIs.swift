import AppKit
import Darwin

/// Optional private SkyLight/HIServices calls, resolved at runtime with dlsym so the app still
/// builds and runs (with degraded window focusing) if Apple ever removes them.
enum PrivateAPIs {
    private typealias SetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEventRecordFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    private static let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let hiservices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_LAZY)

    private static let setFrontProcess: SetFrontProcessFn? = sym(skylight, "_SLPSSetFrontProcessWithOptions")
    private static let postEventRecord: PostEventRecordFn? = sym(skylight, "SLPSPostEventRecordTo")
    private static let getProcessForPID: GetProcessForPIDFn? = sym(hiservices, "GetProcessForPID")

    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let mainConnection: MainConnectionFn? = sym(skylight, "SLSMainConnectionID")
    private static let copySpacesForWindows: CopySpacesForWindowsFn? = sym(skylight, "SLSCopySpacesForWindows")

    /// True when the window server says the window is on no Space at all — i.e. it was created
    /// but never shown or was ordered out. Returns false if the API is unavailable (fail open).
    static func isOnNoSpace(windowID: CGWindowID) -> Bool {
        guard let mainConnection, let copySpacesForWindows else { return false }
        let ids = [NSNumber(value: windowID)] as CFArray
        let allSpacesMask: Int32 = 0x7
        guard let spaces = copySpacesForWindows(mainConnection(), allSpacesMask, ids)?.takeRetainedValue() else { return false }
        return CFArrayGetCount(spaces) == 0
    }

    private static func sym<T>(_ handle: UnsafeMutableRawPointer?, _ name: String) -> T? {
        guard let handle, let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    /// Brings a specific window of a process to the front, even across Spaces, without the
    /// cooperative-activation restrictions that apply to background agent apps.
    /// Returns false if the private API is unavailable.
    @discardableResult
    static func focusWindow(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let setFrontProcess, let postEventRecord, let getProcessForPID else { return false }
        var psn = ProcessSerialNumber()
        guard getProcessForPID(pid, &psn) == noErr else { return false }
        let kCPSUserGenerated: UInt32 = 0x200
        guard setFrontProcess(&psn, windowID, kCPSUserGenerated) == .success else { return false }
        // Synthesize the "make key window" event records (same technique as AltTab/yabai).
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        var wid = windowID
        withUnsafeBytes(of: &wid) { raw in
            for i in 0..<4 { bytes[0x3c + i] = raw[i] }
        }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = bytes.withUnsafeMutableBufferPointer { postEventRecord(&psn, $0.baseAddress!) }
        bytes[0x08] = 0x02
        _ = bytes.withUnsafeMutableBufferPointer { postEventRecord(&psn, $0.baseAddress!) }
        return true
    }
}
