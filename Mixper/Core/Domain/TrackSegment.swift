import Foundation

struct TrackSegment: Identifiable, Equatable {
    let id: UUID
    var trackID: UUID
    var startSeconds: Double
    var endSeconds: Double
    var name: String
    var tag: AnnotationTag
}
