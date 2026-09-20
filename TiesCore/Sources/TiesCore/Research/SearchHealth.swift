import Foundation

/// What the last real call to a search engine actually did.
///
/// "Has a key" was never the same question: a key with a trailing space, or one pasted from
/// another service, is non-empty and useless, and every screen showed the engine as ready.
/// This is the answer a single request gives instead, kept so a screen can say what it knows
/// without asking the engine again.
public enum SearchHealth: Codable, Sendable, Equatable {
    /// The engine answered — how many hits it returned, and how long it took.
    case working(results: Int, seconds: Double)
    /// The key was rejected: mistyped, expired, revoked, or for a different service.
    case refused
    /// The key is good; there is simply nothing left to spend.
    case outOfCredit
    /// Nobody answered — a timeout, a DNS failure, a bot wall — with whatever detail there was.
    case unreachable(String)

    public var isWorking: Bool {
        if case .working = self { return true }
        return false
    }

    /// The one line shown beside the key field, in the words the user reads.
    public var summary: String {
        switch self {
        case .working(let results, let seconds):
            return "Working — \(results) results in \(String(format: "%.1f", seconds))s"
        case .refused:
            return "That key was refused."
        case .outOfCredit:
            return "Key accepted, but no credit left."
        case .unreachable(let detail):
            return "Couldn't reach the engine: \(detail)"
        }
    }
}

/// One query against one engine, run at the moment the user can still fix the key — rather
/// than discovered halfway through a scan, or never.
///
/// The query is the constant `"Ada Lovelace"`, never a contact's name: testing a key must not
/// itself be the thing that sends somebody on this Mac to a search engine.
public enum SearchHealthCheck {
    public static let query = "Ada Lovelace"

    public static func run(_ backend: any SearchBackend) async -> SearchHealth {
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let hits = try await backend.search(query)
            return .working(results: hits.count, seconds: seconds(clock.now - start))
        } catch let error as SearchBackendError {
            switch error {
            case .unauthorized:
                return .refused
            case .outOfCredit:
                return .outOfCredit
            case .transport(let message):
                // The backend already phrased this one for a human; repeating it beats
                // printing the case name around it.
                return .unreachable(message)
            case .challenge, .timeout:
                return .unreachable("\(error)")
            }
        } catch {
            return .unreachable("\(error)")
        }
    }

    /// A `Duration` as plain seconds, for the summary line's one decimal place.
    private static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
