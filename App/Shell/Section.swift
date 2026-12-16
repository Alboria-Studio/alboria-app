/// The places in the app's sidebar.
enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case library
    case social
    case account

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Library"
        case .social: "Social"
        case .account: "Account"
        }
    }

    var systemImage: String {
        switch self {
        case .library: "square.grid.2x2"
        case .social: "person.2"
        case .account: "person.crop.circle"
        }
    }
}
