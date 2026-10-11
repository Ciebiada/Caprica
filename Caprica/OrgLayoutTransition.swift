//
//  OrgLayoutTransition.swift
//  Caprica
//

import UIKit

/// Plays a change to how a stretch of text is laid out: a fold opening or closing,
/// a task changing state, a planning line appearing under its headline.
///
/// TextKit applies such a change in a single step, so the motion is played by
/// pictures of the text drawn before and after it. They are laid over the text view
/// in its own scrolling coordinates and come to rest exactly where the real text
/// already is, at which point they are removed.
@MainActor
final class OrgLayoutTransition {
    /// How the text looked before the change.
    struct Snapshot {
        fileprivate let top: CGFloat
        fileprivate let bottom: CGFloat
        fileprivate let image: UIImage?
        fileprivate let viewport: CGRect
    }

    private struct Extent {
        let top: CGFloat
        var bottom: CGFloat
        var fragments: [NSTextLayoutFragment] = []
    }

    private weak var textView: UITextView?
    /// Holds the pictures at a fixed depth in the text view. It has no size, so it
    /// never covers anything itself, and its origin is the text view's own.
    private let stage = UIView()
    private var overlay: UIView?

    private static let moveDuration: TimeInterval = 0.35
    private static let fadeDuration: TimeInterval = 0.2

    /// Create this while the editor is being built. The pictures then sit over the
    /// text but under what UIKit lays over a scroll view later on: the scroll edge
    /// effect beneath the navigation bar, and the scroll indicators.
    init(textView: UITextView) {
        self.textView = textView
        stage.isUserInteractionEnabled = false
        textView.addSubview(stage)
    }

    var isRunning: Bool { overlay != nil }

    /// Records the paragraphs in `range` ahead of a change to them. There is nothing
    /// to record when the first of them is off screen: the change then has no fixed
    /// point on screen to move around.
    func snapshot(of range: NSRange) -> Snapshot? {
        guard let textView, !UIAccessibility.isReduceMotionEnabled else { return nil }
        let viewport = textView.bounds
        guard let extent = self.extent(of: range, upTo: viewport.maxY),
              let first = extent.fragments.first,
              first.layoutFragmentFrame.maxY + textView.textContainerInset.top > viewport.minY,
              extent.top > viewport.minY - viewport.height else { return nil }
        let top = aligned(extent.top)
        return Snapshot(
            top: extent.top,
            bottom: extent.bottom,
            image: image(of: extent.fragments, from: top, height: extent.bottom - top),
            viewport: viewport
        )
    }

    /// Plays the change from `snapshot` to the current layout of `range`, which is the
    /// same paragraphs after the change. `emphasis` is a rectangle in the text view,
    /// inside those paragraphs, that pops as it changes. Without a usable snapshot the
    /// change cross-fades, which is also what Reduce Motion asks for.
    func animate(from snapshot: Snapshot?, to range: NSRange, emphasizing emphasis: CGRect? = nil) {
        cancel()
        guard let textView else { return }
        if let snapshot, move(from: snapshot, to: range, emphasizing: emphasis) { return }
        UIView.transition(
            with: textView,
            duration: Self.fadeDuration,
            options: [.transitionCrossDissolve, .allowUserInteraction],
            animations: nil
        )
    }

    /// Shows the real text at once. The pictures describe the text as it was laid out
    /// when they were drawn, so anything that changes it again ends the transition.
    func cancel() {
        overlay?.removeFromSuperview()
        overlay = nil
    }

