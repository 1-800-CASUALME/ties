import SwiftUI
import TiesCore

/// One person, at the size the screen has room for: a list row, a card in the gallery, or a card
/// that fills the feed. The same fields throughout — what changes is how much of each one fits.
///
/// Nothing here reads the database. Every row it draws was already fetched by the window that
/// owns the list, because a grid of a hundred cards each fetching its own profile, candidate and
/// channels would make three hundred queries to draw one screen (§7).
struct PersonCard: View {
    /// How much room this card has been given.
    enum Size {
        /// A line: avatar, name, what they do, when you last talked. For a caller that draws its
        /// own list — the triage deck — rather than the main window's, which is `ContactListView`
        /// and keeps the alphabetical sections that go with a thousand names.
        case row
        /// A tile in the gallery: the whole profile at a glance, actions on hover.
        case card
        /// A screenful in the feed: the summary in full, every chip, the sources as rows.
        case full
    }

    /// The radius the gallery draws its selection ring at, so the ring and the card agree.
    static let cornerRadius: CGFloat = 14

    let person: Person
    let profile: Profile?
    let best: Candidate?
    let channels: [Channel]
    let signals: LocalSignals?
    let size: Size
    /// Whether this profile was written in the last day. It earns the one animation in the app
    /// that exists to be noticed, because it marks the moment the app did its work (§6).
    let justExtracted: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    init(
        person: Person,
        profile: Profile?,
        best: Candidate?,
        channels: [Channel],
        signals: LocalSignals?,
        size: Size,
        justExtracted: Bool = false
    ) {
        self.person = person
        self.profile = profile
        self.best = best
        self.channels = channels
        self.signals = signals
        self.size = size
        self.justExtracted = justExtracted
    }

    var body: some View {
        switch size {
        case .row: row
        case .card: card
        case .full: full
        }
    }

    // MARK: - Row

