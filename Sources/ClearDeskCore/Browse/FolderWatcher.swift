#if canImport(CoreServices)
import CoreServices
import Foundation

/// Reports which folders changed beneath the given roots, using FSEvents (no polling).
public final class FolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.cleardesk.folderwatcher", qos: .utility)
    private let onChange: @Sendable ([URL]) -> Void
    private var stream: FSEventStreamRef?

    public init(roots: [URL], latency: TimeInterval = 0.25, onChange: @escaping @Sendable ([URL]) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, paths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
                let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                watcher.onChange(changed.map { URL(fileURLWithPath: $0).standardizedFileURL })
            },
            &context,
            roots.map(\.path) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }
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
