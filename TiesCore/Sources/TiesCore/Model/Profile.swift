import Foundation

public struct Profile: Codable, Hashable, Sendable {
    public var personId: String
    public var facts: ProfileFacts
    public var confidence: Double
    public var providerId: String
    public var model: String?
    public var extractedAt: Date
    public var embedding: [Float]?
    /// Which embedder produced `embedding` — see `Embedder.id`. `nil` on every profile written
    /// before 0.3, and on any profile with no vector at all; either way the reader has to treat
    /// the vector as unreadable rather than compare it against its own space.
    public var embedderId: String?

    public init(
        personId: String,
        facts: ProfileFacts,
        confidence: Double,
        providerId: String,
        model: String? = nil,
        extractedAt: Date = .now,
        embedding: [Float]? = nil,
        embedderId: String? = nil
    ) {
        self.personId = personId
        self.facts = facts
        self.confidence = confidence
        self.providerId = providerId
        self.model = model
        self.extractedAt = extractedAt
        self.embedding = embedding
        self.embedderId = embedderId
    }
}
