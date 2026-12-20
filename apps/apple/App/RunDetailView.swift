import AppKit
import SwiftUI

struct RunDetailView: View {
    @Environment(AppModel.self) private var model
    let run: RunRecord
    @State private var hasOutput = false
    @State private var width: CGFloat = 0

    var body: some View {
        let status = run.status()
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(run.command)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(Solar.muted)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if status == .running {
                        Button("Stop", systemImage: "stop.fill") { model.stop(run) }
                            .help("Stop")
                    }
                    Button("Copy Output", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.log(for: run), forType: .string)
                    }
                    .help("Copy Output")
                    .disabled(!hasOutput)
                    Button("Show Log in Finder", systemImage: "folder") { model.revealLog(run) }
                        .help("Show Log in Finder")
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 12)
            Rectangle()
                .fill(Solar.hairline)
                .frame(height: 1)
            LogTextView(url: model.logURL(for: run), documentID: run.id, isLive: run.finishedAt == nil, hasOutput: $hasOutput)
                .overlay {
                    if !hasOutput && !status.isActive {
                        ContentUnavailableView("No Output", systemImage: "text.alignleft", description: Text("This run didn't print anything."))
                    }
                }
        }
        .background(Solar.paper)
        .foregroundStyle(Solar.ink)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                header(status: status)
                    .padding(.leading, 22)
                    .frame(width: max(width - 18, 0))
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private func header(status: RunRecord.Status) -> some View {
        HStack(alignment: .center, spacing: 10) {
            StatusIcon(status: status)
                .font(.title2)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(status.title)
                    .font(.headline)
                    .fontDesign(.rounded)
                    .foregroundStyle(status.textTint)
                    .lineLimit(1)
                Text(([run.jobName, run.startedAt.formatted(date: .abbreviated, time: .standard)] + run.notes(status: status)).joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(Solar.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 1) {
                GridRow {
                    Text(status == .waiting ? "Waiting" : "Duration").foregroundStyle(Solar.muted)
                    Text("Result").foregroundStyle(Solar.muted)
                }
                .font(.caption)
                GridRow {
                    TimelineView(.periodic(from: run.startedAt, by: 1)) { context in
                        Text(run.durationText(status: status, now: context.date))
                    }
                    Text(run.outcome ?? status.title)
                        .foregroundStyle(status.isFailure ? AnyShapeStyle(Solar.stormText) : AnyShapeStyle(Solar.ink))
                }
                .font(.subheadline.monospacedDigit())
            }
        }
    }
}

struct LogTextView: NSViewRepresentable {
    let url: URL
    let documentID: String
    let isLive: Bool
    @Binding var hasOutput: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LogScrollView {
        let scrollView = LogScrollView()
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
        textView.textColor = NSColor(Solar.ink)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(Solar.sunlight).withAlphaComponent(0.3)]
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 12)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = textView
        context.coordinator.scrollView = scrollView
        return scrollView
    }

    func updateNSView(_ scrollView: LogScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onOutputChange = { hasOutput = $0 }
        guard coordinator.documentID != documentID || coordinator.isLive != isLive else { return }
        let isNewDocument = coordinator.documentID != documentID
        coordinator.documentID = documentID
        coordinator.isLive = isLive
        coordinator.monitor = nil
        coordinator.tail = LogTail(url: url)
        coordinator.refresh(scrollToEnd: isNewDocument)
        guard isLive else { return }
        coordinator.monitor = FileMonitor(url: url) { [weak coordinator] in coordinator?.scheduleRefresh() }
    }

    final class Coordinator {
        weak var scrollView: LogScrollView?
        var documentID: String?
        var isLive = false
        var tail: LogTail?
        var monitor: FileMonitor?
        var onOutputChange: (Bool) -> Void = { _ in }
        private var hasOutput: Bool?
        private var isRefreshScheduled = false

        func scheduleRefresh() {
            guard !isRefreshScheduled else { return }
            isRefreshScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.isRefreshScheduled = false
                self?.refresh(scrollToEnd: false)
            }
        }

        func refresh(scrollToEnd: Bool) {
            guard let update = tail?.read(), let scrollView, let textView = scrollView.documentView as? NSTextView, let storage = textView.textStorage else { return }
            let wasAtBottom = scrollView.documentVisibleRect.maxY >= textView.bounds.maxY - 4
            switch update {
            case .replace(let text):
                textView.string = text
            case .append(let text):
                let attributes: [NSAttributedString.Key: Any] = [.font: textView.font as Any, .foregroundColor: textView.textColor as Any]
                storage.append(NSAttributedString(string: text, attributes: attributes))
            }
            if scrollToEnd {
                scrollView.scrollsToEndOnLayout = true
                scrollView.needsLayout = true
            }
            if scrollToEnd || wasAtBottom {
                textView.scrollToEndOfDocument(nil)
            }
            let output = storage.length > 0
            guard output != hasOutput else { return }
            hasOutput = output
            DispatchQueue.main.async { [onOutputChange] in onOutputChange(output) }
        }
    }
}

final class LogScrollView: NSScrollView {
    var scrollsToEndOnLayout = false

    override func layout() {
        super.layout()
        guard scrollsToEndOnLayout, contentSize.width > 0, contentSize.height > 0 else { return }
        scrollsToEndOnLayout = false
        documentView?.scrollToEndOfDocument(nil)
    }
}
