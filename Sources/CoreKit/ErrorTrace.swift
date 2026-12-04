import CCoreKitErrorTrace
import Runtime
import Synchronization

/// Records where each error is thrown, so that ``errorDescription(_:)`` leads with the calls that got there:
/// `OrderService.submit (OrderService.swift:24) -> Warehouse.reserve (Warehouse.swift:10): out of stock`.
///
/// A trace belongs to the instance that was thrown. Code that copies the error out of it, as
/// `catch let error as OutOfStock` does, holds an error without a trace, and an error thrown from a
/// `throws(OutOfStock)` function never has one. `CancellationError` is not traced.
public enum ErrorTrace {
    /// Starts recording, for the whole process. Call it when the app starts; further calls do nothing.
    ///
    /// Before macOS 26, which has no backtraces, nothing is recorded.
    public static func install() {
        if #available(macOS 26, *) { _ = Recorder.installed }
    }

    /// The calls that led to the throw of `error`, outermost first, or nil when none were recorded.
    static func callChain(of error: any Error) -> String? {
        guard #available(macOS 26, *) else { return nil }
        // A wrapper is thrown further out than its cause, so the cause knows more of the way.
        if let cause = (error as? ContextError)?.cause, let callChain = callChain(of: cause) { return callChain }
        return Recorder.backtrace(of: error).flatMap(Recorder.callChain)
    }
}

@available(macOS 26, *)
private enum Recorder {
    struct Recording {
        let address: UInt
        /// Nil once the error is freed. Its address may then belong to a new error, so a second throw at an address
        /// is a rethrow only while this error lives.
        weak var error: (any AnyObject & Sendable)?
        let backtrace: Backtrace
    }

    /// The latest recordings, of which the oldest is overwritten first: a trace is read soon after its throw.
    struct Recordings {
        var slots: [Recording] = []
        var oldest = 0
    }

    static let capacity = 256
    static let recordings = Mutex(Recordings())

    /// Captured once: Linux reads the images to tell async frames apart, and looking them up on every throw is slow.
    static let images = ImageMap.capture()

    static let installed: Void = {
        _ = images
        corekit_install_will_throw { box in
            if let box { record(UnsafeRawPointer(box)) }
        }
    }()

    /// Runs on every throw, so it keeps addresses only. Their symbols are looked up when a trace is asked for.
    static func record(_ box: UnsafeRawPointer) {
        // An `any Error` is one pointer, to the box that holds the error.
        let error = unsafeBitCast(box, to: (any Error).self)
        // Cancellation is no failure, and some code throws it all the time: a connection pool that cancels its timers.
        guard type(of: error) != CancellationError.self, let backtrace = try? Backtrace.capture(images: images) else { return }

        let object = unsafeBitCast(box, to: (any AnyObject & Sendable).self)
        let new = Recording(address: UInt(bitPattern: box), error: object, backtrace: backtrace)
        recordings.withLock { recordings in
            if let index = recordings.slots.firstIndex(where: { $0.address == new.address }) {
                // A rethrow keeps the trace of the first throw, which is the deepest.
                if recordings.slots[index].error == nil { recordings.slots[index] = new }
            } else if recordings.slots.count < capacity {
                recordings.slots.append(new)
            } else {
                recordings.slots[recordings.oldest] = new
                recordings.oldest = (recordings.oldest + 1) % capacity
            }
        }
    }

    static func backtrace(of error: any Error) -> Backtrace? {
        // Reads the address of the box out of the existential. `unsafeBitCast(error, to: UInt.self)` would open the
        // existential and cast the error's own value.
        var error = error
        let address = withUnsafePointer(to: &error) { UnsafeRawPointer($0).load(as: UInt.self) }
        return recordings.withLock { $0.slots.first { $0.address == address && $0.error != nil }?.backtrace }
    }

    /// Call chains by the addresses of their frames. Symbolication takes from milliseconds to seconds, and a failure
    /// tends to come again.
    static let callChains = Mutex<[[Backtrace.Address]: String?]>([:])

    /// `OrderService.submit (OrderService.swift:24) -> Warehouse.reserve (Warehouse.swift:10)`, or nil when no frame
    /// is left to show.
    static func callChain(_ backtrace: Backtrace) -> String? {
        let addresses = backtrace.frames.map(\.originalProgramCounter)
        // The lock is held while symbolicating, so tasks that hit the same new failure at once wait for one result.
        return callChains.withLock { callChains in
            if let known = callChains[addresses] { return known }
            // Bounds the memory of a process that keeps failing in new ways.
            if callChains.count >= 1024 { callChains.removeAll() }
            let callChain = symbolicatedCallChain(backtrace)
            callChains[addresses] = callChain
            return callChain
        }
    }

    static func symbolicatedCallChain(_ backtrace: Backtrace) -> String? {
        let calls = (backtrace.symbolicated(with: images)?.frames ?? [])
            // The innermost frames are the recording itself, down to the C function the runtime calls.
            .drop { $0.symbol?.rawName.hasSuffix("corekit_will_throw") != true }
            .compactMap(\.symbol)
            // Swift functions only: no runtime, libc or thread start, and no thunks or compiler-generated entry points.
            .filter { ($0.rawName.hasPrefix("$s") || $0.rawName.hasPrefix("_$s")) && !$0.isSwiftThunk && !$0.isSystemFunction }
            .compactMap { symbol -> String? in
                let function = symbol.name.prefix { $0 != "(" }
                guard let location = symbol.sourceLocation else { return String(function) }
                // SwiftPM and Xcode keep the sources of dependencies in a `checkouts` directory. A request runs below
                // many frames of its server and router, which say nothing about the failure.
                if location.path.contains("/checkouts/") { return nil }
                return "\(function) (\(location.path.split(separator: "/").last ?? ""):\(location.line))"
            }
        return calls.isEmpty ? nil : calls.reversed().joined(separator: " -> ")
    }
}
