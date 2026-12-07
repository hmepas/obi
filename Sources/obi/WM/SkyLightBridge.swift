import AppKit
import ApplicationServices
import Carbon
import Foundation
import MachO
import ObjectiveC

/// Centralized dynamic bridge for all private macOS SkyLight, CoreDock, and AX symbols.
/// Dynamic resolution via `dlsym` prevents hard link failures across macOS updates and lets
/// `obi wm selftest` verify symbol availability on any OS version.
final class SkyLightBridge {
    static let shared = SkyLightBridge()

    typealias SLSConnectionCallback = @convention(c) (
        UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32
    ) -> Void

    private typealias FnMainConnectionID = @convention(c) () -> Int32
    private typealias FnCopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias FnCopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias FnMoveWindowsToManagedSpace = @convention(c) (Int32, CFArray, UInt64) -> Void
    private typealias FnSpaceGetType = @convention(c) (Int32, UInt64) -> Int32
    private typealias FnGetActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias FnSpaceSetCompatID = @convention(c) (Int32, UInt64, Int32) -> CGError
    private typealias FnSetWindowListWorkspace = @convention(c) (Int32, UnsafePointer<UInt32>, Int32, Int32) -> CGError
    private typealias FnSpaceCopyName = @convention(c) (Int32, UInt64) -> Unmanaged<CFString>?
    private typealias FnGetWindowLevel = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> CGError
    private typealias FnGetWindowBounds = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> CGError
    private typealias FnOrderWindow = @convention(c) (Int32, UInt32, Int32, UInt32) -> CGError
    private typealias FnGetSpaceManagementMode = @convention(c) (Int32) -> Int32
    private typealias FnRegisterConnectionNotifyProc = @convention(c) (
        Int32, SLSConnectionCallback, UInt32, UnsafeMutableRawPointer?
    ) -> CGError
    private typealias FnRequestNotificationsForWindows = @convention(c) (
        Int32, UnsafeMutablePointer<UInt32>, Int32
    ) -> CGError
    private typealias FnSetFrontProcessWithOptions = @convention(c) (
        UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32
    ) -> CGError
    private typealias FnPostEventRecordTo = @convention(c) (
        UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>
    ) -> CGError
    private typealias FnGetProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias FnAXUIElementGetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    private typealias FnAXUIElementCreateWithRemoteToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private typealias FnCoreDockSendNotification = @convention(c) (CFString, Int32) -> CGError

    // Multi-space window enumeration & SkyLight window metadata (yabai space.c / window.c)
    private typealias FnCopyWindowsWithOptionsAndTags = @convention(c) (
        Int32, UInt32, CFArray, UInt32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>
    ) -> Unmanaged<CFArray>?
    private typealias FnWindowIteratorGetParentID = @convention(c) (CFTypeRef) -> UInt32
    private typealias FnWindowIteratorGetWindowID = @convention(c) (CFTypeRef) -> UInt32
    private typealias FnWindowIteratorGetTags = @convention(c) (CFTypeRef) -> UInt64
    private typealias FnWindowIteratorGetAttributes = @convention(c) (CFTypeRef) -> UInt64
    private typealias FnWindowIteratorGetLevel = @convention(c) (CFTypeRef) -> Int32
    private typealias FnGetWindowOwner = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> CGError
    private typealias FnConnectionGetPID = @convention(c) (Int32, UnsafeMutablePointer<pid_t>) -> CGError
    private typealias FnCopyWindowProperty = @convention(c) (
        Int32, UInt32, CFString, UnsafeMutablePointer<Unmanaged<CFTypeRef>?>
    ) -> CGError

    // SkyLight window query & iterator symbols
    private typealias FnWindowQueryWindows = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
    private typealias FnWindowQueryResultCopyWindows = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias FnWindowIteratorAdvance = @convention(c) (CFTypeRef) -> Bool
    private typealias FnWindowIteratorGetCornerRadii = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?

    private let skylightHandle: UnsafeMutableRawPointer?
    private let appServicesHandle: UnsafeMutableRawPointer?

