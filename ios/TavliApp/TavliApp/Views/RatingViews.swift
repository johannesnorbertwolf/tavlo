import SwiftUI
import TavliEngine

// #281 Elo, presentation only: one overall rating per online player (whole number,
// "1500?" while provisional), from the server's `ServerAPI.Rating` / `RatingChange`.
// Shown next to names in the lobby, people list, search, the account page, the online
// game chrome (opponent) and on the match-over card ("Rating 1532 (+14)").

enum RatingCopy {
    /// "1532" / "1500?" in the locale's digits (one LTR isolate for Persian).
    static func value(_ rating: ServerAPI.Rating) -> String {
        ChromeDigits.localized(rating.label)
    }

    /// VoiceOver: "Rating 1532" / "Rating 1500, provisional".
    static func accessibility(_ rating: ServerAPI.Rating) -> String {
        let number = ChromeDigits.localized("\(rating.value)")
        return rating.provisional ? String(localized: "Rating \(number), provisional")
                                  : String(localized: "Rating \(number)")
    }

    /// "Rating 1532" (the "?" kept while provisional).
    static func line(_ rating: ServerAPI.Rating) -> String {
        String(localized: "Rating \(value(rating))")
    }

    /// The match-over line: "Rating 1532 (+14)".
    static func change(_ change: ServerAPI.RatingChange) -> String {
        String(localized: "Rating \(ChromeDigits.localized("\(change.after)")) (\(ChromeDigits.localized(change.deltaLabel)))")
    }

    /// The account page's second line.
    static func detail(_ rating: ServerAPI.Rating) -> String {
        rating.provisional
            ? String(localized: "Provisional: \(rating.ratedMatches) of 10 rated matches played")
            : String(localized: "Rated matches: \(rating.ratedMatches)")
    }
}

/// The rating as a small quiet capsule beside a name ("1532", "1500?").
struct RatingTag: View {
    let rating: ServerAPI.Rating

    var body: some View {
        Text(verbatim: RatingCopy.value(rating))
            .font(ChromeType.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(ChromeKit.inkSecondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(ChromeTheme.ink.opacity(0.07)))
            .accessibilityLabel(Text(verbatim: RatingCopy.accessibility(rating)))
    }
}

/// Name + rating tag on one line (the tag never truncates; the name shrinks first).
struct NameWithRating: View {
    let name: String
    let rating: ServerAPI.Rating?
    var font: Font = ChromeType.callout.bold()

    var body: some View {
        HStack(spacing: 6) {
            Text(name)
                .font(font)
                .foregroundStyle(ChromeTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let rating { RatingTag(rating: rating) }
        }
    }
}

/// The match-over card's rating line ("Rating 1532 (+14)").
struct RatingResultLine: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(ChromeType.callout.weight(.semibold).monospacedDigit())
            .foregroundStyle(ChromeTheme.ink)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("ratingResultLine")
    }
}

/// The online game's rating facts for the open match (from the server's snapshot).
struct OnlineRatingInfo: Equatable {
    /// The opponent's rating when the match started.
    var opponent: ServerAPI.Rating?
    /// The local player's rating when the match started (#282: the "Fair game" note).
    var mine: ServerAPI.Rating?
    /// The match-over line: "Rating 1532 (+14)", or "This match was not rated."; nil while running.
    var resultLine: String?

    init(snapshot: ServerAPI.MatchSnapshot?, localColor: TavliEngine.Color) {
        guard let snapshot else { return }
        let mine = snapshot.participants.first { $0.colorValue == localColor }
        let theirs = snapshot.participants.first { $0.colorValue != localColor }
        opponent = theirs?.rating
        self.mine = mine?.rating
        guard snapshot.isEnded, let rated = snapshot.rated else { return }
        if rated, let change = mine?.ratingChange {
            resultLine = RatingCopy.change(change)
        } else if !rated {
            resultLine = String(localized: "This match was not rated.")
        }
    }
}
