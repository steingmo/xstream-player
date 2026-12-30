import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// SwiftUI reports a swipe down and a click on the remote's down edge as the same move. This
/// notes the clicks, so the player can open the details on a swipe and change channel on a click.
final class ArrowPresses {
    fileprivate(set) var last = Date.distantPast

    /// Also true while the edge is held, which repeats the move without a new press, unless
    /// `once` is set.
    func isClick(once: Bool = false) -> Bool {
        guard Date().timeIntervalSince(last) < 0.6 else { return false }
        last = once ? .distantPast : Date()
        return true
    }
}

/// The two things about the remote that SwiftUI doesn't tell the player: whether a move was a
/// click, and that Back was pressed. The system also closes a full-screen cover on Back;
/// taking the press here makes sure it closes an open panel first, not the whole player.
struct RemoteWatcher: UIViewRepresentable {
    let arrows: ArrowPresses
    let onBack: () -> Void

    func makeUIView(context: Context) -> WatcherView { WatcherView(arrows: arrows) }
    func updateUIView(_ view: WatcherView, context: Context) { view.onBack = onBack }

    /// Listens on the window, because presses go to whichever view has focus.
    final class WatcherView: UIView, UIGestureRecognizerDelegate {
        var onBack: () -> Void = {}
        private let arrowRecognizer: ArrowRecognizer
        private let backRecognizer = UITapGestureRecognizer()

        init(arrows: ArrowPresses) {
            arrowRecognizer = ArrowRecognizer(arrows: arrows)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backRecognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
            backRecognizer.addTarget(self, action: #selector(backPressed))
            backRecognizer.delegate = self
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            for recognizer in [arrowRecognizer, backRecognizer] {
                recognizer.view?.removeGestureRecognizer(recognizer)
                window?.addGestureRecognizer(recognizer)
            }
        }

        @objc private func backPressed() { onBack() }

        /// The system's own Back handling has to wait for this one, and so never runs.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.menu.rawValue))
        }
    }

    /// Only looks: it fails at once, so the press carries on to the focused view.
    final class ArrowRecognizer: UIGestureRecognizer {
        private let arrows: ArrowPresses

        init(arrows: ArrowPresses) {
            self.arrows = arrows
            super.init(target: nil, action: nil)
            allowedTouchTypes = []
            allowedPressTypes = [UIPress.PressType.upArrow, .downArrow, .rightArrow].map { NSNumber(value: $0.rawValue) }
            cancelsTouchesInView = false
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            arrows.last = Date()
            state = .failed
        }
    }
}
