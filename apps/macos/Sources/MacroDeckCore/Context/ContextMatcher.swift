import Foundation

/// Pure deterministic engine selecting the best profile for the currently active macOS app & window title.
public enum ContextMatcher {
    /// Precedence:
    /// 1. Pinned profile (if set and present in `profiles`)
    /// 2. Bundle ID + matching `windowTitleRegex` (highest `priority` wins)
    /// 3. Bundle ID without `windowTitleRegex` (highest `priority` wins)
    /// 4. Profile with `isDefault == true`
    /// 5. First available profile
    public static func match(
        activeApp: ActiveAppInfo?,
        profiles: [DeckProfile],
        pinnedProfileId: String? = nil
    ) -> DeckProfile? {
        guard !profiles.isEmpty else { return nil }

        if let pinnedId = pinnedProfileId,
           let pinned = profiles.first(where: { $0.id == pinnedId }) {
            return pinned
        }

        if let app = activeApp {
            let bundleCandidates = profiles.filter { profile in
                guard let rules = profile.matchRules else { return false }
                return rules.bundleIds.contains(app.bundleId)
            }

            // Tier 1: bundleId + matching windowTitleRegex
            let titleMatches: [DeckProfile] = bundleCandidates.filter { profile in
                guard let pattern = profile.matchRules?.windowTitleRegex,
                      !pattern.isEmpty,
                      let title = app.windowTitle,
                      let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                    return false
                }
                let range = NSRange(title.startIndex..<title.endIndex, in: title)
                return regex.firstMatch(in: title, options: [], range: range) != nil
            }

            if let bestTitleMatch = titleMatches.max(by: { ($0.matchRules?.priority ?? 0) < ($1.matchRules?.priority ?? 0) }) {
                return bestTitleMatch
            }

            // Tier 2: bundleId only (profiles without a windowTitleRegex requirement)
            let bundleOnlyMatches = bundleCandidates.filter { profile in
                let pattern = profile.matchRules?.windowTitleRegex
                return pattern == nil || pattern?.isEmpty == true
            }

            if let bestBundleMatch = bundleOnlyMatches.max(by: { ($0.matchRules?.priority ?? 0) < ($1.matchRules?.priority ?? 0) }) {
                return bestBundleMatch
            }
        }

        // Tier 3: default fallback
        if let defaultProfile = profiles.first(where: { $0.isDefault == true }) {
            return defaultProfile
        }

        return profiles.first
    }
}
