import SwiftUI

// Match the paper and the two typefaces used on the printed edition.
enum Studio {
    static let paper = Color(red: 0.962, green: 0.95, blue: 0.927)
    static let ink = Color(red: 0.105, green: 0.098, blue: 0.09)
    static let quiet = Color(red: 0.36, green: 0.35, blue: 0.32)
    static let mark = Color(red: 0.68, green: 0.21, blue: 0.12)
    static let proof = Color(red: 0.135, green: 0.131, blue: 0.125)
    static let selected = Color(red: 1, green: 0.70, blue: 0.53)

    static func headline(_ size: CGFloat) -> Font { .custom("Didot", size: size) }
    static var label: Font { .custom("HelveticaNeue-Medium", size: 11) }
}

struct SectionLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased()).font(Studio.label).tracking(1.55).foregroundStyle(Studio.quiet)
    }
}

/// The contact sheet uses only the eight credited JPEGs bundled with the app.
/// Switching plates never opens a user folder or starts an edit.
struct SamplePlate: View {
    let directory: URL
    let run: () -> Void
    @State private var plate = 0

    struct Photograph {
        let filename: String
        let caption: String
        let credit: String

        init(_ name: String, _ caption: String, _ credit: String = "NASA") {
            filename = name + ".jpg"
            self.caption = caption
            self.credit = credit
        }
    }

    static let collection: [Photograph] = [
        Photograph("iss039e012272", "Turquoise banks", "NASA / Steve Swanson"),
        Photograph("iss036e032513", "Clouds over blue water", "NASA / Karen Nyberg"),
        Photograph("iss007e08259", "Dust across the coast"),
        Photograph("iss039e012534", "Snow behind clouds", "NASA / Steve Swanson"),
        Photograph("iss037e026714", "Mountains at dusk", "NASA / Karen Nyberg"),
        Photograph("iss039e009160", "Lights under an aurora", "NASA / Rick Mastracchio"),
        Photograph("iss023e057948", "Layers at the horizon"),
        Photograph("iss022e005258", "Repeating sand ridges", "NASA / Jeffrey Williams")
    ]

    private var current: Photograph { Self.collection[plate] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel("Sample shoot")
                Spacer()
                Text(String(format: "%02d  /  %02d", plate + 1, Self.collection.count))
                    .font(Studio.label).monospacedDigit().foregroundStyle(Studio.quiet)
            }
            Color.clear.aspectRatio(1.5, contentMode: .fit)
                .overlay { PlateImage(file: directory.appendingPathComponent(current.filename)) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(current.caption + ", " + current.credit)
            HStack(alignment: .firstTextBaseline) {
                Text(current.caption).font(.callout.weight(.medium))
                Spacer()
                Text(current.credit).font(.callout).foregroundStyle(Studio.quiet)
            }
            HStack(spacing: 7) {
                ForEach(Self.collection.indices, id: \.self) { index in
                    let item = Self.collection[index]
                    Button { plate = index } label: {
                        VStack(spacing: 4) {
                            Color.clear.aspectRatio(1.35, contentMode: .fit)
                                .overlay { PlateImage(file: directory.appendingPathComponent(item.filename), small: true) }
                                .clipped()
                            Rectangle().fill(index == plate ? Studio.mark : .clear).frame(height: 2)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(item.caption)
                    .accessibilityLabel("Photograph \(index + 1), \(item.caption)")
                    .accessibilityAddTraits(index == plate ? .isSelected : [])
                }
            }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Earth from orbit").font(Studio.headline(27))
                    Text("Five picks from eight NASA photographs.").font(.callout).foregroundStyle(Studio.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Try a sample shoot", action: run).controlSize(.large)
                    .help("Make a local sample magazine, carousel and Stories. No camera required.")
            }
        }
    }
}

private struct PlateImage: View {
    let file: URL
    var small = false
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Studio.ink.opacity(0.065)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable().aspectRatio(contentMode: small ? .fill : .fit)
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark").accessibilityLabel("Sample unavailable")
            }
        }
        .task(id: file) {
            image = nil
            failed = false
            let url = file, size = small ? 180 : 1280
            let preview = await Task.detached(priority: .userInitiated) {
                try? PrintStyle.thumbnail(url, pixels: size)
            }.value
            guard !Task.isCancelled else { return }
            image = preview
            failed = preview == nil
        }
    }
}

/// Keep the action visible even in an inactive window or on a neutral system accent.
struct EditionAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Studio.paper)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(configuration.isPressed ? Studio.ink : Studio.mark, in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? 1 : 0.55)
    }
}

/// Keep each pair aligned and make the current USB and processing choices unambiguous.
struct StudioChoice: View {
    let label: String
    let first: String
    let second: String
    let secondSelected: Bool
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: 14) {
            SectionLabel(label).frame(width: 60, alignment: .leading)
            HStack(spacing: 0) {
                item(first, false)
                item(second, true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Studio.ink.opacity(0.25)).allowsHitTesting(false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func item(_ title: String, _ option: Bool) -> some View {
        let selected = secondSelected == option
        return Button { choose(option) } label: {
            Text(title).font(.body.weight(.medium))
                .foregroundStyle(selected ? Studio.paper : Studio.ink)
                .frame(maxWidth: .infinity, minHeight: 33)
                .background(selected ? Studio.ink : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Resolve each action from the live sequence. Hiding names shuffles the frames,
/// and a key repeat or an open menu can outlive the index used to draw a button.
enum ContactSheet {
    static func adjacent(to focus: URL?, in frames: [Frame], by step: Int) -> URL? {
        guard let focus, step == -1 || step == 1, let index = frames.firstIndex(where: { $0.url == focus }),
              frames.indices.contains(index + step) else { return focus }
        return frames[index + step].url
    }

    static func toggle(_ url: URL, in picks: inout [URL]) {
        if let i = picks.firstIndex(of: url) { picks.remove(at: i) } else { picks.append(url) }
    }

    static func move(_ url: URL, in picks: inout [URL], by step: Int) {
        guard step == -1 || step == 1, let index = picks.firstIndex(of: url),
              picks.indices.contains(index + step) else { return }
        picks.swapAt(index, index + step)
    }
}
