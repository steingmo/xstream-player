import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// SwiftUI reports a swipe down and a click on the remote's down edge as the same move. This
/// notes the clicks, so the player can open the details on a swipe and change channel on a click.
final class ArrowPresses {
    fileprivate(set) var last = Date.distantPast

    /// Also true while the edge is held, which repeats the move without a new press.
    func isClick() -> Bool {
        guard Date().timeIntervalSince(last) < 0.6 else { return false }
        last = Date()
        return true
    }
}

struct ArrowPressWatcher: UIViewRepresentable {
    let presses: ArrowPresses

    func makeUIView(context: Context) -> WatcherView { WatcherView(presses: presses) }
    func updateUIView(_ view: WatcherView, context: Context) {}

    /// Listens on the window, because presses go to whichever view has focus.
    final class WatcherView: UIView {
        private let recognizer: Recognizer

        init(presses: ArrowPresses) {
            recognizer = Recognizer(presses: presses)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
    }

    /// Only looks: it fails at once, so the press carries on to the focused view.
    final class Recognizer: UIGestureRecognizer {
        private let presses: ArrowPresses

        init(presses: ArrowPresses) {
            self.presses = presses
            super.init(target: nil, action: nil)
            allowedTouchTypes = []
            allowedPressTypes = [UIPress.PressType.upArrow, .downArrow].map { NSNumber(value: $0.rawValue) }
            cancelsTouchesInView = false
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            self.presses.last = Date()
            state = .failed
        }
    }
}
