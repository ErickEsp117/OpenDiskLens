import SwiftUI
import OpenDiskLensCore

/// Every mounted volume, and an honest account of the scanned one.
///
/// The figures come from `statfs` on each volume rather than from the scan, so
/// this pane answers "how much room is there" even for a disk that was never
/// walked. The breakdown below it answers the harder question — why the walked
/// bytes do not equal the used bytes — and it is the only place in the UI that
/// names snapshots, purgeable space and unreadable folders out loud.
struct VolumesView: View {
    @Bindable var state: AppState

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(state.availableVolumes) { volume in
                    VolumeCard(
                        volume: volume,
                        isScanned: volume.mountPoint == state.breakdown?.mountPoint,
                        onScan: { state.startScan(path: volume.mountPoint) })
                }

                if let breakdown = state.breakdown {
                    BreakdownCard(breakdown: breakdown, scanRoot: state.scanRoot)
                }
            }
            .padding(12)
        }
    }
}

private struct VolumeCard: View {
    let volume: MountInfo
    let isScanned: Bool
    var onScan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive")
                    .foregroundStyle(.tint)
                Text(volume.displayName).font(.callout.weight(.semibold))
                if !volume.isInternal { tag("external", .blue) }
                if volume.isEjectable { tag("ejectable", .teal) }
                if volume.isReadOnly { tag("read-only", .orange) }
                Spacer()
                Button(isScanned ? "Rescan" : "Scan", action: onScan)
                    .controlSize(.small)
            }

            // `usedBytes` from statfs, never total − free: on APFS the capacity
            // figures describe the whole container, so that subtraction silently
            // reports the container's usage on every volume inside it.
            ProgressView(value: Double(volume.usedBytes),
                         total: Double(max(volume.totalBytes, 1)))
                .progressViewStyle(.linear)

            HStack(spacing: 14) {
                figure("Used", volume.usedBytes)
                figure("Free", volume.freeBytes)
                figure("Capacity", volume.totalBytes)
                Spacer()
                Text("\(volume.fsType) · \(volume.mountPoint)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
    }

    private func figure(_ label: String, _ bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(ByteFormat.string(bytes)).font(.callout.monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(color.opacity(0.18), in: .rect(cornerRadius: 3))
            .foregroundStyle(color)
    }
}

/// Where the scanned volume's used space went, including what we could not
/// measure.
private struct BreakdownCard: View {
    let breakdown: VolumeBreakdown
    let scanRoot: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Where the space went").font(.callout.weight(.semibold))
                Text("Measured on \(breakdown.mountPoint) · scanned \(scanRoot)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            ForEach(breakdown.rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.title).font(.callout)
                        Spacer()
                        // A row whose size is genuinely unknown says so. A
                        // formatted zero would read as "there is nothing here",
                        // which is the opposite of what an unreadable folder means.
                        Text(row.bytes > 0 ? ByteFormat.string(row.bytes) : "unknown")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(row.bytes > 0 ? .primary : .secondary)
                    }
                    if let note = row.note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
    }
}