    private func move(from snapshot: Snapshot, to range: NSRange, emphasizing emphasis: CGRect?) -> Bool {
        guard let textView else { return false }
        let viewport = textView.bounds
        // The change may also have scrolled the text. The pictures cover everything
        // either viewport shows, and start out displaced by the distance scrolled.
        let scroll = viewport.minY - snapshot.viewport.minY
        guard abs(viewport.width - snapshot.viewport.width) < 0.5,
              abs(scroll) < viewport.height else { return false }
        let visible = viewport.union(snapshot.viewport)
        guard let extent = self.extent(of: range, upTo: visible.maxY),
              abs(extent.top - snapshot.top) < 1 else { return false }

        let top = aligned(extent.top)
        let scrolls = abs(scroll) > 0.5
        // Text above the change only moves when the view scrolls, so it is otherwise
        // left uncovered, along with any caret and selection in it.
        let coverTop = scrolls ? visible.minY : top
        guard visible.maxY - coverTop >= 1 else { return false }

        let background = textView.backgroundColor ?? .systemBackground
        let width = viewport.width
        func plate(_ image: UIImage?, at y: CGFloat, height: CGFloat) -> UIView {
            let plate = UIView(frame: CGRect(x: 0, y: y - coverTop, width: width, height: height))
            plate.backgroundColor = background
            if let image {
                plate.addSubview(UIImageView(image: image))
            }
            return plate
        }

        let overlay = UIView(frame: CGRect(
            x: 0, y: coverTop, width: width, height: visible.maxY - coverTop
        ))
        // Scrolling during the transition must not reveal a picture reaching past
        // the text it was drawn for.
        let pictures = UIView(frame: overlay.bounds)
        pictures.clipsToBounds = true
        overlay.addSubview(pictures)

        if scrolls, top > visible.minY {
            let fragments = self.fragments(before: range.location, downTo: visible.minY)
            pictures.addSubview(plate(
                image(of: fragments, from: visible.minY, height: top - visible.minY),
                at: visible.minY, height: top - visible.minY
            ))
        }

        // The changed paragraphs: the new picture underneath, the old one fading out
        // over it. Where the two agree nothing appears to happen.
        let afterImage = image(of: extent.fragments, from: top, height: extent.bottom - top)
        let height = max(extent.bottom, snapshot.bottom) - top
        pictures.addSubview(plate(afterImage, at: top, height: height))
        let before = plate(snapshot.image, at: top, height: height)
        pictures.addSubview(before)

        // Everything after them slides from where it was to where it is now, covering
        // or uncovering the changed paragraphs as it goes.
        var following: UIView?
        let followingLength = visible.maxY - min(extent.bottom, snapshot.bottom)
        if followingLength >= 1 {
            let end = NSMaxRange(range)
            let rest = self.extent(
                of: NSRange(location: end, length: textView.textStorage.length - end),
                height: followingLength
            )
            let view = plate(
                rest.flatMap { image(of: $0.fragments, from: aligned($0.top), height: followingLength) },
                at: aligned(snapshot.bottom), height: followingLength
            )
            pictures.addSubview(view)
            following = view
        }

        var pop: UIView?
        if let emphasis, let afterImage,
           let (image, frame) = crop(afterImage, to: emphasis.offsetBy(dx: 0, dy: -top)) {
            let view = UIImageView(image: image)
            view.frame = frame.offsetBy(dx: 0, dy: top - coverTop)
            overlay.addSubview(view)
            pop = view
        }

        overlay.transform = CGAffineTransform(translationX: 0, y: scroll)
        stage.addSubview(overlay)
        self.overlay = overlay

        // The old picture fades quickly, so that text which merely changed places is
        // not seen twice for long, while the slide takes its time.
        var running = 0
        let finish: @MainActor (Bool) -> Void = { [weak self] _ in
            running -= 1
            guard running == 0 else { return }
            overlay.removeFromSuperview()
            if self?.overlay === overlay {
                self?.overlay = nil
            }
        }
        running += 1
        UIView.animate(
            withDuration: Self.fadeDuration, delay: 0,
            options: [.curveEaseOut, .allowUserInteraction],
            animations: { before.alpha = 0 },
            completion: finish
        )
        let rest = aligned(extent.bottom) - coverTop
        if scrolls || abs(extent.bottom - snapshot.bottom) > 0.5 {
            running += 1
            UIView.animate(
                springDuration: Self.moveDuration, bounce: 0, options: [.allowUserInteraction],
                animations: {
                    overlay.transform = .identity
                    following?.frame.origin.y = rest
                },
                completion: finish
            )
        } else {
            overlay.transform = .identity
            following?.frame.origin.y = rest
        }
        if let pop {
            running += 1
            UIView.animateKeyframes(
                withDuration: 0.3, delay: 0, options: [.allowUserInteraction],
                animations: {
                    UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.4) {
                        pop.transform = CGAffineTransform(scaleX: 1.2, y: 1.2)
                    }
                    UIView.addKeyframe(withRelativeStartTime: 0.4, relativeDuration: 0.6) {
                        pop.transform = .identity
                    }
                },
                // Unlike the other animations, this completion isn't main-actor
                // isolated in the SDK, though UIKit calls it on the main thread.
                completion: { finished in MainActor.assumeIsolated { finish(finished) } }
            )
        }
        return true
    }

    private var scale: CGFloat {
        max(textView?.traitCollection.displayScale ?? 1, 1)
    }

    /// Pictures start on whole pixels, so their text is as sharp as the text view's.
    private func aligned(_ y: CGFloat) -> CGFloat {
        (y * scale).rounded(.down) / scale
    }

    /// The layout fragments of `range` in text view coordinates, as far down as
    /// `limit` and no taller than `height`. `bottom` is where the text after the range
    /// begins, or where the search stopped when that is further down.
    private func extent(
        of range: NSRange,
        upTo limit: CGFloat = .greatestFiniteMagnitude,
        height: CGFloat = .greatestFiniteMagnitude
    ) -> Extent? {
        guard let textView, range.length > 0,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let start = contentManager.location(
                  contentManager.documentRange.location, offsetBy: range.location
              ) else { return nil }
        let inset = textView.textContainerInset.top
        var extent: Extent?
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: inset)
            let offset = contentManager.offset(
                from: contentManager.documentRange.location,
                to: fragment.rangeInElement.location
            )
            var current = extent ?? Extent(top: frame.minY, bottom: frame.minY)
            defer { extent = current }
            guard offset < NSMaxRange(range), frame.minY < limit,
                  frame.minY - current.top < height else {
                current.bottom = frame.minY
                return false
            }
            current.fragments.append(fragment)
            current.bottom = frame.maxY
            return true
        }
        guard var extent else { return nil }
        extent.bottom = min(extent.bottom, limit)
        return extent
    }

    /// The fragments above the paragraph at `offset`, up to `limit`.
    private func fragments(before offset: Int, downTo limit: CGFloat) -> [NSTextLayoutFragment] {
        guard let textView,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let start = contentManager.location(
                  contentManager.documentRange.location, offsetBy: offset
              ) else { return [] }
        let inset = textView.textContainerInset.top
        var fragments: [NSTextLayoutFragment] = []
        layoutManager.enumerateTextLayoutFragments(
            from: start, options: [.reverse, .ensuresLayout]
        ) { fragment in
            let fragmentOffset = contentManager.offset(
                from: contentManager.documentRange.location,
                to: fragment.rangeInElement.location
            )
            // A reverse enumeration may begin with the paragraph at `offset` itself.
            guard fragmentOffset < offset else { return true }
            guard fragment.layoutFragmentFrame.maxY + inset > limit else { return false }
            fragments.append(fragment)
            return true
        }
        return fragments
    }

    /// Draws fragments the way the text view does, onto its background, with the
    /// picture's top edge at `top` in text view coordinates.
    private func image(of fragments: [NSTextLayoutFragment], from top: CGFloat, height: CGFloat) -> UIImage? {
        guard let textView, height >= 1, textView.bounds.width >= 1 else { return nil }
        let inset = textView.textContainerInset
        // An opaque picture ending part-way through a pixel would end in a dark line.
        let size = CGSize(
            width: (textView.bounds.width * scale).rounded(.up) / scale,
            height: (height * scale).rounded(.up) / scale
        )
        let format = UIGraphicsImageRendererFormat(for: textView.traitCollection)
        format.opaque = true
        var image: UIImage?
        // Theme colours are dynamic and resolve against the current traits.
        textView.traitCollection.performAsCurrent {
            image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                (textView.backgroundColor ?? .systemBackground).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                for fragment in fragments {
                    let frame = fragment.layoutFragmentFrame
                    guard frame.minY + inset.top - top < size.height else { continue }
                    fragment.draw(
                        at: CGPoint(x: frame.minX + inset.left, y: frame.minY + inset.top - top),
                        in: context.cgContext
                    )
                }
            }
        }
        return image
    }

    /// Cuts as much of `rect` as the image holds, in the image's own points, out on
    /// whole pixels.
    private func crop(_ image: UIImage, to rect: CGRect) -> (UIImage, CGRect)? {
        let scale = image.scale
        guard let source = image.cgImage, !rect.isNull, !rect.isInfinite else { return nil }
        let pixels = rect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            .intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !pixels.isEmpty, let cropped = source.cropping(to: pixels) else { return nil }
        return (
            UIImage(cgImage: cropped, scale: scale, orientation: .up),
            pixels.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        )
    }
}
