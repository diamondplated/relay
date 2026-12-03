import AVKit
import RelayCore
import SwiftUI
import UniformTypeIdentifiers

/// One attachment in a conversation: a picture, a video, a voice note or a file.
struct MediaPartView: View {
    @Environment(RelayModel.self) private var model
    var part: Media
    var message: Message
    var maxWidth: CGFloat
    var onOpen: (ViewerItem) -> Void
    @State private var data: Data?
    @State private var failed = false

    var body: some View {
        Group {
            if part.isImage || part.isVideo {
                visual
            } else {
                FileChip(part: part, fromMe: message.fromMe) {
                    Task { await saveMedia([part], model: model) }
                } onOpen: {
                    onOpen(ViewerItem(part: part, message: message))
                }
            }
        }
        .task(id: part.mediaID + part.id) {
            guard part.isImage || part.isVideo else { return }
            data = await model.mediaData(part, thumbnail: true)
            failed = data == nil && part.downloadable
        }
    }

    private var visualSize: CGSize {
        let ratio = part.aspectRatio ?? (part.isVideo ? 16.0 / 9.0 : 4.0 / 3.0)
        let side = min(maxWidth, Theme.mediaMaxSide)
        if ratio >= 1 {
            return CGSize(width: side, height: max(side / ratio, 80))
        }
        return CGSize(width: max(side * ratio, 120), height: side)
    }

    private var visual: some View {
        ZStack {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                if failed {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if part.isVideo {
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.45), in: Circle())
            }
            if message.status == .sending {
                Color.black.opacity(0.25)
                ProgressView().controlSize(.small).tint(.white)
            }
        }
        .frame(width: visualSize.width, height: visualSize.height)
        .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.mediaRadius, style: .continuous)
            .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .contentShape(RoundedRectangle(cornerRadius: Theme.mediaRadius, style: .continuous))
        .onTapGesture { onOpen(ViewerItem(part: part, message: message)) }
        .help(part.name.isEmpty ? "Open" : part.name)
    }
}

private struct FileChip: View {
    var part: Media
    var fromMe: Bool
    var onSave: () -> Void
    var onOpen: () -> Void

