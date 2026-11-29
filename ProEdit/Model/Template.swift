import Foundation

/// A starting point for a new video: canvas shape, a look for every clip and a title at the start.
/// It is only used once, when the project is made; after that everything can be edited.
enum VideoTemplate: String, CaseIterable, Identifiable, Hashable {
    case travel, birthday, vlog

    var id: String { rawValue }

    var label: String {
        switch self {
        case .travel: return "Travel"
        case .birthday: return "Birthday"
        case .vlog: return "Vlog"
        }
    }

    var canvas: CanvasRatio {
        switch self {
        case .travel: return .landscape16x9
        case .birthday, .vlog: return .portrait9x16
        }
    }

    var filter: FilterPreset {
        switch self {
        case .travel: return .warm
        case .birthday: return .vivid
        case .vlog: return .original
        }
    }

    var title: String {
        switch self {
        case .travel: return "My trip"
        case .birthday: return "Happy Birthday 🎂"
        case .vlog: return "Day in my life"
        }
    }

    var titleStyle: TextStyleId {
        switch self {
        case .travel: return .shadow
        case .birthday: return .highlight
        case .vlog: return .box
        }
    }

    var summary: String {
        var s = canvas.label
        if filter != .original { s += " · \(filter.label) filter" }
        s += " · title \"\(title)\""
        return s
    }
}

extension Project {
    /// Apply a template to a freshly made project.
    func applyTemplate(_ template: VideoTemplate) -> Project {
        var p = self
        p.canvas = template.canvas
        if template.filter != .original {
            for i in p.clips.indices { p.clips[i].color.preset = template.filter }
        }
        return p.addText(TextItem(text: template.title, startMs: 0, durationMs: 3_000, y: 0.5, size: 0.08, style: template.titleStyle))
    }
}
