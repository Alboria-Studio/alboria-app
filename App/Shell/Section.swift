/// The places in the app's sidebar.
enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case library
    case social

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Library"
        case .social: "Social"
        }
    }

    var systemImage: String {
        switch self {
        case .library: "square.grid.2x2"
        case .social: "person.2"
        }
    }
}