    private let fnMainConnectionID: FnMainConnectionID?
    private let fnCopyManagedDisplaySpaces: FnCopyManagedDisplaySpaces?
    private let fnCopySpacesForWindows: FnCopySpacesForWindows?
    private let fnMoveWindowsToManagedSpace: FnMoveWindowsToManagedSpace?
    private let fnSpaceGetType: FnSpaceGetType?
    private let fnGetActiveSpace: FnGetActiveSpace?
    private let fnSpaceSetCompatID: FnSpaceSetCompatID?
    private let fnSetWindowListWorkspace: FnSetWindowListWorkspace?
    private let fnSpaceCopyName: FnSpaceCopyName?
    private let fnGetWindowLevel: FnGetWindowLevel?
    private let fnGetWindowBounds: FnGetWindowBounds?
    private let fnOrderWindow: FnOrderWindow?
    private let fnGetSpaceManagementMode: FnGetSpaceManagementMode?
    private let fnRegisterConnectionNotifyProc: FnRegisterConnectionNotifyProc?
    private let fnRequestNotificationsForWindows: FnRequestNotificationsForWindows?
    private let fnSetFrontProcessWithOptions: FnSetFrontProcessWithOptions?
    private let fnPostEventRecordTo: FnPostEventRecordTo?
    private let fnGetProcessForPID: FnGetProcessForPID?
    private let fnAXUIElementGetWindow: FnAXUIElementGetWindow?
    private let fnAXUIElementCreateWithRemoteToken: FnAXUIElementCreateWithRemoteToken?
    private let fnCoreDockSendNotification: FnCoreDockSendNotification?

    private let fnCopyWindowsWithOptionsAndTags: FnCopyWindowsWithOptionsAndTags?
    private let fnWindowIteratorGetParentID: FnWindowIteratorGetParentID?
    private let fnWindowIteratorGetWindowID: FnWindowIteratorGetWindowID?
    private let fnWindowIteratorGetTags: FnWindowIteratorGetTags?
    private let fnWindowIteratorGetAttributes: FnWindowIteratorGetAttributes?
    private let fnWindowIteratorGetLevel: FnWindowIteratorGetLevel?
    private let fnGetWindowOwner: FnGetWindowOwner?
    private let fnConnectionGetPID: FnConnectionGetPID?
    private let fnCopyWindowProperty: FnCopyWindowProperty?

    private let fnWindowQueryWindows: FnWindowQueryWindows?
    private let fnWindowQueryResultCopyWindows: FnWindowQueryResultCopyWindows?
    private let fnWindowIteratorAdvance: FnWindowIteratorAdvance?
    private let fnWindowIteratorGetCornerRadii: FnWindowIteratorGetCornerRadii?

    private init() {
        skylightHandle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        appServicesHandle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)

