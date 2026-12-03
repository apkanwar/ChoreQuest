import UIKit

extension UIImage {
    /// JPEG data for uploading a chore photo: scaled so the longest side is at most
    /// `maxDimension` pixels, then compressed. A modern camera photo (12–48 MP, 3–8 MB)
    /// becomes roughly 200–400 KB, which uploads and downloads much faster and is still
    /// clear enough to check a chore.
    func preparedForUpload(maxDimension: CGFloat = 1600, quality: CGFloat = 0.7) -> Data? {
        let pixelWidth = size.width * scale
        let pixelHeight = size.height * scale
        let longestSide = max(pixelWidth, pixelHeight)
        guard longestSide > 0 else { return nil }

        let ratio = min(1, maxDimension / longestSide)
        let targetSize = CGSize(
            width: (pixelWidth * ratio).rounded(),
            height: (pixelHeight * ratio).rounded()
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1       // targetSize is already in pixels
        format.opaque = true   // JPEG has no alpha; avoids a slower transparent render
        // Drawing also applies the photo's orientation, so the result is always upright.
        let resized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}
