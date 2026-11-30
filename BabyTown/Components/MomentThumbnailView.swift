import SwiftUI

/// Async, downsampled thumbnail for the home feed. Loads from `ThumbnailStore` off the main
/// thread so scrolling never decodes on the main thread, and reuses cached results instantly
/// (no placeholder flash on re-appearance). Resets cleanly when `id` changes so reused cells
/// never show a stale photo.
struct MomentThumbnailView: View {

    let id: UUID
    var maxPixel: CGFloat = 700
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?
    @State private var loadedId: UUID?
    /// Bumped when `ThumbnailStore` replaces this id's photo (e.g. the partner's photo
    /// finished downloading); the current image stays on screen until the new one loads.
    @State private var revision = 0
    @State private var loadedRevision = -1

    private struct LoadKey: Equatable {
        let id: UUID
        let revision: Int
    }

    var body: some View {
        Group {
            if let image, loadedId == id {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(BabyTownTheme.accentSoft)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .thumbnailStoreDidChange)) { note in
            if (note.object as? UUID) == id { revision += 1 }
        }
        .task(id: LoadKey(id: id, revision: revision)) {
            if image != nil, loadedId == id, loadedRevision == revision { return }
            let targetRevision = revision

            let targetId = id
            let target = maxPixel
            let loaded: UIImage? = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(
                        returning: ThumbnailStore.shared.downsampledImage(for: targetId, maxPixel: target)
                    )
                }
            }

            guard !Task.isCancelled else { return }
            // A failed reload keeps the photo already shown for this id.
            if loaded == nil, loadedId == targetId { return }
            image = loaded
            loadedId = loaded != nil ? targetId : nil
            loadedRevision = targetRevision
        }
    }
}