        func load<T>(_ handle: UnsafeMutableRawPointer?, _ names: [String], as type: T.Type) -> T? {
            for name in names {
                if let h = handle, let sym = dlsym(h, name) {
                    return unsafeBitCast(sym, to: T.self)
                }
                if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) {
                    return unsafeBitCast(sym, to: T.self)
                }
            }
            return nil
        }

        fnMainConnectionID = load(skylightHandle, ["SLSMainConnectionID", "CGSMainConnectionID"], as: FnMainConnectionID.self)
        fnCopyManagedDisplaySpaces = load(skylightHandle, ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"], as: FnCopyManagedDisplaySpaces.self)
        fnCopySpacesForWindows = load(skylightHandle, ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"], as: FnCopySpacesForWindows.self)
        fnMoveWindowsToManagedSpace = load(skylightHandle, ["SLSMoveWindowsToManagedSpace", "CGSMoveWindowsToManagedSpace"], as: FnMoveWindowsToManagedSpace.self)
        fnSpaceGetType = load(skylightHandle, ["SLSSpaceGetType", "CGSSpaceGetType"], as: FnSpaceGetType.self)
        fnSpaceSetCompatID = load(skylightHandle, ["SLSSpaceSetCompatID", "CGSSpaceSetCompatID"], as: FnSpaceSetCompatID.self)
        fnSetWindowListWorkspace = load(skylightHandle, ["SLSSetWindowListWorkspace", "CGSSetWindowListWorkspace"], as: FnSetWindowListWorkspace.self)
        fnGetActiveSpace = load(skylightHandle, ["SLSGetActiveSpace", "CGSGetActiveSpace"], as: FnGetActiveSpace.self)
        fnSpaceCopyName = load(skylightHandle, ["SLSSpaceCopyName", "CGSSpaceCopyName"], as: FnSpaceCopyName.self)
        fnGetWindowLevel = load(skylightHandle, ["SLSGetWindowLevel", "CGSGetWindowLevel"], as: FnGetWindowLevel.self)
        fnGetWindowBounds = load(skylightHandle, ["SLSGetWindowBounds", "CGSGetWindowBounds"], as: FnGetWindowBounds.self)
        fnOrderWindow = load(skylightHandle, ["SLSOrderWindow", "CGSOrderWindow"], as: FnOrderWindow.self)
        fnGetSpaceManagementMode = load(skylightHandle, ["SLSGetSpaceManagementMode", "CGSGetSpaceManagementMode"], as: FnGetSpaceManagementMode.self)
        fnRegisterConnectionNotifyProc = load(skylightHandle, ["SLSRegisterConnectionNotifyProc", "CGSRegisterConnectionNotifyProc"], as: FnRegisterConnectionNotifyProc.self)
        fnRequestNotificationsForWindows = load(skylightHandle, ["SLSRequestNotificationsForWindows"], as: FnRequestNotificationsForWindows.self)
        fnSetFrontProcessWithOptions = load(skylightHandle, ["_SLPSSetFrontProcessWithOptions"], as: FnSetFrontProcessWithOptions.self)
        fnPostEventRecordTo = load(skylightHandle, ["SLPSPostEventRecordTo"], as: FnPostEventRecordTo.self)
        fnGetProcessForPID = load(appServicesHandle, ["GetProcessForPID"], as: FnGetProcessForPID.self)
        fnAXUIElementGetWindow = load(appServicesHandle, ["_AXUIElementGetWindow"], as: FnAXUIElementGetWindow.self)
        fnAXUIElementCreateWithRemoteToken = load(appServicesHandle, ["_AXUIElementCreateWithRemoteToken"], as: FnAXUIElementCreateWithRemoteToken.self)
        fnCoreDockSendNotification = load(appServicesHandle, ["CoreDockSendNotification"], as: FnCoreDockSendNotification.self)

        fnCopyWindowsWithOptionsAndTags = load(skylightHandle, ["SLSCopyWindowsWithOptionsAndTags"], as: FnCopyWindowsWithOptionsAndTags.self)
        fnWindowIteratorGetParentID = load(skylightHandle, ["SLSWindowIteratorGetParentID"], as: FnWindowIteratorGetParentID.self)
        fnWindowIteratorGetWindowID = load(skylightHandle, ["SLSWindowIteratorGetWindowID"], as: FnWindowIteratorGetWindowID.self)
        fnWindowIteratorGetTags = load(skylightHandle, ["SLSWindowIteratorGetTags"], as: FnWindowIteratorGetTags.self)
        fnWindowIteratorGetAttributes = load(skylightHandle, ["SLSWindowIteratorGetAttributes"], as: FnWindowIteratorGetAttributes.self)
        fnWindowIteratorGetLevel = load(skylightHandle, ["SLSWindowIteratorGetLevel"], as: FnWindowIteratorGetLevel.self)
        fnGetWindowOwner = load(skylightHandle, ["SLSGetWindowOwner"], as: FnGetWindowOwner.self)
        fnConnectionGetPID = load(skylightHandle, ["SLSConnectionGetPID"], as: FnConnectionGetPID.self)
        fnCopyWindowProperty = load(skylightHandle, ["SLSCopyWindowProperty"], as: FnCopyWindowProperty.self)

        fnWindowQueryWindows = load(skylightHandle, ["SLSWindowQueryWindows"], as: FnWindowQueryWindows.self)
        fnWindowQueryResultCopyWindows = load(skylightHandle, ["SLSWindowQueryResultCopyWindows"], as: FnWindowQueryResultCopyWindows.self)
        fnWindowIteratorAdvance = load(skylightHandle, ["SLSWindowIteratorAdvance"], as: FnWindowIteratorAdvance.self)
        fnWindowIteratorGetCornerRadii = load(skylightHandle, ["SLSWindowIteratorGetCornerRadii"], as: FnWindowIteratorGetCornerRadii.self)
    }

    var connectionID: Int32 {
        fnMainConnectionID?() ?? 0
    }

    var supportsWindowSpaceMigration: Bool {
        fnCopySpacesForWindows != nil && fnMoveWindowsToManagedSpace != nil
    }

    func resolveSkyLightSymbol<T>(_ names: [String], as type: T.Type) -> T? {
        for name in names {
            if let handle = skylightHandle, let sym = dlsym(handle, name) {
                return unsafeBitCast(sym, to: T.self)
            }
            if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) {
                return unsafeBitCast(sym, to: T.self)
            }
        }
        return nil
    }

    func copyManagedDisplaySpaces() -> [[String: Any]] {
        guard let fn = fnCopyManagedDisplaySpaces else { return [] }
        return fn(connectionID)?.takeRetainedValue() as? [[String: Any]] ?? []
    }

    func copySpacesForWindow(_ wid: UInt32) -> [UInt64] {
        guard let fn = fnCopySpacesForWindows else { return [] }
        let arr = [NSNumber(value: wid)] as CFArray
        guard let raw = fn(connectionID, 0x7, arr)?.takeRetainedValue() as? [NSNumber] else {
            return []
        }
        return raw.map(\.uint64Value)
    }

    func moveWindowsToManagedSpace(_ wids: [UInt32], spaceID: UInt64) -> Bool {
        guard let fn = fnMoveWindowsToManagedSpace, !wids.isEmpty else { return false }
        let arr = wids.map { NSNumber(value: $0) } as CFArray
        fn(connectionID, arr, spaceID)
        return true
    }

    /// Not exported: found in SkyLight's symbol table, as yabai does (macho_dlsym.h).
    private lazy var fnPerformBridgedOperation: (@convention(c) (AnyObject) -> Int64)? = {
        let image = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
        let name = "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation"
        guard let ptr = Self.findLocalSymbol(image: image, name: name) else { return nil }
        return unsafeBitCast(ptr, to: (@convention(c) (AnyObject) -> Int64).self)
    }()

    var hasBridgedWindowMove: Bool {
        fnPerformBridgedOperation != nil && NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") != nil
    }

    /// yabai's first choice for moving windows between spaces without the scripting addition
    /// (space_manager.c): an SLSBridgedMoveWindowsToManagedSpaceOperation handed to SkyLight.
    /// Asynchronous; the caller verifies the result later.
    func moveWindowsBridged(_ wids: [UInt32], spaceID: UInt64) -> Bool {
        guard let perform = fnPerformBridgedOperation,
              let cls = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") as? NSObject.Type else { return false }
        let sel = NSSelectorFromString("initWithWindows:spaceID:")
        guard class_respondsToSelector(cls, sel), let imp = class_getMethodImplementation(cls, sel),
              let allocated = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else { return false }
        typealias InitFn = @convention(c) (AnyObject, Selector, CFArray, UInt64) -> Unmanaged<AnyObject>?
        let list = wids.map { NSNumber(value: $0) } as CFArray
        guard let op = unsafeBitCast(imp, to: InitFn.self)(allocated, sel, list, spaceID)?.takeRetainedValue() else { return false }
        _ = perform(op)
        return true
    }

    private static func findLocalSymbol(image: String, name: String) -> UnsafeMutableRawPointer? {
        for i in 0..<_dyld_image_count() {
            guard let cname = _dyld_get_image_name(i), String(cString: cname) == image,
                  let header = _dyld_get_image_header(i) else { continue }
            let slide = UInt(bitPattern: _dyld_get_image_vmaddr_slide(i))
            let base = UnsafeRawPointer(header)
            var offset = MemoryLayout<mach_header_64>.size
            var linkedit: segment_command_64?
            var symtab: symtab_command?
            for _ in 0..<Int(header.pointee.ncmds) {
                let cmd = base.advanced(by: offset).assumingMemoryBound(to: load_command.self).pointee
                if cmd.cmd == LC_SEGMENT_64 {
                    let seg = base.advanced(by: offset).assumingMemoryBound(to: segment_command_64.self).pointee
                    let segname = withUnsafeBytes(of: seg.segname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                    if segname == "__LINKEDIT" { linkedit = seg }
                } else if cmd.cmd == LC_SYMTAB {
                    symtab = base.advanced(by: offset).assumingMemoryBound(to: symtab_command.self).pointee
                }
                offset += Int(cmd.cmdsize)
            }
            guard let le = linkedit, let st = symtab else { return nil }
            let fileBase = UInt(le.vmaddr) &- UInt(le.fileoff) &+ slide
            guard let strings = UnsafeRawPointer(bitPattern: fileBase &+ UInt(st.stroff)),
                  let symbols = UnsafeRawPointer(bitPattern: fileBase &+ UInt(st.symoff)) else { return nil }
            for j in 0..<Int(st.nsyms) {
                let entry = symbols.advanced(by: j * MemoryLayout<nlist_64>.size).assumingMemoryBound(to: nlist_64.self).pointee
                if strcmp(strings.advanced(by: Int(entry.n_un.n_strx)).assumingMemoryBound(to: CChar.self), name) == 0 {
                    return UnsafeMutableRawPointer(bitPattern: UInt(entry.n_value) &+ slide)
                }
            }
            return nil
        }
        return nil
    }

    /// yabai's no-SA way to move windows on macOS 15+ (space_manager.c): give the space a
    /// temporary compat id, move the windows to that workspace, clear the id.
    func moveWindowsViaCompatID(_ wids: [UInt32], spaceID: UInt64) -> Bool {
        guard let setCompat = fnSpaceSetCompatID, let setWorkspace = fnSetWindowListWorkspace, !wids.isEmpty else { return false }
        let compat: Int32 = 0x79616265 // 'yabe', the same tag yabai uses
        _ = setCompat(connectionID, spaceID, compat)
        let err = wids.withUnsafeBufferPointer { setWorkspace(connectionID, $0.baseAddress!, Int32(wids.count), compat) }
        _ = setCompat(connectionID, spaceID, 0)
        return err == .success
    }

    /// Window sub-level (yabai's sub-layer). Only Dock can change it for other apps' windows.
    func windowSubLevel(_ wid: UInt32) -> Int32? {
        guard let h = skylightHandle, let sym = dlsym(h, "SLSGetWindowSubLevel") else { return nil }
        return unsafeBitCast(sym, to: (@convention(c) (Int32, UInt32) -> Int32).self)(connectionID, wid)
    }

    /// The space with keyboard focus.
    func activeSpace() -> UInt64? {
        guard let fn = fnGetActiveSpace else { return nil }
        let sid = fn(connectionID)
        return sid == 0 ? nil : sid
    }

    /// Creates an AX element for an application's element id without asking the app for it.
    /// This is how windows on inactive spaces get an AX handle: macOS does not list them in
    /// kAXWindowsAttribute. Same technique as yabai (credit: decodism, alt-tab-macos #1324).
    func axRemoteElement(pid: pid_t, elementID: UInt64) -> AXUIElement? {
        guard let fn = fnAXUIElementCreateWithRemoteToken else { return nil }
        var token = Data(count: 0x14)
        token.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: UInt32(bitPattern: pid), toByteOffset: 0x0, as: UInt32.self)
            raw.storeBytes(of: UInt32(0x636f636f), toByteOffset: 0x8, as: UInt32.self)
            var eid = elementID
            withUnsafeBytes(of: &eid) { src in
                for i in 0..<8 { raw[0xc + i] = src[i] }
            }
        }
        return fn(token as CFData)?.takeRetainedValue()
    }

    func spaceGetType(_ sid: UInt64) -> Int32 {
        fnSpaceGetType?(connectionID, sid) ?? -1
    }

    func spaceCopyName(_ sid: UInt64) -> String? {
        fnSpaceCopyName?(connectionID, sid)?.takeRetainedValue() as String?
    }

    func getWindowLevel(_ wid: UInt32) -> Int32? {
        guard let fn = fnGetWindowLevel else { return nil }
        var level: Int32 = 0
        guard fn(connectionID, wid, &level) == .success else { return nil }
        return level
    }

    func getWindowBounds(_ wid: UInt32) -> CGRect? {
        guard let fn = fnGetWindowBounds else { return nil }
        var rect = CGRect.zero
        guard fn(connectionID, wid, &rect) == .success else { return nil }
        return rect
    }

    struct SLSWindowInfo {
        let wid: UInt32
        let parentID: UInt32
        let level: Int32
        let tags: UInt64
        let attributes: UInt64
        let isMinimizedHint: Bool
    }

    /// Enumerates all real windows across ALL spaces (visible and inactive) using the same
    /// SkyLight query and tag/attribute filter as yabai's `space_window_list_for_connection`.
    func copyAllSpaceWindows(spaceIDs: [UInt64], knownWIDs: Set<UInt32> = []) -> [SLSWindowInfo] {
        guard !spaceIDs.isEmpty,
              let copyWinFn = fnCopyWindowsWithOptionsAndTags,
              let qFn = fnWindowQueryWindows,
              let copyIterFn = fnWindowQueryResultCopyWindows,
              let advFn = fnWindowIteratorAdvance,
              let widFn = fnWindowIteratorGetWindowID,
              let parentFn = fnWindowIteratorGetParentID,
              let levelFn = fnWindowIteratorGetLevel,
              let tagsFn = fnWindowIteratorGetTags,
              let attrFn = fnWindowIteratorGetAttributes else { return [] }

        let spacesArr = spaceIDs.map { NSNumber(value: $0) } as CFArray
        var setTags: UInt64 = 0
        var clearTags: UInt64 = 0
        let options: UInt32 = 0x7 // include minimized & off-screen spaces
        guard let rawList = copyWinFn(connectionID, 0, spacesArr, options, &setTags, &clearTags)?.takeRetainedValue() else {
            return []
        }
        let count = CFArrayGetCount(rawList)
        guard count > 0,
              let query = qFn(connectionID, rawList, Int32(count))?.takeRetainedValue(),
              let iter = copyIterFn(query)?.takeRetainedValue() else {
            return []
        }

        var result: [SLSWindowInfo] = []
        result.reserveCapacity(count)
        while advFn(iter) {
            let wid = widFn(iter)
            guard wid != 0 else { continue }
            let parentID = parentFn(iter)
            let level = levelFn(iter)
            let tags = tagsFn(iter)
            let attrs = attrFn(iter)

            let validTagBit = ((tags & 0x1) != 0) || (((tags & 0x2) != 0) && ((tags & 0x80000000) != 0))
            let isNormalAttr = ((attrs & 0x2) != 0) || ((tags & 0x400000000000000) != 0)
            let isMinAttr = (attrs == 0x0 || attrs == 0x1) && (((tags & 0x1000000000000000) != 0) || ((tags & 0x300000000000000) != 0))

            if knownWIDs.contains(wid) {
                result.append(SLSWindowInfo(
                    wid: wid,
                    parentID: parentID,
                    level: level,
                    tags: tags,
                    attributes: attrs,
                    isMinimizedHint: !isNormalAttr && isMinAttr
                ))
            } else if parentID == 0 && (level == 0 || level == 3 || level == 8) && validTagBit {
                if isNormalAttr || isMinAttr {
                    result.append(SLSWindowInfo(
                        wid: wid,
                        parentID: parentID,
                        level: level,
                        tags: tags,
                        attributes: attrs,
                        isMinimizedHint: !isNormalAttr && isMinAttr
                    ))
                }
            }
        }
        return result
    }

    func windowParentID(_ wid: UInt32) -> UInt32 {
        guard let qFn = fnWindowQueryWindows,
              let copyFn = fnWindowQueryResultCopyWindows,
              let advFn = fnWindowIteratorAdvance,
              let parentFn = fnWindowIteratorGetParentID else { return 0 }
        let arr = [NSNumber(value: wid)] as CFArray
        guard let query = qFn(connectionID, arr, 1)?.takeRetainedValue(),
              let iter = copyFn(query)?.takeRetainedValue(),
              advFn(iter) else { return 0 }
        return parentFn(iter)
    }

    func windowOwnerPID(_ wid: UInt32) -> pid_t? {
        guard let ownerFn = fnGetWindowOwner, let pidFn = fnConnectionGetPID else { return nil }
        var wcid: Int32 = 0
        guard ownerFn(connectionID, wid, &wcid) == .success, wcid != 0 else { return nil }
        var pid: pid_t = 0
        guard pidFn(wcid, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    func windowPropertyTitle(_ wid: UInt32) -> String? {
        guard let fn = fnCopyWindowProperty else { return nil }
        var val: Unmanaged<CFTypeRef>?
        guard fn(connectionID, wid, "kCGSWindowTitle" as CFString, &val) == .success,
              let cf = val?.takeRetainedValue() else { return nil }
        return cf as? String
    }

    /// Queries macOS for a window's native corner radius via the SkyLight window iterator.
    func windowCornerRadius(_ wid: UInt32) -> CGFloat? {
        guard let qFn = fnWindowQueryWindows,
              let copyFn = fnWindowQueryResultCopyWindows,
              let advFn = fnWindowIteratorAdvance,
              let radiiFn = fnWindowIteratorGetCornerRadii else { return nil }
        let arr = [NSNumber(value: wid)] as CFArray
        guard let query = qFn(connectionID, arr, 0)?.takeRetainedValue(),
              let iter = copyFn(query)?.takeRetainedValue(),
              advFn(iter),
              let radii = radiiFn(iter)?.takeRetainedValue() as? [NSNumber],
              let first = radii.first else { return nil }
        let r = CGFloat(first.doubleValue)
        return r > 0 ? r : nil
    }

    @discardableResult
    func orderWindow(_ wid: UInt32, mode: Int32, relativeTo otherWID: UInt32) -> Bool {
        guard let fn = fnOrderWindow else { return false }
        return fn(connectionID, wid, mode, otherWID) == .success
    }

    func displaysHaveSeparateSpaces() -> Bool {
        (fnGetSpaceManagementMode?(connectionID) ?? 1) == 1
    }

    func registerNotifyProc(event: UInt32, context: UnsafeMutableRawPointer?, handler: SLSConnectionCallback) -> Bool {
        guard let fn = fnRegisterConnectionNotifyProc else { return false }
        return fn(connectionID, handler, event, context) == .success
    }

    func requestNotificationsForWindows(_ wids: [UInt32]) {
        guard let fn = fnRequestNotificationsForWindows else { return }
        var list = wids
        if list.isEmpty {
            var zero: UInt32 = 0
            _ = fn(connectionID, &zero, 0)
        } else {
            list.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                _ = fn(connectionID, base, Int32(buf.count))
            }
        }
    }

    func axWindowID(_ element: AXUIElement) -> UInt32? {
        guard let fn = fnAXUIElementGetWindow else { return nil }
        var wid: UInt32 = 0
        guard fn(element, &wid) == .success, wid != 0 else { return nil }
        return wid
    }

    func sendCoreDockNotification(_ name: String) -> Bool {
        guard let fn = fnCoreDockSendNotification else { return false }
        return fn(name as CFString, 0) == .success
    }

    /// Activates a process without raising or focusing any of its windows (`kCPSNoWindows`),
    /// used to hand focus to Finder when activating an empty display.
    func focusProcessNoWindows(pid: pid_t) -> Bool {
        guard let getPSN = fnGetProcessForPID,
              let setFront = fnSetFrontProcessWithOptions else {
            return false
        }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        return setFront(&psn, 0, 0x400) == .success // kCPSNoWindows
    }

    func focusWindowPSN(pid: pid_t, wid: UInt32) -> Bool {
        guard let getPSN = fnGetProcessForPID,
              let setFront = fnSetFrontProcessWithOptions else {
            return false
        }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }

        _ = setFront(&psn, wid, 0x200)

        if let post = fnPostEventRecordTo {
            var bytes = [UInt8](repeating: 0, count: 0xf8)
            bytes[0x04] = 0xf8
            bytes[0x3a] = 0x10
            var widLE = wid.littleEndian
            withUnsafeBytes(of: &widLE) { raw in
                for i in 0..<4 { bytes[0x3c + i] = raw[i] }
            }
            let magic: [UInt8] = [0x80, 0x84, 0x2e, 0xc1]
            for offset in [0x14, 0x1c, 0x24, 0x2c] {
                for i in 0..<4 { bytes[offset + i] = magic[i] }
            }
            bytes[0x08] = 0x01
            _ = post(&psn, &bytes)
            bytes[0x08] = 0x02
            _ = post(&psn, &bytes)
        }
        return true
    }

    func diagnosticReport() -> [(symbol: String, resolved: Bool)] {
        [
            ("SLSMainConnectionID", fnMainConnectionID != nil),
            ("SLSCopyManagedDisplaySpaces", fnCopyManagedDisplaySpaces != nil),
            ("SLSCopySpacesForWindows", fnCopySpacesForWindows != nil),
            ("SLSCopyWindowsWithOptionsAndTags", fnCopyWindowsWithOptionsAndTags != nil),
            ("SLSGetWindowOwner", fnGetWindowOwner != nil),
            ("SLSConnectionGetPID", fnConnectionGetPID != nil),
            ("SLSCopyWindowProperty", fnCopyWindowProperty != nil),
            ("SLSMoveWindowsToManagedSpace", fnMoveWindowsToManagedSpace != nil),
            ("SLSSpaceGetType", fnSpaceGetType != nil),
            ("SLSGetActiveSpace", fnGetActiveSpace != nil),
            ("SLSPerformAsynchronousBridgedWindowManagementOperation", hasBridgedWindowMove),
            ("SLSSpaceSetCompatID", fnSpaceSetCompatID != nil),
            ("SLSSetWindowListWorkspace", fnSetWindowListWorkspace != nil),
            ("_AXUIElementCreateWithRemoteToken", fnAXUIElementCreateWithRemoteToken != nil),
            ("SLSSpaceCopyName", fnSpaceCopyName != nil),
            ("SLSGetWindowLevel", fnGetWindowLevel != nil),
            ("SLSGetWindowBounds", fnGetWindowBounds != nil),
            ("SLSOrderWindow", fnOrderWindow != nil),
            ("SLSWindowIteratorGetCornerRadii", fnWindowIteratorGetCornerRadii != nil),
        ] + SkyLightBorderAPI.shared.diagnosticReport() + [
            ("SLSGetSpaceManagementMode", fnGetSpaceManagementMode != nil),
            ("SLSRegisterConnectionNotifyProc", fnRegisterConnectionNotifyProc != nil),
            ("SLSRequestNotificationsForWindows", fnRequestNotificationsForWindows != nil),
            ("_SLPSSetFrontProcessWithOptions", fnSetFrontProcessWithOptions != nil),
            ("SLPSPostEventRecordTo", fnPostEventRecordTo != nil),
            ("GetProcessForPID", fnGetProcessForPID != nil),
            ("_AXUIElementGetWindow", fnAXUIElementGetWindow != nil),
            ("CoreDockSendNotification", fnCoreDockSendNotification != nil),
        ]
    }
}
