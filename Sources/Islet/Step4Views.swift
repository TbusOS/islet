import AppKit
import IsletKit
import SwiftUI

// MARK: - Step 4 UI: attachment strip, fetched files (DESIGN.md §8.3, §8.6, §14.2, §20)

/// Attachment strip above the input: a 48 × 48 thumbnail per attachment (fills as it uploads), name and state on the right;
/// a line below with the count and the one reason that matters
struct AttachmentStrip: View {
    @ObservedObject var model: AppModel
    let address: String

    var body: some View {
        let items = (model.attachments[address] ?? []).compactMap { model.uploads[$0] }
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, a in
                        AttachmentChip(attachment: a, index: i + 1,
                                       onRemove: { model.removeAttachment(a.id) },
                                       onRetry: { model.retryAttachment(a.id) })
                    }
                }
            }
            Text(Self.summary(items))
                .font(Theme.ui(11))
                .foregroundStyle(items.contains { $0.problem != nil } ? Theme.danger : Theme.t3)
                .lineLimit(1)
        }
        .padding(8)
        .background(shape.fill(Theme.lift))
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.ink(0.14), lineWidth: 1))
        .background(DevMarker(id: "attachments-\(address)"))
    }

    static func summary(_ items: [Attachment]) -> String {
        let done = items.filter { $0.remotePath != nil }.count
        let bad = items.filter { $0.problem != nil }
        let waiting = items.contains { $0.state == .waiting }
        var s = L("Attachments %@ · uploaded %@", items.count, done)
        if let b = bad.first { return s + " · " + L("%@: %@", b.name, b.problem ?? "") }
        if waiting { s += L(" · uploads after the session starts, sent with the first message") } else if done < items.count { s += L(" · you can press ↩ now; it sends when uploads finish") }
        if done == items.count { s += L(" · host paths are appended to the message when sent") }
        return s
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    let index: Int
    var onRemove: () -> Void = {}
    var onRetry: () -> Void = {}
    @State private var hover = false

    var body: some View {
        let a = attachment
        HStack(spacing: 8) {
            AttachmentThumb(attachment: a, index: index, onRetry: onRetry)
            VStack(alignment: .leading, spacing: 3) {
                Text(a.name)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.t1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: Theme.s(150), alignment: .leading)
                // The failure line is translated (Chinese in Chinese, so PingFang 12 via .word); the others are uppercase readouts
                Text(stateLine(a))
                    .readout(Self.failed(a) ? .word : .value)
                    .foregroundStyle(a.problem != nil ? Theme.danger : Theme.t3)
                    .lineLimit(1)
            }
        }
        .padding(.trailing, 6)
        .overlay(alignment: .topTrailing) {
            if hover {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: Theme.s(8), weight: .bold))
                        .foregroundStyle(Theme.t1)
                        .frame(width: Theme.s(16), height: Theme.s(16))
                        .background(Circle().fill(Theme.veil(0.8)))
                }
                .buttonStyle(.plain)
                .help(L("Remove this attachment"))
            }
        }
        .onHover { hover = $0 }
        .help(a.remotePath.map { L("Path on host: %@", $0) } ?? a.name)
    }

    private static func failed(_ a: Attachment) -> Bool {
        if case .failed = a.state { return true }
        return false
    }

    private func stateLine(_ a: Attachment) -> String {
        let size = a.size > 0 ? TransferLimits.size(a.size) : ""
        switch a.state {
        case .waiting: return "WAIT · \(size)"
        case .queued: return "QUEUED · \(size)"
        case .uploading: return "↑ \(Int((a.progress * 100).rounded()))% · \(size)"
        case .done: return "READY · \(size)"
        case .failed: return L("FAILED · CLICK ↻ TO RETRY")
        case .tooBig: return "TOO BIG · \(size) > \(TransferLimits.size(TransferLimits.maxBytes))"
        }
    }
}

/// 48 × 48 thumbnail that fills up as the upload goes (DESIGN.md 8.3 drew it as an 8 × 8 pixel board; §25 made it smooth).
/// Images: the not-yet-sent part is dimmed to 45% and the sent part is the full image, revealed from the bottom up
/// with a straight edge. Other files: an ink tile that fills from the bottom the same way.
/// The number in the top left matches [Image 1] / [File 1] in the prompt
struct AttachmentThumb: View {
    let attachment: Attachment
    let index: Int
    var onRetry: () -> Void = {}

