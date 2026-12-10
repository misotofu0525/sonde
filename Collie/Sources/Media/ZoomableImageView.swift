import Foundation
import SwiftUI
import UIKit

enum ImageUploadEncoder {
    static func encode(_ image: UIImage, compress: Bool, maxDimension: CGFloat = 1600) -> (data: Data, fileExtension: String)? {
        let prepared: UIImage
        if compress {
            prepared = resizedIfNeeded(image, maxDimension: maxDimension)
            if let jpeg = prepared.jpegData(compressionQuality: 0.82) {
                return (jpeg, "jpg")
            }
        }
        if let png = image.pngData() {
            return (png, "png")
        }
        if let jpeg = image.jpegData(compressionQuality: 0.9) {
            return (jpeg, "jpg")
        }
        return nil
    }

    private static func resizedIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

/// Native `UIScrollView`-backed aspect-fit image viewer:
/// always opens fitted cleanly to the viewport (`1.0x`), supports smooth pinch-to-zoom up to `6.0x`,
/// inertia panning when zoomed in, proper re-centering when zoomed out, and double-tap zoom toggle.
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ZoomContainerScrollView {
        let scrollView = ZoomContainerScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.setImage(image)
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        return scrollView
    }

    func updateUIView(_ uiView: ZoomContainerScrollView, context: Context) {
        if uiView.imageView.image !== image {
            uiView.setImage(image)
        }
    }

    final class ZoomContainerScrollView: UIScrollView {
        let imageView = UIImageView()
        private var lastLayoutSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            imageView.contentMode = .scaleAspectFit
            addSubview(imageView)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func setImage(_ image: UIImage) {
            imageView.image = image
            lastLayoutSize = .zero
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.height > 0 else { return }
            if lastLayoutSize != bounds.size {
                lastLayoutSize = bounds.size
                fitImageToBounds()
            } else {
                centerImage()
            }
        }

        func fitImageToBounds() {
            guard let img = imageView.image, img.size.width > 0, img.size.height > 0 else { return }
            zoomScale = 1.0
            let scale = min(bounds.width / img.size.width, bounds.height / img.size.height)
            let fittedSize = CGSize(width: img.size.width * scale, height: img.size.height * scale)
            imageView.frame = CGRect(origin: .zero, size: fittedSize)
            contentSize = fittedSize
            centerImage()
        }

        func centerImage() {
            let offsetX = max((bounds.width - contentSize.width) * 0.5, 0)
            let offsetY = max((bounds.height - contentSize.height) * 0.5, 0)
            imageView.center = CGPoint(
                x: contentSize.width * 0.5 + offsetX,
                y: contentSize.height * 0.5 + offsetY
            )
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: ZoomContainerScrollView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            self.scrollView?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            self.scrollView?.centerImage()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let targetScale: CGFloat = 2.6
                let point = recognizer.location(in: scrollView.imageView)
                let width = scrollView.bounds.width / targetScale
                let height = scrollView.bounds.height / targetScale
                let rect = CGRect(x: point.x - width * 0.5, y: point.y - height * 0.5, width: width, height: height)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}
