import Foundation

/// The one thread that owns the window manager, like yabai's event loop thread.
/// It runs its own CFRunLoop so AXObserver sources deliver straight onto it; everything
/// else (NSWorkspace, SkyLight callbacks, socket commands, bar clicks) is posted here.
/// The bar and other UI stay on the main thread and never wait for AX calls.
final class WMThread {
    private var runLoop: CFRunLoop!
    private var thread: Thread!

    init() {
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [unowned self] in
            self.runLoop = CFRunLoopGetCurrent()
            // A run loop without sources returns at once; keep one timer far in the future.
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1e9, 1e9, 0, 0) { _ in }
            CFRunLoopAddTimer(self.runLoop, keepAlive, .defaultMode)
            ready.signal()
            CFRunLoopRun()
        }
        t.name = "obi.wm"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
        ready.wait()
    }

    var cfRunLoop: CFRunLoop { runLoop }
    var isCurrent: Bool { Thread.current === thread }

    func async(_ block: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    func sync<T>(_ block: @escaping () -> T) -> T {
        if isCurrent { return block() }
        let done = DispatchSemaphore(value: 0)
        var result: T!
        async {
            result = block()
            done.signal()
        }
        done.wait()
        return result
    }

    func after(_ seconds: Double, _ block: @escaping () -> Void) {
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0) { _ in block() }
        CFRunLoopAddTimer(runLoop, timer, .defaultMode)
    }
}
