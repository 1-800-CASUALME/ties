import SwiftUI
import TiesCore

/// What the research found out about someone, as small capsules: the companies they have worked
/// at, and what they can help with. The sibling of `KnownAsChips`, which does the same for the
/// names this Mac already knew them by.
///
/// Companies come first — they are the shorter, more concrete claim — and `canHelpWith` follows,
/// tinted, because it is the field that answers "who do I know that can help with X" and the
/// reason a card is worth looking at at all (§2). A company the fact check couldn't find in the
/// pages it cites keeps the dotted underline the detail view gives it (§7.6): a card has less
/// room to explain itself than a detail view, which is a reason to mark an unsupported claim,
/// not an excuse to drop the mark.
struct SkillChips: View {
    let facts: ProfileFacts
    /// How many chips fit where this is being drawn. A grid card has room for about four; the
    /// feed's full-width card shows everything the profile has.
    var limit = 6

    var body: some View {
        let chips = chips
        if !chips.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(chips) { chip in
                    capsule(chip)
                }
            }
        }
    }

    private func capsule(_ chip: Chip) -> some View {
        HStack(spacing: 4) {
            Image(systemName: chip.symbol)
            Text(chip.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .underline(!chip.supported, pattern: .dot)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(chip.tinted ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(0.6))))
        .help(chip.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chip.help)
    }

    private var chips: [Chip] {
        var chips: [Chip] = []
        for (index, company) in facts.companies.enumerated() {
            let unsupported = company.supported == false
            chips.append(Chip(
                id: "company-\(index)",
                text: company.text,
                symbol: "building.2",
                tinted: false,
                supported: !unsupported,
                help: unsupported ? "\(company.text) — not found in the sources" : "Worked at \(company.text)"
            ))
        }
        for (index, topic) in facts.canHelpWith.enumerated() {
            // `canHelpWith` is a plain list of topics rather than facts with citations, so there
            // is nothing for the fact check to have failed to find: these are never underlined.
            chips.append(Chip(
                id: "skill-\(index)",
                text: topic,
                symbol: "sparkle",
                tinted: true,
                supported: true,
                help: "Can help with \(topic)"
            ))
        }
        return Array(chips.prefix(limit))
    }

    /// Identified by where it came from rather than by what it says: a person can have worked
    /// twice at the same company under two spellings, which as a `\.self` id would make SwiftUI
    /// drop one of them.
    private struct Chip: Identifiable, Hashable {
        var id: String
        var text: String
        var symbol: String
        var tinted: Bool
        var supported: Bool
        var help: String
    }
}

/// `www.linkedin.com` → `LinkedIn`: the second-level label, capitalized, with the handful of
/// brands whose own spelling isn't a plain capitalization written out.
///
/// It lives next to the chips because both places that name a site are card-shaped — the detail
/// view's "Sources:" line and the cards' own — and one of them having its own idea of what
/// `github.com` is called would be a difference the user has no way to explain.
enum SiteName {
    static func of(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host.capitalized }
        let name = labels[labels.count - 2]
        switch name {
        case "linkedin": return "LinkedIn"
        case "github": return "GitHub"
        case "youtube": return "YouTube"
        default: return name.capitalized
        }
    }
}
