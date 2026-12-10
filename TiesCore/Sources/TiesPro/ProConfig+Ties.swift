@_exported import ProKit
import Foundation

// Ties Pro: the Polar settings and the names of what Pro unlocks. Nothing here is secret.
//
// ============================================================================================
// Polar SANDBOX ids (wagt.ai org), filled 2026-12-10. Swap for production ids and set
// sandbox: false before a paid release.
// ============================================================================================
enum PolarIDs {
    /// Catalog › Benefits › the Ties "License Keys" benefit (prefix TIES). A UUID.
    static let benefit = "fce73155-5798-44e0-b001-b202aede35ae"
    /// Catalog › Products › Ties Pro, one-time ($29 at launch, then $39).
    static let product = "cce0ac74-d9b7-4886-91d4-3435f0872187"
    /// Catalog › Products › the $59 bundle, which carries all four apps' benefits.
    static let bundleProduct = "cc5fbdad-4562-488b-8f8b-2fee706bf9fa"
    /// Catalog › Checkout Links › the link for the Ties Pro product.
    static let checkoutURL = "https://sandbox-api.polar.sh/v1/checkout-links/polar_cl_7qcDzGoDcn1T5xmk0eu9rdp2hYi12CpplaAGC4NIyrb/redirect"
}

/// What Ties Pro unlocks, following the README's Free and Pro proposal: extras that do work
/// for you, on your Mac, with your own keys. Everything Ties does for free today stays free, so
/// nothing that exists today is on this list (drafting a message and smart lists are free).
///
/// Ties Pro never sells hosted lookups of people: Polar's policy bans people-data services, and
/// Ties keeps research on the user's own Mac.
public enum ProFeature: String, CaseIterable, Sendable {
    /// Keeps the network fresh on a schedule: re-researches people whose profiles have gone
    /// stale, on this Mac, with the user's own search and AI settings. Not built yet.
    case keepFresh = "keep-fresh"
    /// An assistant that drafts introductions and follow-ups for the user to approve. The
    /// one-off draft for one person stays free. Not built yet.
    case followUps = "follow-ups"
}

extension ProConfig {
    public static let ties = ProConfig(
        appName: "Ties",
        organizationID: "b105310a-3f1c-46ad-af23-65b55c76e9dd",
        organizationSlug: "wagtai",
        benefits: [
            ProBenefit(
                id: PolarIDs.benefit,
                plan: .oneTime,
                unlocks: Set(ProFeature.allCases.map(\.rawValue)),
                productIDs: [PolarIDs.product, PolarIDs.bundleProduct]
            ),
        ],
        checkoutURL: URL(string: PolarIDs.checkoutURL) ?? URL(string: "https://sandbox.polar.sh/wagtai")!,
        sandbox: true // sandbox ids above; switch to false with production ids
        // officialTeamID: set it to the Apple team id that signs releases once there is a
        // Developer ID. Until then nothing counts as a source build, so Pro stays locked
        // without a key in every build, yours included.
    )
}

extension Pro {
    /// Whether a Ties Pro feature is on: an active key, or a source build once
    /// `officialTeamID` is set.
    public func has(_ feature: ProFeature) -> Bool {
        has(feature.rawValue)
    }
}
