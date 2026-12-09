import Testing
import Foundation
@testable import TiesCore

private func person(_ name: String = "Sara Ahmed") -> Person { let p = name.split(separator: " "); return Person(givenName: String(p[0]), familyName: String(p.dropFirst().joined(separator: " "))) }
private func candidate(_ p: Person, _ score: Double, _ status: Candidate.Status = .pending) -> Candidate { Candidate(personId: p.id, score: score, status: status, primaryURL: "https://x/\(score)") }
private func page(_ c: Candidate, chars: Int) -> SourcePage { SourcePage(candidateId: c.id, url: "https://p", title: nil, snippet: nil, bodyText: String(repeating: "a", count: chars), kind: .page) }
/// A search result: a title and a snippet, no body — exactly what `SearchProbe` stores.
private func serp(_ c: Candidate, chars: Int) -> SourcePage { SourcePage(candidateId: c.id, url: "https://p", title: "Lina Farouk — Acme", snippet: String(repeating: "b", count: chars), bodyText: nil, kind: .serp) }

@Test func oneConfidentCandidateWithModestPagesIsEasy() {
    let p = person("Lina Farouk"); let c = candidate(p, 8, .auto)
    let r = Difficulty.of(person: p, candidates: [c], evidence: [], pages: [page(c, chars: 2_000)])
    #expect(r.difficulty == .easy); #expect(r.reasons.isEmpty)
}
@Test func closeMarginIsHard() {
    let p = person("Lina Farouk"); let a = candidate(p, 3.5), b = candidate(p, 3.0)
    #expect(Difficulty.of(person: p, candidates: [a, b], evidence: [], pages: [page(a, chars: 1_000)]).difficulty == .hard)
}
@Test func nothingConvincingIsHard() {
    let p = person("Lina Farouk"); let c = candidate(p, 2.0)
    #expect(Difficulty.of(person: p, candidates: [c], evidence: [], pages: [page(c, chars: 1_000)]).difficulty == .hard)
}
@Test func conflictOnTheBestCandidateIsHard() {
    let p = person("Lina Farouk"); let c = candidate(p, 7, .auto)
    let e = Evidence(candidateId: c.id, kind: .conflict, weight: -3, detail: "Location differs")
    #expect(Difficulty.of(person: p, candidates: [c], evidence: [e], pages: [page(c, chars: 1_000)]).difficulty == .hard)
}
@Test func volumeAndThinnessAreHard() {
    let p = person("Lina Farouk"); let c = candidate(p, 7, .auto)
    #expect(Difficulty.of(person: p, candidates: [c], evidence: [], pages: (0..<7).map { _ in page(c, chars: 100) }).difficulty == .hard)
    #expect(Difficulty.of(person: p, candidates: [c], evidence: [], pages: [page(c, chars: 30_000)]).difficulty == .hard)
    #expect(Difficulty.of(person: p, candidates: [c], evidence: [], pages: [page(c, chars: 120)]).difficulty == .hard)
}
@Test func commonAndNonLatinNamesAreHard() {
    for name in ["Mohammed Ali", "John Smith", "محمد أحمد"] {
        let p = person(name); let c = candidate(p, 7, .auto)
        #expect(Difficulty.of(person: p, candidates: [c], evidence: [], pages: [page(c, chars: 1_000)]).difficulty == .hard, "\(name)")
    }
}
@Test func anAcceptedCandidateSettlesTheMarginQuestion() {
    let p = person("Lina Farouk"); let a = candidate(p, 3.2, .accepted), b = candidate(p, 3.0, .rejected)
    #expect(Difficulty.of(person: p, candidates: [a, b], evidence: [], pages: [page(a, chars: 1_000)]).difficulty == .easy)
}

// Nobody looked, or everybody was ruled out: neither is a hard extraction. The rules that
// need a candidate simply have nothing to say, and the person still has their address-book
// facts to extract from — sending them to the deep model would be paying for a doubt no one
// ever raised.
@Test func noCandidatesAtAllIsEasy() {
    let p = person("Lina Farouk")
    let r = Difficulty.of(person: p, candidates: [], evidence: [], pages: [])
    #expect(r.difficulty == .easy); #expect(r.reasons.isEmpty)
}
@Test func onlyRejectedCandidatesIsEasy() {
    let p = person("Lina Farouk"); let c = candidate(p, 8, .rejected)
    let r = Difficulty.of(person: p, candidates: [c], evidence: [], pages: [page(c, chars: 1_000)])
    #expect(r.difficulty == .easy); #expect(r.reasons.isEmpty)
}
// A search result carries its text in `title`/`snippet`, and the prompt sends both; measuring
// the body alone called this page empty and bought a deep model for 418 characters.
@Test func aPageWithOnlyASnippetIsNotThin() {
    let p = person("Lina Farouk"); let c = candidate(p, 8, .auto)
    let r = Difficulty.of(person: p, candidates: [c], evidence: [], pages: [serp(c, chars: 400)])
    #expect(r.difficulty == .easy); #expect(r.reasons.isEmpty)
    // Still thin when the snippet really is short — the rule moved, it did not go away.
    #expect(Difficulty.of(person: p, candidates: [c], evidence: [], pages: [serp(c, chars: 40)]).difficulty == .hard)
}