    var body: some View {
        HStack(spacing: Theme.avatarGap + 2) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .frame(width: 36, height: 36)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(part.name.isEmpty ? kindName : part.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(part.size > 0 ? "\(kindName) · \(RelayFormat.byteCount(part.size))" : kindName)
                    .font(.caption)
                    .opacity(0.7)
            }
            Spacer(minLength: Theme.avatarGap)
            Button(action: onSave) {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .help("Save…")
        }
        .foregroundStyle(fromMe ? .white : .primary)
        .padding(.horizontal, Theme.bubbleHPadding - 2)
        .padding(.vertical, Theme.avatarGap)
        .frame(width: 260)
        .background(fromMe ? AnyShapeStyle(Theme.outgoingRCS) : AnyShapeStyle(Theme.incoming),
                    in: RoundedRectangle(cornerRadius: Theme.bubbleRadius - 4, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: part.isAudio ? onOpen : onSave)
    }

    private var symbol: String {
        if part.isAudio { return "waveform" }
        if part.isContactCard { return "person.crop.rectangle" }
        if part.mime == "application/pdf" { return "doc.richtext" }
        return "doc"
    }

    private var kindName: String {
        if part.isAudio { return "Voice message" }
        if part.isContactCard { return "Contact card" }
        if let type = UTType(mimeType: part.mime), let description = type.localizedDescription { return description }
        return "File"
    }
}

/// Saves attachments where the user picks. Nothing is written anywhere else.
@MainActor
func saveMedia(_ parts: [Media], model: RelayModel) async {
    for part in parts {
        guard let data = await model.mediaData(part) else { continue }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = part.name.isEmpty ? defaultName(for: part) : part.name
        if let type = UTType(mimeType: part.mime) { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { continue }
        try? data.write(to: url, options: [.atomic])
    }
}

private func defaultName(for part: Media) -> String {
    let ext = UTType(mimeType: part.mime)?.preferredFilenameExtension ?? "bin"
    return "Attachment.\(ext)"
}

// MARK: - Viewer

struct ViewerItem: Identifiable {
    var id: String { part.id }
    var part: Media
    var message: Message
}

struct MediaViewer: View {
    @Environment(RelayModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var item: ViewerItem
    @State private var data: Data?
    @State private var playback: MemoryPlayback?
    @State private var askedForFullSize = false

    /// The part as the model has it now: a full-size copy can replace the
    /// thumbnail while the viewer is open.
    private var part: Media {
        model.message(item.message.id, in: item.message.conversationID)?.media.first { $0.id == item.part.id } ?? item.part
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.avatarGap) {
                Text(item.part.name.isEmpty ? (item.part.isVideo ? "Video" : item.part.isAudio ? "Voice message" : "Photo") : item.part.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if let data, item.part.isImage, let image = NSImage(data: data) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([image])
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
                Button {
                    Task { await saveMedia([part], model: model) }
                } label: {
                    Label("Save…", systemImage: "square.and.arrow.down")
                }
                .disabled(data == nil)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.avatarGap + 2)
            Divider()
            ZStack {
                Color.black.opacity(0.92)
                if part.isImage, let data, let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(Theme.gutter)
                } else if let playback {
                    VideoPlayer(player: playback.player)
                } else if data == nil {
                    ProgressView().controlSize(.regular).tint(.white)
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 820, minHeight: 420, idealHeight: 640)
        .task(id: part.mediaID) {
            let part = self.part
            if !part.isFullSize && part.isImage && !askedForFullSize {
                askedForFullSize = true
                model.requestFullSize(part, of: item.message)
            }
            // A thumbnail-only part shows its thumbnail until the full copy comes.
            let loaded = await model.mediaData(part, thumbnail: !part.isFullSize)
            guard !Task.isCancelled else { return }
            if loaded != nil || data == nil { data = loaded }
            if let loaded, part.isVideo || part.isAudio, playback == nil {
                playback = MemoryPlayback(data: loaded, mime: part.mime)
            }
        }
        .onDisappear {
            playback?.player.pause()
            playback = nil
        }
    }
}

/// Plays a video or voice note straight from memory: AVFoundation asks this
/// loader for byte ranges of a made-up URL, so the decrypted media is never
/// written to a file, not even a temporary one.
final class MemoryPlayback: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let player: AVPlayer
    private let data: Data
    private let contentType: String
    private let queue = DispatchQueue(label: "relay.memory-playback")

    init(data: Data, mime: String) {
        self.data = data
        contentType = UTType(mimeType: mime)?.identifier
            ?? (mime.hasPrefix("audio/") ? UTType.mpeg4Audio.identifier : UTType.mpeg4Movie.identifier)
        // The scheme is unknown to AVFoundation, so every read comes to this loader.
        let asset = AVURLAsset(url: URL(string: "relay-memory://media/\(UUID().uuidString)")!)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        super.init()
        // The loader is held weakly; the viewer keeps this object alive.
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        if let range = request.dataRequest {
            let start = Int(range.currentOffset != 0 ? range.currentOffset : range.requestedOffset)
            guard start >= 0, start <= data.count else {
                request.finishLoading(with: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL))
                return true
            }
            let wanted = range.requestsAllDataToEndOfResource ? data.count - start : range.requestedLength
            let end = min(data.count, start + max(0, wanted))
            // A megabyte at a time, so a seek in a long video doesn't copy the rest of it.
            var offset = start
            while offset < end, !request.isCancelled {
                let next = min(end, offset + 1 << 20)
                range.respond(with: data.subdata(in: offset..<next))
                offset = next
            }
        }
        request.finishLoading()
        return true
    }
}

// MARK: - Attaching files

enum AttachmentLoader {
    static let maxBytes = 100 * 1024 * 1024

    /// Reads dropped or pasted items into memory as attachments.
    static func load(_ providers: [NSItemProvider], add: @escaping @MainActor (OutgoingAttachment) -> Void) {
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL, let attachment = attachment(from: url) else { return }
                    Task { @MainActor in add(attachment) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, _ in
                    guard let data, data.count <= maxBytes else { return }
                    Task { @MainActor in add(OutgoingAttachment(name: "Image.png", mime: "image/png", data: data)) }
                }
            }
        }
    }

    static func attachment(from url: URL) -> OutgoingAttachment? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        let type = UTType(filenameExtension: url.pathExtension)
        return OutgoingAttachment(name: url.lastPathComponent,
                                  mime: type?.preferredMIMEType ?? "application/octet-stream",
                                  data: data)
    }
}
