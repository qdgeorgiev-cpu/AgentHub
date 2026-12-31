import Foundation
import UIKit

final class ImageAttachmentStore: @unchecked Sendable {
    static let shared = ImageAttachmentStore()

    private let fileManager = FileManager.default

    private init() {}

    private var attachmentsDirectoryURL: URL {
        let dir = JSONFileStore.shared.rootDirectoryURL.appendingPathComponent("Attachments", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func saveImage(_ image: UIImage) -> ImageAttachment? {
        guard let data = ImageCompressor.compressToJPEGData(image) else { return nil }
        let id = UUID()
        let filename = "\(id.uuidString).jpg"
        let url = attachmentsDirectoryURL.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: [.atomic])
            return ImageAttachment(id: id, filename: filename, mimeType: "image/jpeg")
        } catch {
            print("[ImageAttachmentStore] Failed saving attachment: \(error.localizedDescription)")
            return nil
        }
    }

    func loadImage(for attachment: ImageAttachment) -> UIImage? {
        let url = attachmentsDirectoryURL.appendingPathComponent(attachment.filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func loadBase64(for attachment: ImageAttachment) -> String? {
        let url = attachmentsDirectoryURL.appendingPathComponent(attachment.filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return data.base64EncodedString()
    }

    func deleteAttachments(_ attachments: [ImageAttachment]) {
        for item in attachments {
            let url = attachmentsDirectoryURL.appendingPathComponent(item.filename)
            try? fileManager.removeItem(at: url)
        }
    }
}
