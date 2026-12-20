import AppKit
import BridgeCore
import ImageIO
import SwiftUI

/// A project's showcase: cover image, tagline, headline numbers and a few
/// stills, all from local files the profile names. Presentation only; it
/// never stands in for a release record or a check.
struct ProjectShowcaseView: View {
    var showcase: ProjectProfile.Showcase
    /// Wide pages put the cover beside the details; narrow ones stack them.
    var wide: Bool

    var body: some View {
        Group {
            if wide, showcase.cover == nil, showcase.gallery?.isEmpty != false,
               let items = showcase.highlights, !items.isEmpty, items.count <= 3 {
                HStack(spacing: 0) {
                    if let tagline = showcase.tagline {
                        Text(tagline).font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(BridgeTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                    }
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        Divider()
                        highlight(item).frame(width: 164)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 14)
            } else if wide {
                HStack(alignment: .top, spacing: 0) {
                    if let image = showcase.cover {
                        // Fills the row's height, which the details set.
                        ShowcaseImageButton(image: image, maxPixel: 1_600, corner: 0, prominentPlay: true)
                            .frame(maxWidth: .infinity, minHeight: 340, maxHeight: .infinity)
                        Rectangle().fill(BridgeTheme.separator).frame(width: 1)
                    }
                    details.frame(width: 480, alignment: .topLeading)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if let image = showcase.cover {
                        coverView(image)
                            .aspectRatio(2.2, contentMode: .fit)
                        Divider().overlay(BridgeTheme.separator)
                    }
                    details
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: BridgeTheme.radiusCard, style: .continuous).fill(BridgeTheme.surface))
        .clipShape(RoundedRectangle(cornerRadius: BridgeTheme.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: BridgeTheme.radiusCard, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Showcase")
    }

    private func coverView(_ image: ProjectProfile.Showcase.Image) -> some View {
        ShowcaseImageButton(image: image, maxPixel: 1_600, corner: 0, prominentPlay: true)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let tagline = showcase.tagline {
                Text(tagline).font(.system(size: 15, weight: .medium)).foregroundStyle(BridgeTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let highlights = showcase.highlights, !highlights.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 3), spacing: 1) {
                    ForEach(Array(highlights.enumerated()), id: \.offset) { _, item in highlight(item) }
                }
                .background(BridgeTheme.separator)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(BridgeTheme.separator, lineWidth: 1))
            }
            if let gallery = showcase.gallery, !gallery.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: wide ? (gallery.count == 4 || gallery.count == 2 ? 2 : min(3, gallery.count)) : min(4, gallery.count)), spacing: 8) {
                    ForEach(Array(gallery.enumerated()), id: \.offset) { _, image in
                        ShowcaseImageButton(image: image, maxPixel: 520, corner: 6, prominentPlay: false)
                            .aspectRatio(16 / 10, contentMode: .fit)
                    }
                }
            }
        }
        .padding(20)
    }

    private func highlight(_ item: ProjectProfile.Showcase.Highlight) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.value).font(.system(size: 20, weight: .semibold)).monospacedDigit().foregroundStyle(BridgeTheme.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(item.label).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(BridgeTheme.inkRaised)
        .help(item.source.map { "From \(($0.path as NSString).lastPathComponent)\($0.line.map { ":\($0)" } ?? "")" } ?? item.label)
        .accessibilityElement(children: .combine)
    }
}

/// A local image that reveals its file (or a related media file) in Finder.
private struct ShowcaseImageButton: View {
    var image: ProjectProfile.Showcase.Image
    var maxPixel: CGFloat
    var corner: CGFloat
    var prominentPlay: Bool
    @State private var hovering = false

    private var target: String { image.opens ?? image.path }
    private var playsMedia: Bool {
        guard let opens = image.opens else { return false }
        return ["mp4", "mov", "m4v"].contains((opens as NSString).pathExtension.lowercased())
    }

    var body: some View {
        Button { ProjectOverviewFileAction.reveal(target) } label: {
            ShowcaseImage(path: image.path, maxPixel: maxPixel)
                .overlay(alignment: .bottomLeading) {
                    if playsMedia {
                        Label(prominentPlay ? "Show trailer in Finder" : "Show video", systemImage: "folder")
                            .font(prominentPlay ? BridgeFont.secondaryMedium : BridgeFont.micro)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, prominentPlay ? 12 : 7).padding(.vertical, prominentPlay ? 7 : 4)
                            .background(Capsule().fill(Color.black.opacity(hovering ? 0.78 : 0.62)))
                            .padding(prominentPlay ? 16 : 6)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.white.opacity(hovering ? 0.22 : 0), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(image.caption.map { "\($0) · shows \((target as NSString).lastPathComponent) in Finder" } ?? "Shows \((target as NSString).lastPathComponent) in Finder")
        .accessibilityLabel(image.caption ?? (playsMedia ? "Trailer" : "Image"))
        .accessibilityHint("Shows \((target as NSString).lastPathComponent) in Finder")
    }
}

/// Downsampled off the main thread and cached; a missing file shows a quiet placeholder.
private struct ShowcaseImage: View {
    var path: String
    var maxPixel: CGFloat
    @State private var loaded: (path: String, image: NSImage?)?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle().fill(BridgeTheme.well)
                if let image = loaded?.path == path ? loaded?.image : nil {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else if loaded?.path == path {
                    Label("Image unavailable", systemImage: "photo").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
        }
        .task(id: path) {
            let key = "\(path)#\(Int(maxPixel))"
            if let cached = ShowcaseImageCache.shared.object(forKey: key as NSString) { loaded = (path, cached); return }
            let size = maxPixel, file = path
            let thumbnail = await Task.detached(priority: .utility) { ShowcaseImageCache.downsample(file, maxPixel: size) }.value
            guard !Task.isCancelled else { return }
            let image = thumbnail.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            if let image { ShowcaseImageCache.shared.setObject(image, forKey: key as NSString) }
            loaded = (path, image)
        }
    }
}

enum ShowcaseImageCache {
    static let shared: NSCache<NSString, NSImage> = { let cache = NSCache<NSString, NSImage>(); cache.countLimit = 24; return cache }()

    static func downsample(_ path: String, maxPixel: CGFloat) -> CGImage? {
        guard let bytes = ProjectMemoryReviewedChanges.stableBytes(path: path, limit: 24 * 1024 * 1024),
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