    var body: some View {
        let a = attachment
        let done = a.remotePath != nil ? 1.0 : min(max(a.progress, 0), 1)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Canvas { ctx, size in
            let sent = CGRect(x: 0, y: size.height * (1 - done), width: size.width, height: size.height * done)
            if a.isImage, let img = a.thumb, img.size.width > 0, img.size.height > 0 {
                let s = max(size.width / img.size.width, size.height / img.size.height)
                let w = img.size.width * s, h = img.size.height * s
                let r = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
                var dim = ctx
                dim.opacity = 0.45
                dim.draw(Image(nsImage: img), in: r)
                var full = ctx
                full.clip(to: Path(sent))
                full.draw(Image(nsImage: img), in: r)
            } else {
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.ink(0.10)))
                ctx.fill(Path(sent), with: .color(Theme.ink(0.30)))
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(shape)
        .overlay(border(a, shape))
        .overlay(alignment: .topLeading) {
            Text("\(index)")
                .font(Theme.code(9, 600))
                .foregroundStyle(Theme.t1)
                .padding(.horizontal, 3)
                .background(Theme.veil(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .padding(2)
        }
        .overlay {
            if case .failed = a.state {
                Button(action: onRetry) {
                    Text("↻").font(.system(size: Theme.s(18), weight: .semibold)).foregroundStyle(Theme.danger)
                        .frame(width: 48, height: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Retry upload"))
            } else if a.state == .tooBig {
                Image(systemName: "exclamationmark").font(.system(size: Theme.s(16), weight: .bold)).foregroundStyle(Theme.danger)
            }
        }
    }

    @ViewBuilder
    private func border(_ a: Attachment, _ shape: RoundedRectangle) -> some View {
        switch a.state {
        case .waiting, .queued:
            shape.stroke(Theme.ink(0.30), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        case .uploading:
            shape.strokeBorder(Theme.ink(0.20), lineWidth: 1)
        case .done:
            shape.strokeBorder(Theme.ink(0.30), lineWidth: 1)
        case .failed, .tooBig:
            shape.strokeBorder(Theme.danger, lineWidth: 1.5)
        }
    }
}

/// Files fetched from the host: a small list at the top right (newest first); each row can preview, save to this Mac, or drag to Finder
struct FetchedPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 2) {
            Text(L("Fetched from Host"))
                .font(Theme.ui(12, .medium))
                .foregroundStyle(Theme.t3)
                .padding(.horizontal, 10)
                .padding(.top, 6)
            ForEach(model.fetched) { f in
                FetchedRow(model: model, file: f)
            }
        }
        .padding(.bottom, 4)
        .frame(width: Theme.s(340), alignment: .leading)
        .background(shape.fill(Theme.lift))
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.ink(0.14), lineWidth: 1))
        .background(DevMarker(id: "fetched-panel"))
    }
}

struct FetchedRow: View {
    @ObservedObject var model: AppModel
    let file: FetchedFile

    var body: some View {
        let f = file
        HStack(spacing: 8) {
            Image(systemName: icon(f))
                .font(.system(size: Theme.s(12)))
                .foregroundStyle(color(f))
                .frame(width: Theme.s(16))
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.t1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(line(f))
                    .font(Theme.ui(11))
                    .foregroundStyle(color(f))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .help(f.remote)
            Spacer(minLength: 4)
            if case .done = f.state {
                Button(L("Preview")) { model.previewFetched(f.id) }.buttonStyle(PlainTextButtonStyle())
                Button(L("Save to This Mac…")) { model.saveFetched(f.id) }.buttonStyle(SecondaryButtonStyle(minWidth: 64))
            }
            Button { model.dismissFetched(f.id) } label: {
                Image(systemName: "xmark").font(.system(size: Theme.s(9), weight: .bold)).foregroundStyle(Theme.t3).frame(width: Theme.s(18), height: Theme.s(18))
            }
            .buttonStyle(.plain)
            .help(L("Remove from list (the local temp file stays until the app quits)"))
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.s(40))
        .contentShape(Rectangle())
        // Drag to Finder: hand over the URL of the local temp file; Finder makes a copy
        .onDrag {
            if case .done(let url) = f.state, let p = NSItemProvider(contentsOf: url) {
                AppLog.write("拖出：\(f.name) 开始拖（\(url.lastPathComponent)）")
                return p
            }
            return NSItemProvider()
        }
    }

    private func icon(_ f: FetchedFile) -> String {
        switch f.state {
        case .checking, .loading: return "arrow.down.circle"
        case .done: return "doc"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private func color(_ f: FetchedFile) -> Color {
        if case .failed = f.state { return Theme.danger }
        return Theme.t3
    }

    private func line(_ f: FetchedFile) -> String {
        switch f.state {
        case .checking: return L("Looking on the host…")
        case .loading(let n):
            let pct = f.size > 0 ? Int(Double(n) * 100 / Double(f.size)) : 0
            return "↓ \(pct)% · \(TransferLimits.size(n)) / \(TransferLimits.size(f.size))"
        case .done: return L("%@ · preview, save to this Mac, or drag to Finder", TransferLimits.size(f.size))
        case .failed(let m): return m
        }
    }
}