    private var row: some View {
        HStack(spacing: 10) {
            AvatarView(data: person.thumbnail, name: person.displayName, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(person.displayName)
                    .font(.body)
                if !headline.isEmpty {
                    Text(headline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            RelativeStamp(date: signals?.lastContact)
        }
        .frame(height: 44)
    }

    // MARK: - Card

    private var card: some View {
        // Worked out once for the pass rather than by each of the three things that ask about
        // it: naming the sources means parsing every URL the facts cite, and a grid asks a
        // hundred cards at a time.
        let sources = sourceNames
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(data: person.thumbnail, name: person.displayName, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(person.displayName)
                            .font(.headline)
                            .lineLimit(1)
                        sparkle
                    }
                    if !headline.isEmpty {
                        Text(headline)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    confidence
                }
                Spacer(minLength: 0)
            }

            fadedSummary(lines: 2)

            if let facts = profile?.facts {
                SkillChips(facts: facts, limit: 4)
            }

            Spacer(minLength: 0)

            if !sources.isEmpty {
                Text(Self.sourceLine(sources))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Read from \(sources.joined(separator: ", "))")
            }

            // Laid out whether or not the pointer is here, and only faded: a card that grew a
            // row of buttons under the pointer would shove the grid around as you moved across
            // it.
            CardActions(person: person, channels: channels)
                .controlSize(.small)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .padding(14)
        // A fixed height, so a grid row isn't as tall as its wordiest card and every other card
        // in it floats in whitespace. Everything on a card is already bounded — two lines of
        // summary, four chips, one line of sources — so nothing is lost to it.
        .frame(maxWidth: .infinity, minHeight: 300, maxHeight: 300, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Self.cornerRadius))
        .shadow(color: .black.opacity(hovering ? 0.18 : 0.06), radius: hovering ? 8 : 2, y: hovering ? 3 : 1)
        // Two points, 120ms — and nothing at all with Reduce Motion on, where the buttons still
        // appear but the card stays where it is (§6).
        .offset(y: hovering && !reduceMotion ? -2 : 0)
        .animation(hoverMotion, value: hovering)
        .animation(hoverMotion, value: justExtracted)
        .onHover { hovering = $0 }
    }

    // MARK: - Full

    private var full: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                AvatarView(data: person.thumbnail, name: person.displayName, size: 96)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(person.displayName)
                            .font(.title.bold())
                            .textSelection(.enabled)
                        sparkle
                    }
                    if !headline.isEmpty {
                        Text(headline)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    KnownAsChips(signals: signals)
                    if let signals, signals.lastContact != nil || signals.interactions > 0 {
                        RelationshipRow(signals: signals)
                    }
                    confidence
                }
                Spacer(minLength: 0)
            }

            if let summary = profile?.facts.summary, !summary.isEmpty {
                Text(summary)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let facts = profile?.facts {
                SkillChips(facts: facts, limit: 24)
            }

            sourceRows

            CardActions(person: person, channels: channels)
                .controlSize(.large)

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Self.cornerRadius))
        .animation(hoverMotion, value: justExtracted)
    }

    // MARK: - Pieces

    /// Occupation and company on one line, using whichever of them this person actually has —
    /// the same line the detail view's header shows, so a card and the screen it opens agree.
    private var headline: String {
        let occupation = profile?.facts.occupation ?? person.jobTitle
        let company = profile?.facts.companies.first?.text ?? person.organization
        return [occupation, company]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Only when the research wasn't sure. "High" on every face in a grid of a hundred stops
    /// carrying information; "Unsure" on four of them is the whole point of the pill (§2).
    @ViewBuilder
    private var confidence: some View {
        if let best, best.status == .pending {
            ConfidencePill(score: best.score, status: best.status)
        }
    }

    @ViewBuilder
    private var sparkle: some View {
        if justExtracted {
            Image(systemName: "sparkle")
                .foregroundStyle(.tint)
                .transition(.opacity)
                .help("Researched in the last day")
                .accessibilityLabel("Researched in the last day")
        }
    }

    /// The summary cut off with a fade rather than an ellipsis (§2): the text is clipped to the
    /// lines the card has room for and then masked out at the bottom, so a sentence that runs on
    /// looks like it continues instead of ending in a dot-dot-dot.
    @ViewBuilder
    private func fadedSummary(lines: Int) -> some View {
        if let summary = profile?.facts.summary, !summary.isEmpty {
            Text(summary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: CGFloat(lines) * 17, alignment: .top)
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.6),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .accessibilityLabel(summary)
        }
    }

    /// The sources as real rows, which is what a card with a screenful of room can afford (§4).
    /// Capped, because a well-researched person can cite a dozen pages and the feed is meant to
    /// be scrolled rather than read to the end.
    @ViewBuilder
    private var sourceRows: some View {
        let urls = sourceURLs.prefix(5)
        if !urls.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(urls, id: \.absoluteString) { url in
                    HStack(spacing: 8) {
                        Image(systemName: "safari")
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                        Link(SiteName.of(url.host() ?? url.absoluteString), destination: url)
                        Text(url.host().map { $0 + url.path() } ?? url.absoluteString)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .font(.callout)
                }
            }
        }
    }

    /// Up to three site names and a count for the rest, which is as much as a card's width takes.
    private static func sourceLine(_ names: [String]) -> String {
        let shown = names.prefix(3)
        let rest = names.count - shown.count
        let line = shown.joined(separator: ", ")
        return rest > 0 ? "\(line) +\(rest)" : line
    }

    private var sourceNames: [String] {
        var seen: [String] = []
        for url in sourceURLs {
            guard let host = url.host() else { continue }
            let name = SiteName.of(host)
            if !name.isEmpty, !seen.contains(name) { seen.append(name) }
        }
        return seen
    }

    /// The pages behind this profile. The detail view asks the store for them; a card can't —
    /// a grid of a hundred would be a hundred more reads — so it names the pages the facts
    /// themselves cite, plus the page the match was made on, which is the same set the detail
    /// view's list is built from.
    private var sourceURLs: [URL] {
        var strings: [String] = []
        if let best { strings.append(best.primaryURL) }
        if let facts = profile?.facts {
            strings += (facts.companies + facts.achievements + facts.certificates + facts.experience)
                .flatMap(\.sources)
        }

        var seen: Set<String> = []
        var urls: [URL] = []
        for string in strings {
            guard let url = URL(string: string), url.host() != nil,
                  seen.insert(url.absoluteString).inserted
            else { continue }
            urls.append(url)
        }
        return urls
    }

    /// The lift and the fade, or nothing at all when the user has asked for less movement.
    /// Reduce Motion is not a suggestion (§6).
    private var hoverMotion: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.12)
    }
}

