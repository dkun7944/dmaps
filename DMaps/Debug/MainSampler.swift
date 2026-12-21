#if DEBUG
import Foundation
import MachO
import QuartzCore

/// DMAPS_STACKS=1: a sampling profiler for the main thread that runs inside the app. It's for the
/// phone, where Instruments can't always be had (Xcode 26.3 loses its recording of an iOS 27.2 phone
/// after a second), and it sees what a CPU profile doesn't: the main thread waiting on something.
///
/// About a thousand times a second another thread stops the main thread for an instant, follows its
/// frame pointers, and keeps the return addresses. They go to Documents/stacks.bin as they are, with
/// where every loaded library sits in Documents/stacks-images.txt; scripts/stacks.py puts names to
/// them on the Mac. Times are the hitch log's (see DebugHUD): milliseconds since launch.
enum MainSampler {
    static let enabled = ProcessInfo.processInfo.environment["DMAPS_STACKS"] == "1"
    private static var started = false

    /// From the main thread. `clock`: the moment the times count from.
    static func start(clock: CFTimeInterval) {
        guard enabled, !started else { return }
        started = true
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stacks = docs.appendingPathComponent("stacks.bin"), images = docs.appendingPathComponent("stacks-images.txt")
        FileManager.default.createFile(atPath: stacks.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: stacks) else { return }
        let main = mach_thread_self()
        let me = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(me))
        let bottom = top - UInt(pthread_get_stacksize_np(me))
        let thread = Thread { run(main: main, stack: bottom..<top, clock: clock, out: out, images: images) }
        thread.name = "main sampler"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private static func run(main: thread_t, stack: Range<UInt>, clock: CFTimeInterval, out: FileHandle, images: URL) {
        let maxDepth = 400
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: maxDepth)
        let state = UnsafeMutablePointer<arm_thread_state64_t>.allocate(capacity: 1)
        let words = UnsafeMutableRawPointer(state).assumingMemoryBound(to: natural_t.self)
        let stateWords = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let capacity = 1 << 19
        let buffer = UnsafeMutablePointer<UInt64>.allocate(capacity: capacity)
        let low = stack.lowerBound, high = stack.upperBound
        var used = 0, flushed = CACurrentMediaTime(), imageCount: UInt32 = 0

        while true {
            usleep(1000)
            let now = CACurrentMediaTime()
            var n = 0
            // While the main thread is stopped, nothing here may take a lock it could be holding: no
            // allocation, no printing, only reads of its stack into memory set aside beforehand.
            if thread_suspend(main) == KERN_SUCCESS {
                var count = stateWords
                if thread_get_state(main, ARM_THREAD_STATE64, words, &count) == KERN_SUCCESS {
                    frames[0] = UInt(state.pointee.__pc)
                    n = 1
                    var fp = UInt(state.pointee.__fp)
                    let sp = UInt(state.pointee.__sp)
                    if sp >= low, sp < high {
                        // Each frame record is (the caller's record, the address to return to).
                        while n < maxDepth, fp >= sp, fp <= high - 16, fp & 7 == 0, let record = UnsafePointer<UInt>(bitPattern: fp) {
                            frames[n] = record[1]
                            n += 1
                            let next = record[0] & 0x0000_ffff_ffff_ffff   // without the mark an async frame carries
                            if next <= fp { break }
                            fp = next
                        }
                    }
                }
                thread_resume(main)
            }
            buffer[used] = UInt64(max(0, (now - clock) * 1_000_000))
            buffer[used + 1] = UInt64(n)
            for i in 0..<n { buffer[used + 2 + i] = UInt64(frames[i]) }
            used += 2 + n

            if used > capacity - maxDepth - 2 || now - flushed > 0.5 {
                out.write(Data(bytes: buffer, count: used * MemoryLayout<UInt64>.size))
                used = 0
                flushed = now
                // Libraries come in as the app goes (the keyboard's, at the first tap on a field).
                let loaded = _dyld_image_count()
                if loaded != imageCount {
                    imageCount = loaded
                    writeImages(to: images)
                }
            }
        }
    }

    /// One line a library: where its code starts, how long it is, and its path.
    private static func writeImages(to url: URL) {
        var text = "os \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        for i in 0..<_dyld_image_count() {
            guard let header = _dyld_get_image_header(i), let name = _dyld_get_image_name(i) else { continue }
            var size: UInt64 = 0
            var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
            for _ in 0..<header.pointee.ncmds {
                let c = command.assumingMemoryBound(to: load_command.self).pointee
                if c.cmd == UInt32(LC_SEGMENT_64) {
                    let segment = command.assumingMemoryBound(to: segment_command_64.self).pointee
                    let isText = withUnsafeBytes(of: segment.segname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } == "__TEXT"
                    if isText { size = segment.vmsize; break }
                }
                command = command.advanced(by: Int(c.cmdsize))
            }
            text += String(format: "%lx %llx ", UInt(bitPattern: header), size) + String(cString: name) + "\n"
        }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
