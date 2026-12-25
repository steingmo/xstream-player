import Libmpv
import SwiftUI
import UIKit

typealias MPVVideoView = MPVMetalView

/// MoltenVK briefly sets the drawable to 1×1 to force a pending frame out, which flickers and
/// can stick. Ignoring that size is the workaround mpv itself uses (mpv-player/mpv#13651).
private final class StableMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if newValue.width > 1 && newValue.height > 1 { super.drawableSize = newValue }
        }
    }
}

/// The surface libmpv draws into on Apple TV. Desktop OpenGL (the Mac app's path) does not
/// exist here, so mpv renders with Vulkan through MoltenVK straight into this Metal layer.
final class MPVMetalView: UIView {
    private let metalLayer = StableMetalLayer()

    init() {
        // mpv reads the layer's size when it creates its swapchain and does not follow later
        // resizes, so start at full screen size rather than zero.
        super.init(frame: UIScreen.main.bounds)
        backgroundColor = .black
        isUserInteractionEnabled = false
        let scale = UIScreen.main.nativeScale
        metalLayer.contentsScale = scale
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.frame = bounds
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        layer.addSublayer(metalLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        CATransaction.commit()
    }

    /// Called between mpv_create and mpv_initialize. The view must outlive the mpv handle;
    /// PlayerController owns both and keeps the view for as long as the handle exists.
    func configureOutput(mpv: OpaquePointer) {
        // First, because a profile overwrites the options it covers. Cheap scaling keeps 4K
        // and 50/60 fps channels smooth on the older Apple TV models.
        mpv_set_option_string(mpv, "profile", "fast")
        var layerAddress = Int64(Int(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
        mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &layerAddress)
        mpv_set_option_string(mpv, "vo", "gpu-next")
        mpv_set_option_string(mpv, "gpu-api", "vulkan")
        mpv_set_option_string(mpv, "gpu-context", "moltenvk")
        mpv_set_option_string(mpv, "video-rotate", "no")
        #if targetEnvironment(simulator)
        mpv_set_option_string(mpv, "hwdec", "no")
        #else
        mpv_set_option_string(mpv, "hwdec", "videotoolbox")
        #endif
    }

    /// Only the Mac's OpenGL path needs a separate render context.
    func attachRenderContext(mpv: OpaquePointer) -> CInt { 0 }
    func detachRenderContext() {}
}

/// Hosts the video view of the engine in use. The views belong to the controller, so opening
/// and closing the player never rebuilds the video engine.
struct VideoSurface: UIViewRepresentable {
    let controller: PlayerController
    let engine: PlayerEngine   // a change of engine is what calls for an update

    final class Container: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            subviews.forEach { $0.frame = bounds }
        }
    }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        container.backgroundColor = .black
        container.addSubview(controller.videoSurface)
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        let video = controller.videoSurface
        guard container.subviews != [video] else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        container.addSubview(video)
        container.setNeedsLayout()
    }
}
