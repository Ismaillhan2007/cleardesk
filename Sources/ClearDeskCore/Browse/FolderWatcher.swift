#if canImport(CoreServices)
import CoreServices
import Foundation

/// Reports which folders changed beneath the given roots, using FSEvents (no polling).
public final class FolderWatcher: @unchecked Sendable {
    /// Owned by the stream itself, so a callback already in flight stays valid while the watcher goes away.
    private final class Handler {
        let onChange: @Sendable ([URL]) -> Void
        init(_ onChange: @escaping @Sendable ([URL]) -> Void) { self.onChange = onChange }
    }

    private let queue = DispatchQueue(label: "com.cleardesk.folderwatcher", qos: .utility)
    private var stream: FSEventStreamRef?

    public init(roots: [URL], latency: TimeInterval = 0.25, onChange: @escaping @Sendable ([URL]) -> Void) {
        let handler = Unmanaged.passRetained(Handler(onChange))
        var context = FSEventStreamContext(
            version: 0,
            info: handler.toOpaque(),
            retain: nil,
            release: { info in if let info { Unmanaged<Handler>.fromOpaque(info).release() } },
            copyDescription: nil
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, paths, _, _ in
                guard let info else { return }
                let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
                let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                handler.onChange(changed.map { URL(fileURLWithPath: $0).standardizedFileURL })
            },
            &context,
            roots.map(\.path) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
        ) else {
            handler.release()
            return
        }
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        stream = created
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
#endif
