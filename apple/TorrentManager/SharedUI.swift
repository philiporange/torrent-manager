/**
 Shared formatting helpers and small reusable UI pieces.

 Formatters wrap Foundation's ByteCountFormatter so sizes and speeds read
 natively on every locale. Also home to the stat block used by the dashboard
 header and the transient toast overlay used across screens.
 */

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Formatting

func formatBytes(_ bytes: Int?) -> String {
    guard let bytes, bytes > 0 else { return "0 B" }
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

func formatSpeed(_ bytesPerSecond: Int?) -> String {
    guard let bytesPerSecond, bytesPerSecond > 0 else { return "—" }
    return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
}

func formatDuration(_ seconds: Double?) -> String {
    guard let seconds, seconds > 0 else { return "0m" }
    if seconds < 3600 { return "\(Int(seconds / 60))m" }
    if seconds < 86400 { return String(format: "%.1fh", seconds / 3600) }
    return String(format: "%.1fd", seconds / 86400)
}

/// Elapsed-time stamp for players and chapter lists: 4:31, or 1:22:05 past an hour.
func formatTimestamp(_ seconds: Double?) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
    let total = Int(seconds)
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, secs)
        : String(format: "%d:%02d", minutes, secs)
}

func formatDateISO(_ iso: String?) -> String? {
    guard let iso else { return nil }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate, .withColonSeparatorInTime]
    let date = parser.date(from: iso)
        ?? ISO8601DateFormatter().date(from: iso)  // fractional seconds variant
    guard let date else { return nil }
    return date.formatted(date: .abbreviated, time: .omitted)
}

func copyToPasteboard(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

let torrentFileType: UTType = UTType(filenameExtension: "torrent") ?? .data

// MARK: - Stat Block

/// One metric in the dashboard header: caption above, value below.
struct StatBlock: View {
    let caption: String
    let value: String
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Status Label

/// Colored status text used on torrent rows and detail headers.
struct StatusLabel: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Toast

struct Toast: Equatable {
    let message: String
    let isError: Bool
}

/// Transient toast overlay pinned just above the bottom edge.
struct ToastModifier: ViewModifier {
    @Binding var toast: Toast?

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast {
                Text(toast.message)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(toast.isError ? AnyShapeStyle(Color.red.opacity(0.9)) : AnyShapeStyle(.ultraThinMaterial))
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(2.4))
                        withAnimation(.easeInOut(duration: 0.25)) {
                            self.toast = nil
                        }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: toast)
    }
}

extension View {
    func toast(_ toast: Binding<Toast?>) -> some View {
        modifier(ToastModifier(toast: toast))
    }

    /// Collapse the search field into a toolbar button that expands on tap.
    /// iOS 26 only; the Mac keeps its always-visible toolbar search field.
    @ViewBuilder
    func minimizedSearch() -> some View {
        #if os(iOS)
        searchToolbarBehavior(.minimize)
        #else
        self
        #endif
    }

    /// Inline navigation title on iOS; a no-op on macOS where the mode doesn't exist.
    @ViewBuilder
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Immersive playback presentation: full screen on iOS, a sheet on macOS.
    func playbackCover<Item: Identifiable, Content: View>(item: Binding<Item?>,
                                                          @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }
}
