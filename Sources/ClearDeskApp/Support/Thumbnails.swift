import AppKit
import ClearDeskCore
import QuickLookThumbnailing

/// File icons right away, real previews as soon as they are ready.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private let previews = NSCache<NSString, NSImage>()
    private let icons = NSCache<NSString, NSImage>()

    private init() {
        previews.countLimit = 1500
        icons.countLimit = 3000
    }

    func icon(for item: FileItem) -> NSImage {
        // Keyed by date as well, so custom icons and replaced files refresh.
        let key = "\(item.id)|\(item.modifiedAt.timeIntervalSince1970)" as NSString
        if let cached = icons.object(forKey: key) { return cached }
        let image = NSWorkspace.shared.icon(forFile: item.url.path)
        icons.setObject(image, forKey: key)
        return image
    }

    func cachedPreview(for item: FileItem, size: CGFloat) -> NSImage? {
        previews.object(forKey: key(item, size))
    }

    /// Calls back on the main thread, or not at all if there is nothing better than the icon.
    func loadPreview(for item: FileItem, size: CGFloat, then deliver: @escaping (NSImage) -> Void) {
        guard !item.isDirectory else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: size, height: size),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            guard let image = representation?.nsImage else { return }
            DispatchQueue.main.async {
                self.previews.setObject(image, forKey: self.key(item, size))
                deliver(image)
            }
        }
    }

    private func key(_ item: FileItem, _ size: CGFloat) -> NSString {
        "\(item.id)|\(item.modifiedAt.timeIntervalSince1970)|\(Int(size))" as NSString
    }
}
