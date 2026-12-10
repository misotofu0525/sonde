import CoreTransferable
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Movies can be gigabytes; hand over the file instead of loading it into memory.
private struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

/// Turns picker and pasteboard items into staged attachments.
@MainActor
enum AttachmentImport {
    static func stage(_ items: [PhotosPickerItem], compress: Bool, into controller: TerminalSessionController) async {
        for (index, item) in items.enumerated() {
            let stamp = "\(Int(Date().timeIntervalSince1970))-\(index + 1)"
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else {
                    controller.showTransientBanner("读取视频失败")
                    continue
                }
                do {
                    try await controller.attachments.stage(
                        contentsOf: movie.url, filename: "video-\(stamp).\(movie.url.pathExtension.lowercased())"
                    )
                } catch {
                    controller.showTransientBanner(error.localizedDescription, duration: .seconds(3))
                }
                try? FileManager.default.removeItem(at: movie.url)
                continue
            }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                controller.showTransientBanner("读取相册图片失败")
                continue
            }
            // Re-encoding would drop the animation.
            if item.supportedContentTypes.contains(.gif) {
                await controller.stage(data: data, filename: "photo-\(stamp).gif")
                continue
            }
            guard let image = UIImage(data: data),
                  let encoded = ImageUploadEncoder.encode(image, compress: compress) else {
                controller.showTransientBanner("读取相册图片失败")
                continue
            }
            await controller.stage(data: encoded.data, filename: "photo-\(stamp).\(encoded.fileExtension)")
        }
    }

    static func stagePasteboard(compress: Bool, into controller: TerminalSessionController) async {
        let board = UIPasteboard.general
        let stamp = Int(Date().timeIntervalSince1970)
        if let data = board.data(forPasteboardType: UTType.pdf.identifier) {
            await controller.stage(data: data, filename: "paste-\(stamp).pdf")
        } else if let image = board.image, let encoded = ImageUploadEncoder.encode(image, compress: compress) {
            await controller.stage(data: encoded.data, filename: "paste-\(stamp).\(encoded.fileExtension)")
        } else if let text = board.string, text.utf8.count > 2000 {
            // Long text reads better to an agent as a file than as a wall in the prompt.
            await controller.stage(data: Data(text.utf8), filename: "paste-\(stamp).txt")
        } else {
            controller.showTransientBanner("剪贴板中没有图片、PDF 或长文本")
        }
    }
}
