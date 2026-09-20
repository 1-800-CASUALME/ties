import Testing
import Foundation
@testable import TiesCore

/// One line of `Fixtures/routing-bench.json`: a person shaped to trip (or not trip) one of the
/// router's rules, and where the router is expected to send them.
private struct BenchCase: Decodable {
    struct CandidateShape: Decodable { var score: Double; var status: String }
    struct PageShape: Decodable { var chars: Int }
    var name: String
    var expected: String
    var candidates: [CandidateShape]
    var pages: [PageShape]
    var conflict: Bool
}

/// The routing bench: every fixture case must land where the fixture says, and the run prints
/// one table line per case plus how much prompt text the fast model would carry. `make
/// bench-routing` greps the `bench:` lines out of the test output.
@Test func routingBenchAgreesWithEveryFixtureCase() throws {
    let cases = try JSONDecoder().decode([BenchCase].self, from: fixture("routing-bench", "json"))
    #expect(cases.count >= 12)

    var fastCount = 0, deepCount = 0, fastChars = 0, totalChars = 0
    print("bench: \(pad("name", 16)) \(pad("expected", 8)) \(pad("routed", 8)) \(pad("chars", 8)) reasons")
    for entry in cases {
        let parts = entry.name.split(separator: " ")
        let person = Person(givenName: String(parts.first ?? ""), familyName: parts.dropFirst().joined(separator: " "))
        let candidates = entry.candidates.map { shape in
            Candidate(personId: person.id, score: shape.score, status: Candidate.Status(rawValue: shape.status) ?? .pending, primaryURL: "https://x/\(shape.score)")
        }
        // The router's own idea of "best", not a second one: the conflict evidence has to hang
        // on the candidate `Difficulty` actually reads, or the bench proves nothing.
        let best = Difficulty.bestCandidate(in: candidates)
        let pages = entry.pages.map { shape in
            SourcePage(candidateId: best?.id ?? "", url: "https://p", bodyText: String(repeating: "a", count: shape.chars), kind: .page)
        }
        let evidence = entry.conflict && best != nil
            ? [Evidence(candidateId: best?.id ?? "", kind: .conflict, weight: -3, detail: "Location differs")]
            : []

        let report = Difficulty.of(person: person, candidates: candidates, evidence: evidence, pages: pages)
        let routed = report.difficulty == .hard ? "deep" : "fast"
        let chars = entry.pages.reduce(0) { $0 + $1.chars }
        totalChars += chars
        if report.difficulty == .hard { deepCount += 1 } else { fastCount += 1; fastChars += chars }

        #expect(report.difficulty.rawValue == entry.expected, "\(entry.name): \(report.reasons)")
        print("bench: \(pad(entry.name, 16)) \(pad(entry.expected, 8)) \(pad(routed, 8)) \(pad(String(chars), 8)) \(report.reasons.joined(separator: "; "))")
    }
    let share = totalChars == 0 ? 0 : Int((Double(fastChars) / Double(totalChars) * 100).rounded())
    print("bench: routed: \(fastCount) fast / \(deepCount) deep; prompt characters fast-share: \(share)%")
}

private func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}
