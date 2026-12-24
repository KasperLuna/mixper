import Foundation

enum AnnotationTag: String, Codable, CaseIterable, Equatable {
    case low
    case steady
    case build
    case drop
    case `break`
    case other

    var label: String {
        switch self {
        case .low: return "Low"
        case .steady: return "Steady"
        case .build: return "Build"
        case .drop: return "Drop"
        case .break: return "Break"
        case .other: return "Other"
        }
    }
}
