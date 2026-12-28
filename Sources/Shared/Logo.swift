import ImageIO
import SwiftUI

// MARK: - Channel Logos

#if canImport(AppKit)
typealias PlatformImage = NSImage
#else
typealias PlatformImage = UIImage
#endif

/// Downsamples channel logos to thumbnail pixel size off the main thread and keeps a bounded
/// in-memory cache so scrolling 30k-channel lists doesn't decode full-res PNGs on every row.
final class LogoCache: @unchecked Sendable {
    static let shared = LogoCache()

    private let cache: NSCache<NSString, PlatformImage> = {
        let c = NSCache<NSString, PlatformImage>()
        c.countLimit = 500
        c.totalCostLimit = 30_000_000
        return c
    }()

    #if os(tvOS)
    // Its own disk cache, so logos are there at once the next time the app opens.
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 4_000_000, diskCapacity: 80_000_000, directory: nil)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()
    #else
    private let session = URLSession.shared
    #endif

    private func key(_ url: URL, _ maxPixelSize: Int) -> NSString {
        "\(maxPixelSize)|\(url.absoluteString)" as NSString
    }

    func cached(for url: URL, maxPixelSize: Int) -> PlatformImage? {
        cache.object(forKey: key(url, maxPixelSize))
    }

    func image(for url: URL, maxPixelSize: Int) async -> PlatformImage? {
        let k = key(url, maxPixelSize)
        if let hit = cache.object(forKey: k) { return hit }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
              !Task.isCancelled else { return nil }

        let downsampled: (PlatformImage, Int)? = await Task.detached(priority: .utility) {
            Self.downsample(data: data, maxPixelSize: maxPixelSize)
        }.value
        guard let (img, cost) = downsampled, !Task.isCancelled else { return nil }
        cache.setObject(img, forKey: k, cost: cost)
        return img
    }

    private static func downsample(data: Data, maxPixelSize: Int) -> (PlatformImage, Int)? {
        let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, sourceOpts) else { return nil }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { return nil }
        #if canImport(AppKit)
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #else
        let img = UIImage(cgImage: cg)
        #endif
        return (img, cg.width * cg.height * 4)
    }
}

struct LogoImage: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    var placeholderFont: Font = .body
    /// Shown instead of the TV symbol while there is no picture.
    var placeholder: String? = nil

    @State private var image: PlatformImage?

    private var maxPixelSize: Int { Int(max(width, height) * 2) }

    private func platformImage(_ image: PlatformImage) -> Image {
        #if canImport(AppKit)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }

    var body: some View {
        Group {
            if let image = image ?? url.flatMap({ LogoCache.shared.cached(for: $0, maxPixelSize: maxPixelSize) }) {
                platformImage(image)
                    .resizable()
                    .scaledToFit()
            } else if let placeholder {
                Text(placeholder).font(placeholderFont).lineLimit(1).minimumScaleFactor(0.5)
            } else {
                Image(systemName: "tv")
                    .font(placeholderFont)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: height)
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = LogoCache.shared.cached(for: url, maxPixelSize: maxPixelSize) {
                image = hit
                return
            }
            image = nil
            image = await LogoCache.shared.image(for: url, maxPixelSize: maxPixelSize)
        }
    }
}

/// Reuse one decoded size across the fixture list, search, team picker and large match cards.
struct ClubCrest<Fallback: View>: View {
    let team: String
    let size: CGFloat
    @ViewBuilder let fallback: () -> Fallback
    @State private var loaded: (url: URL, image: PlatformImage)?

    var body: some View {
        if let url = PremierLeagueCrests.url(for: team) {
            Group {
                if let image = loaded?.url == url ? loaded?.image : LogoCache.shared.cached(for: url, maxPixelSize: 206) {
                    #if os(macOS)
                    Image(nsImage: image).resizable().scaledToFit()
                    #else
                    Image(uiImage: image).resizable().scaledToFit()
                    #endif
                } else {
                    fallback()
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .task(id: url) {
                if let image = await LogoCache.shared.image(for: url, maxPixelSize: 206), !Task.isCancelled {
                    loaded = (url, image)
                }
            }
        } else {
            fallback()
        }
    }
}
