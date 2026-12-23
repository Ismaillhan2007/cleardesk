import AppKit
import ClearDeskCore

final class IconCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("IconCell")

    private let icon = NSImageView()
    private let iconPlate = NSView()
    private let namePlate = NSView()
    let name = NameField.make()
    private let detail = NSTextField(labelWithString: "")
    private var iconSize: NSLayoutConstraint?
    private(set) var item: FileItem?

    static func size(forIcon size: CGFloat) -> NSSize { NSSize(width: max(size + 36, 96), height: size + 62) }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        iconPlate.wantsLayer = true
        iconPlate.layer?.cornerRadius = 8
        namePlate.wantsLayer = true
        namePlate.layer?.cornerRadius = 4
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        // Clicks and drags belong to the collection view.
        icon.unregisterDraggedTypes()
        name.alignment = .center
        name.font = .systemFont(ofSize: 12)
        name.maximumNumberOfLines = 2
        name.cell?.wraps = true
        name.cell?.truncatesLastVisibleLine = true
        name.onEnd = { [weak self] in self?.updateHighlight() }
        detail.alignment = .center
        detail.font = .systemFont(ofSize: 10)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle

        for child in [iconPlate, icon, namePlate, name, detail] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        let size = icon.widthAnchor.constraint(equalToConstant: 64)
        iconSize = size
        NSLayoutConstraint.activate([
            size,
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            icon.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            icon.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconPlate.topAnchor.constraint(equalTo: icon.topAnchor, constant: -4),
            iconPlate.bottomAnchor.constraint(equalTo: icon.bottomAnchor, constant: 4),
            iconPlate.leadingAnchor.constraint(equalTo: icon.leadingAnchor, constant: -4),
            iconPlate.trailingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            name.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 8),
            name.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            name.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -8),
            namePlate.topAnchor.constraint(equalTo: name.topAnchor, constant: -1),
            namePlate.bottomAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
            namePlate.leadingAnchor.constraint(equalTo: name.leadingAnchor, constant: -3),
            namePlate.trailingAnchor.constraint(equalTo: name.trailingAnchor, constant: 3),
            detail.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),
            detail.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -8)
        ])
    }

    func show(_ item: FileItem, size: CGFloat, detail text: String, pinned: Bool) {
        let isNewItem = self.item?.id != item.id
        self.item = item
        iconSize?.constant = size
        name.preferredMaxLayoutWidth = Self.size(forIcon: size).width - 8
        if !name.isRenaming { name.stringValue = item.displayName }
        view.toolTip = item.displayName

        let line = NSMutableAttributedString(attributedString: FinderTag.dots(item.tags))
        if pinned { line.append(NSAttributedString(string: "📌")) }
        if line.length > 0, !text.isEmpty { line.append(NSAttributedString(string: " ")) }
        line.append(NSAttributedString(string: text))
        detail.attributedStringValue = line
        icon.alphaValue = item.isHidden ? 0.5 : 1

        if let ready = Thumbnails.shared.cachedPreview(for: item, size: size) {
            icon.image = ready
        } else {
            if isNewItem || icon.image == nil { icon.image = Thumbnails.shared.icon(for: item) }
            Thumbnails.shared.loadPreview(for: item, size: size) { [weak self] image in
                guard let self, self.item == item else { return }
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.15
                self.icon.layer?.add(fade, forKey: "preview")
                self.icon.image = image
            }
        }
        view.setAccessibilityLabel(item.displayName)
        updateHighlight()
    }

    override var isSelected: Bool { didSet { updateHighlight() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateHighlight() } }

    private func updateHighlight() {
        guard isViewLoaded else { return }
        let isDropTarget = highlightState == .asDropTarget
        let chosen = isSelected || highlightState == .forSelection || isDropTarget
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            iconPlate.layer?.backgroundColor = isDropTarget
                ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
                : (chosen ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor : NSColor.clear.cgColor)
            namePlate.layer?.backgroundColor = chosen && !name.isRenaming ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
        }
        if !name.isRenaming { name.textColor = chosen ? .alternateSelectedControlTextColor : .labelColor }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        item = nil
        icon.image = nil
    }
}

final class GroupHeader: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("GroupHeader")
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
}