// MARK: - RelativeStamp

/// When you last talked, in as few words as a row has room for — "3 weeks ago" — and nothing at
/// all when this Mac has never seen the two of you talk.
///
/// The same `RelativeDateTimeFormatter` `RelationshipRow` uses, so the stamp on a compact row and
/// the sentence in a detail header never disagree about how long ago three weeks was.
struct RelativeStamp: View {
    let date: Date?

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    var body: some View {
        if let date {
            let stamp = Self.relative.localizedString(for: date, relativeTo: .now)
            Text(stamp)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("Last talked \(stamp)")
                .accessibilityLabel("Last talked \(stamp)")
        }
    }
}

// MARK: - CardActions

/// Call, Message, Mail and WhatsApp, as four round buttons that fit on a card (§3).
///
/// A person with no number keeps all four and gets the ones they can't use greyed out rather than
/// losing them: a button that vanishes teaches nothing, and a greyed one says "no number saved".
/// Control-clicking offers every number or address the person has, which is the only way to reach
/// a second number without opening the detail view.
///
/// Draft stays in the detail view, where it has a popover to open into; a popover doesn't belong
/// on a card in a grid.
struct CardActions: View {
    let person: Person
    let channels: [Channel]

    var body: some View {
        HStack(spacing: 6) {
            button("Call", symbol: "phone", over: phones, action: Actions.call)
            button("Message", symbol: "message", over: phones, action: Actions.message)
            button("Mail", symbol: "envelope", over: emails, action: Actions.mail)
            // The real WhatsApp mark belongs to the Sources screen, which has an app bundle to
            // take it from; a button uses the symbol, the way `RelationshipRow` does.
            button(
                "WhatsApp",
                symbol: "bubble.left.and.bubble.right",
                over: whatsappable,
                value: \.normalized,
                action: Actions.whatsapp
            )
        }
    }

    /// One action. Clicking uses the first number or address; Control-clicking offers all of
    /// them, labelled the way the detail view's pills label them.
    private func button(
        _ title: String,
        symbol: String,
        over options: [Channel],
        value: KeyPath<Channel, String> = \.value,
        action: @escaping (String) -> Void
    ) -> some View {
        Button {
            if let first = options.first { action(first[keyPath: value]) }
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(.bordered)
        .clipShape(Circle())
        .disabled(options.isEmpty)
        .help(options.isEmpty ? "No \(title.lowercased()) details for \(person.displayName)" : title)
        .accessibilityLabel("\(title) \(person.displayName)")
        .contextMenu {
            ForEach(options.indices, id: \.self) { index in
                let channel = options[index]
                Button(menuTitle(channel)) { action(channel[keyPath: value]) }
            }
        }
    }

    private func menuTitle(_ channel: Channel) -> String {
        guard let label = channel.label, !label.isEmpty else { return channel.value }
        return "\(label): \(channel.value)"
    }

    private var phones: [Channel] { channels.filter { $0.kind == .phone } }
    private var emails: [Channel] { channels.filter { $0.kind == .email } }

    /// `wa.me` has no country to guess from, so it needs the full international number — which
    /// is what `Channel.normalized` holds when `PhoneNormalizer` could parse it, and only then.
    /// A number it couldn't parse is bare digits, and bare digits would open a stranger's chat,
    /// so those don't count as WhatsApp numbers at all and the button stays greyed out.
    private var whatsappable: [Channel] {
        phones.filter { $0.normalized.hasPrefix("+") }
    }
}
