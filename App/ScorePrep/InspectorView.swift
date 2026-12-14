import ScorePrepCore
import ScorePrepPlatform
import SwiftUI

/// Details of the selected page(s) and their straightening settings.
struct InspectorView: View {
    let project: ProjectFile
    let selection: Set<UUID>
    let session: PacketSession
    /// The preview of the selected page, if it's loaded.
    let preview: PagePreview?
    var onSetMode: (Set<UUID>, StraightenMode) -> Void

    var body: some View {
        let selected = project.pages.enumerated().filter { selection.contains($0.element.id) }
        Form {
            if selected.count == 1, let (index, entry) = selected.first {
                pageSection(number: index + 1, entry: entry)
                straighteningSection(entry: entry, state: session.pageStates[entry.id])
            } else if selected.count > 1 {
                Section("\(selected.count) Pages Selected") {
                    modePicker(Set(selected.map(\.element.id)), modes: Set(selected.map(\.element.mode)))
                }
            } else {
                Text("Select a page to see its details.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func pageSection(number: Int, entry: PacketPageEntry) -> some View {
        let state = session.pageStates[entry.id]
        return Section("Page \(number)") {
            LabeledContent("Scan", value: project.source(entry.sourceID)?.name ?? "Missing")
            LabeledContent("Scan page", value: "\(entry.page)")
            if let image = state?.image {
                LabeledContent("Image", value: "\(image.width) × \(image.height) px")
                LabeledContent("Resolution", value: "\(Int(image.dpi.rounded())) dpi")
                LabeledContent("Format", value: image.formatDescription)
            }
        }
    }

    @ViewBuilder
    private func straighteningSection(entry: PacketPageEntry, state: PageState?) -> some View {
        Section("Straightening") {
            modePicker([entry.id], modes: [entry.mode])
            LabeledContent("Result", value: (state?.status ?? .waiting).title)
            if let reason = state?.reason {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let report = state?.report, report.action != .unchanged {
                LabeledContent("Tilt", value: String(format: "%+.2f°", report.tiltDegrees))
                if report.action == .straightened {
                    LabeledContent("Largest warp", value: String(format: "%.1f px", report.maxWarpPixels))
                }
                LabeledContent("Staves", value: "\(report.staffCount)")
            }
        }
        if let before = state?.before, before.staffCount > 0 {
            Section {
                measurementRow("Before", before)
                if let after = preview?.afterMeasurement {
                    measurementRow("After", after)
                }
            } header: {
                Text("Worst Staff Angle and Bend")
            } footer: {
                Text("Target after straightening: under 0.1° and 1 px.")
            }
        }
    }

    private func measurementRow(_ label: String, _ m: PageMeasurement) -> some View {
        LabeledContent(label, value: String(format: "%.3f°, %.2f px", m.maxStaffAngleDegrees, m.maxVerticalExcursionPixels))
    }

    private func modePicker(_ ids: Set<UUID>, modes: Set<StraightenMode>) -> some View {
        Picker("Mode", selection: Binding(
            get: { modes.count == 1 ? modes.first : nil },
            set: { if let mode = $0 { onSetMode(ids, mode) } }
        )) {
            if modes.count > 1 {
                Text("Mixed").tag(StraightenMode?.none)
            }
            ForEach(StraightenMode.allCases, id: \.self) { mode in
                Text(mode.title).tag(Optional(mode))
            }
        }
    }
}

extension PageImageInfo {
    var formatDescription: String {
        let kind = bitsPerComponent == 1 ? "Black and white (1-bit)" : components == 3 ? "Colour" : "Greyscale"
        return "\(kind), \(encoding == .jpeg ? "JPEG" : "lossless")"
    }
}
