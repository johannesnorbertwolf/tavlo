import Foundation

/// Deterministic narration of an `ExplanationPacket` (the "templates" narrator of the
/// design, §6): every sentence states one computed fact, so it is correct by
/// construction and works offline in all five app languages. Concept names come from
/// the vocabulary. Notation tokens and numbers stay in Western digits (as in the app).
public enum ExplanationText {
    public struct Rendered: Equatable, Sendable {
        public let headline: String
        public let sentences: [String]
        public var body: String { sentences.joined(separator: " ") }
    }

    public static let languages = ["en", "de", "nl", "el", "fa"]

    /// Render `packet` in `language` ("en", "de", "nl", "el", "fa"; anything else → English).
    public static func render(_ packet: ExplanationPacket, vocabulary: ExplainerVocabulary,
                              language: String) -> Rendered {
        let lang = languages.contains(language) ? language : "en"
        let t = table[lang]!
        // Variants with 2-point wins (standard Plakoto, Fevga, Portes) score expected points,
        // as the review shows them (`reportsEquity`): the net's value is
        // 0.5 + E / (2·maxPoints), so a gap of x pp of value is x·maxPoints/50 points.
        let maxPoints = equityMaxPoints(vocabulary.variant)
        let equity = maxPoints > 1
        func pp(_ x: Double) -> String {
            equity ? num(abs(x) * Double(maxPoints) / 50, 2, lang) : num(abs(x), 1, lang)
        }
        func f(_ key: String, _ args: [String: String]) -> String {
            var s = t[key] ?? table["en"]![key]!
            for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
            return s
        }
        var out: [String] = []
        let gap = packet.displayGapPP
        let best = isolate(packet.bestText, lang), played = isolate(packet.playedText, lang)
        out.append(f(equity ? "gapEquity" : "gap", ["best": best, "played": played, "pp": pp(gap)]))
        if let s = packet.segments.first, abs(s.pp) >= 0.5 {
            out.append(f(s.played ? "segPlayed" : "segBest", ["part": isolate(part(s), lang), "pp": pp(s.pp)]))
        }
        for r in packet.reasons.prefix(2) {
            guard let c = vocabulary.concepts.first(where: { $0.id == r.concept }) else { continue }
            out.append(f(r.pp >= 0 ? "reasonBest" : "reasonPlayed", ["name": c.name(lang), "pp": pp(r.pp)]))
        }
        if let k = packet.rolls.first {
            out.append(f("roll_" + k.kind, ["a": "\(k.played)", "b": "\(k.best)", "p": "\(k.point ?? 0)"]))
        }
        if let e = packet.events.first, let phrase = eventPhrase(e.event, lang) {
            let what = phrase.what.prefix(1).uppercased() + phrase.what.dropFirst()
            out.append(f(phrase.rounds == 1 ? "event_one" : "event", ["What": what, "r": "\(phrase.rounds)",
                                   "a": num(e.played * 100, 0, lang), "b": num(e.best * 100, 0, lang)]))
        }
        if let e = packet.edit {
            out.append(f("edit", ["from": "\(e.from)", "to": "\(e.to)", "r": num(e.recovers * 100, 0, lang)]))
        }
        return Rendered(headline: f("headline", ["best": best, "pp": pp(gap)]), sentences: out)
    }

    /// The most points one game of `variantID` can score (1 = house Plakoto: texts in
    /// percentage points; 2 = texts in points of equity).
    static func equityMaxPoints(_ variantID: String) -> Int {
        GameVariants.all.first(where: { $0.id == variantID })?.maxPoints ?? 1
    }

    /// Wraps move notation in an LTR isolate under Persian (#185), so "13/7" keeps its
    /// order inside right-to-left text; unchanged in the left-to-right languages.
    static func isolate(_ s: String, _ lang: String) -> String {
        lang == "fa" ? "\u{2066}" + s + "\u{2069}" : s
    }

    static func part(_ s: ExplanationPacket.Segment) -> String {
        "\(s.from == 25 ? "bar" : "\(s.from)")/\(s.to == 0 ? "off" : "\(s.to)")"
    }

    static func num(_ x: Double, _ decimals: Int, _ lang: String) -> String {
        let s = String(format: "%.\(decimals)f", x)
        return (lang == "de" || lang == "nl" || lang == "el") ? s.replacingOccurrences(of: ".", with: ",") : s
    }

    /// The event key → (localized "what happens", rounds = plies / 2).
    static func eventPhrase(_ key: String, _ lang: String) -> (what: String, rounds: Int)? {
        let parts = key.split(separator: "@")
        guard parts.count == 2, let plies = Int(parts[1]) else { return nil }
        let name = String(parts[0])
        let ev = events[lang] ?? events["en"]!
        let rounds = max(1, plies / 2)
        if name == "race_reached" || name == "draw_reached" { return ev[name].map { ($0, rounds) } }
        let side = name.hasPrefix("you_") ? "you" : "opp"
        let base = String(name.dropFirst(side.count + 1))
        guard let what = ev["\(side).\(base)"] ?? events["en"]!["\(side).\(base)"] else { return nil }
        return (what, rounds)
    }

    // MARK: Sentence templates

    static let table: [String: [String: String]] = [
        "en": [
            "headline": "{best} is better by {pp} points",
            "gap": "The best move {best} wins {pp} percentage points more than {played}.",
            "segPlayed": "The costly part of your move is {part} ({pp} points).",
            "segBest": "The key part of the best move is {part} ({pp} points).",
            "reasonBest": "{name}: this favours the best move ({pp} points).",
            "reasonPlayed": "{name}: this speaks for your move ({pp} points), but the rest outweighs it.",
            "roll_pin": "After your move the opponent pins one of your checkers with {a} of 36 rolls, after the best move with {b}.",
            "roll_pinOn": "After your move the opponent pins your checker on your {p}-point with {a} of 36 rolls, after the best move with {b}.",
            "roll_pass": "After your move the opponent cannot move with {a} of 36 rolls, after the best move with {b}.",
            "roll_point": "After your move the opponent makes a new point with {a} of 36 rolls, after the best move with {b}.",
            "roll_win": "After your move the opponent wins at once with {a} of 36 rolls, after the best move with {b}.",
            "roll_block": "After your move the opponent traps more of your checkers behind a block of four or more points with {a} of 36 rolls, after the best move with {b}.",
            "event": "{What} (within {r} rounds): {a}% after your move, {b}% after the best move, in simulated games.",
            "event_one": "{What} (on the next turn): {a}% after your move, {b}% after the best move, in simulated games.",
            "edit": "With your checker on {to} instead of {from}, your move would recover {r}% of the difference.",
            "gapEquity": "The best move {best} is worth {pp} points more than {played}.",
            "roll_hit": "After your move the opponent hits one of your checkers with {a} of 36 rolls, after the best move with {b}.",
            "roll_hitOn": "After your move the opponent hits your checker on your {p}-point with {a} of 36 rolls, after the best move with {b}.",
        ],
        "de": [
            "headline": "{best} ist um {pp} Punkte besser",
            "gap": "Der beste Zug {best} gewinnt {pp} Prozentpunkte mehr als {played}.",
            "segPlayed": "Der teure Teil deines Zuges ist {part} ({pp} Punkte).",
            "segBest": "Der entscheidende Teil des besten Zuges ist {part} ({pp} Punkte).",
            "reasonBest": "{name}: Das spricht für den besten Zug ({pp} Punkte).",
            "reasonPlayed": "{name}: Das spricht für deinen Zug ({pp} Punkte), aber der Rest wiegt schwerer.",
            "roll_pin": "Nach deinem Zug setzt der Gegner mit {a} von 36 Würfen einen deiner Steine fest, nach dem besten Zug mit {b}.",
            "roll_pinOn": "Nach deinem Zug setzt der Gegner deinen Stein auf deinem {p}er-Feld mit {a} von 36 Würfen fest, nach dem besten Zug mit {b}.",
            "roll_pass": "Nach deinem Zug kann der Gegner mit {a} von 36 Würfen nicht ziehen, nach dem besten Zug mit {b}.",
            "roll_point": "Nach deinem Zug baut der Gegner mit {a} von 36 Würfen ein neues Feld, nach dem besten Zug mit {b}.",
            "roll_win": "Nach deinem Zug gewinnt der Gegner sofort mit {a} von 36 Würfen, nach dem besten Zug mit {b}.",
            "roll_block": "Nach deinem Zug sperrt der Gegner mit {a} von 36 Würfen mehr deiner Steine hinter einer Mauer aus vier oder mehr Feldern ein, nach dem besten Zug mit {b}.",
            "event": "{What} (innerhalb von {r} Runden): {a} % nach deinem Zug, {b} % nach dem besten Zug, in simulierten Partien.",
            "event_one": "{What} (im nächsten Zug): {a} % nach deinem Zug, {b} % nach dem besten Zug, in simulierten Partien.",
            "edit": "Mit deinem Stein auf {to} statt auf {from} würde dein Zug {r} % des Unterschieds aufholen.",
            "gapEquity": "Der beste Zug {best} ist {pp} Punkte mehr wert als {played}.",
            "roll_hit": "Nach deinem Zug schlägt der Gegner mit {a} von 36 Würfen einen deiner Steine, nach dem besten Zug mit {b}.",
            "roll_hitOn": "Nach deinem Zug schlägt der Gegner deinen Stein auf deinem {p}er-Feld mit {a} von 36 Würfen, nach dem besten Zug mit {b}.",
        ],
        "nl": [
            "headline": "{best} is {pp} punten beter",
            "gap": "De beste zet {best} wint {pp} procentpunt meer dan {played}.",
            "segPlayed": "Het dure deel van je zet is {part} ({pp} punten).",
            "segBest": "Het beslissende deel van de beste zet is {part} ({pp} punten).",
            "reasonBest": "{name}: dit pleit voor de beste zet ({pp} punten).",
            "reasonPlayed": "{name}: dit pleit voor jouw zet ({pp} punten), maar de rest weegt zwaarder.",
            "roll_pin": "Na jouw zet zet de tegenstander met {a} van de 36 worpen een steen van jou vast, na de beste zet met {b}.",
            "roll_pinOn": "Na jouw zet zet de tegenstander je steen op jouw {p}-punt vast met {a} van de 36 worpen, na de beste zet met {b}.",
            "roll_pass": "Na jouw zet kan de tegenstander met {a} van de 36 worpen niet spelen, na de beste zet met {b}.",
            "roll_point": "Na jouw zet maakt de tegenstander met {a} van de 36 worpen een nieuw punt, na de beste zet met {b}.",
            "roll_win": "Na jouw zet wint de tegenstander direct met {a} van de 36 worpen, na de beste zet met {b}.",
            "roll_block": "Na jouw zet sluit de tegenstander met {a} van de 36 worpen meer van je stenen op achter een blokkade van vier of meer punten, na de beste zet met {b}.",
            "event": "{What} (binnen {r} rondes): {a}% na jouw zet, {b}% na de beste zet, in gesimuleerde partijen.",
            "event_one": "{What} (in de volgende beurt): {a}% na jouw zet, {b}% na de beste zet, in gesimuleerde partijen.",
            "edit": "Met je steen op {to} in plaats van {from} zou je zet {r}% van het verschil goedmaken.",
            "gapEquity": "De beste zet {best} is {pp} punten meer waard dan {played}.",
            "roll_hit": "Na jouw zet slaat de tegenstander een van je stenen met {a} van de 36 worpen, na de beste zet met {b}.",
            "roll_hitOn": "Na jouw zet slaat de tegenstander je steen op jouw {p}-punt met {a} van de 36 worpen, na de beste zet met {b}.",
        ],
        "el": [
            "headline": "Η {best} είναι καλύτερη κατά {pp} μονάδες",
            "gap": "Η καλύτερη κίνηση {best} κερδίζει {pp} ποσοστιαίες μονάδες περισσότερο από την {played}.",
            "segPlayed": "Το ακριβό κομμάτι της κίνησής σου είναι το {part} ({pp} μονάδες).",
            "segBest": "Το καθοριστικό κομμάτι της καλύτερης κίνησης είναι το {part} ({pp} μονάδες).",
            "reasonBest": "{name}: αυτό ευνοεί την καλύτερη κίνηση ({pp} μονάδες).",
            "reasonPlayed": "{name}: αυτό μιλά υπέρ της κίνησής σου ({pp} μονάδες), αλλά τα υπόλοιπα βαραίνουν περισσότερο.",
            "roll_pin": "Μετά την κίνησή σου ο αντίπαλος πλακώνει ένα πούλι σου με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
            "roll_pinOn": "Μετά την κίνησή σου ο αντίπαλος πλακώνει το πούλι σου στη θέση {p} με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
            "roll_pass": "Μετά την κίνησή σου ο αντίπαλος δεν μπορεί να παίξει με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
            "roll_point": "Μετά την κίνησή σου ο αντίπαλος πιάνει νέα πόρτα με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
            "roll_win": "Μετά την κίνησή σου ο αντίπαλος κερδίζει αμέσως με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
            "roll_block": "Μετά την κίνησή σου ο αντίπαλος εγκλωβίζει περισσότερα πούλια σου πίσω από τείχος τεσσάρων ή περισσότερων πορτών με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
            "event": "{What} (μέσα σε {r} γύρους): {a}% μετά την κίνησή σου, {b}% μετά την καλύτερη κίνηση, σε προσομοιωμένες παρτίδες.",
            "event_one": "{What} (στον επόμενο γύρο): {a}% μετά την κίνησή σου, {b}% μετά την καλύτερη κίνηση, σε προσομοιωμένες παρτίδες.",
            "edit": "Με το πούλι σου στη θέση {to} αντί για {from}, η κίνησή σου θα κέρδιζε πίσω το {r}% της διαφοράς.",
            "gapEquity": "Η καλύτερη κίνηση {best} αξίζει {pp} μονάδες περισσότερο από την {played}.",
            "roll_hit": "Μετά την κίνησή σου ο αντίπαλος χτυπά ένα πούλι σου με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
            "roll_hitOn": "Μετά την κίνησή σου ο αντίπαλος χτυπά το πούλι σου στη θέση {p} με {a} από τις 36 ζαριές, μετά την καλύτερη κίνηση με {b}.",
        ],
        "fa": [
            "headline": "{best} به اندازهٔ {pp} واحد بهتر است",
            "gap": "بهترین حرکت {best} به اندازهٔ {pp} واحد درصد بیشتر از {played} می‌برد.",
            "segPlayed": "بخش پرهزینهٔ حرکت تو {part} است ({pp} واحد).",
            "segBest": "بخش تعیین‌کنندهٔ بهترین حرکت {part} است ({pp} واحد).",
            "reasonBest": "{name}: این به سود بهترین حرکت است ({pp} واحد).",
            "reasonPlayed": "{name}: این به سود حرکت توست ({pp} واحد)، اما بقیه سنگین‌تر است.",
            "roll_pin": "پس از حرکت تو حریف با {a} تاس از ۳۶ یکی از مهره‌هایت را حبس می‌کند، پس از بهترین حرکت با {b}.",
            "roll_pinOn": "پس از حرکت تو حریف مهره‌ات را در خانهٔ {p} با {a} تاس از ۳۶ حبس می‌کند، پس از بهترین حرکت با {b}.",
            "roll_pass": "پس از حرکت تو حریف با {a} تاس از ۳۶ نمی‌تواند حرکت کند، پس از بهترین حرکت با {b}.",
            "roll_point": "پس از حرکت تو حریف با {a} تاس از ۳۶ خانهٔ تازه‌ای می‌بندد، پس از بهترین حرکت با {b}.",
            "roll_win": "پس از حرکت تو حریف با {a} تاس از ۳۶ فوراً می‌برد، پس از بهترین حرکت با {b}.",
            "roll_block": "پس از حرکت تو حریف با {a} تاس از ۳۶ مهره‌های بیشتری از تو را پشت دیواری از چهار خانه یا بیشتر گیر می‌اندازد، پس از بهترین حرکت با {b}.",
            "event": "{What} (در {r} دور): {a}٪ پس از حرکت تو، {b}٪ پس از بهترین حرکت، در بازی‌های شبیه‌سازی‌شده.",
            "event_one": "{What} (در نوبت بعد): {a}٪ پس از حرکت تو، {b}٪ پس از بهترین حرکت، در بازی‌های شبیه‌سازی‌شده.",
            "edit": "اگر مهره‌ات به‌جای {from} روی {to} بود، حرکتت {r}٪ از اختلاف را جبران می‌کرد.",
            "gapEquity": "بهترین حرکت {best} به اندازهٔ {pp} امتیاز بیشتر از {played} می‌ارزد.",
            "roll_hit": "پس از حرکت تو حریف با {a} تاس از ۳۶ یکی از مهره‌هایت را می‌زند، پس از بهترین حرکت با {b}.",
            "roll_hitOn": "پس از حرکت تو حریف مهره‌ات را در خانهٔ {p} با {a} تاس از ۳۶ می‌زند، پس از بهترین حرکت با {b}.",
        ],
    ]

    // MARK: Event phrases ("<side>.<event>")

    static let events: [String: [String: String]] = [
        "en": [
            "you.passes": "you cannot move", "opp.passes": "the opponent cannot move",
            "you.forced_to_break_a_point": "you are forced to break a point", "opp.forced_to_break_a_point": "the opponent is forced to break a point",
            "you.forced_to_leave_a_blot": "you are forced to leave a new lone checker", "opp.forced_to_leave_a_blot": "the opponent is forced to leave a new lone checker",
            "you.pins_a_checker": "you pin a checker", "opp.pins_a_checker": "the opponent pins a checker",
            "you.holds_2plus_pins": "you hold two or more pinned checkers at once", "opp.holds_2plus_pins": "the opponent holds two or more pinned checkers at once",
            "you.gets_a_checker_pinned": "one of your checkers gets pinned", "opp.gets_a_checker_pinned": "one of the opponent's checkers gets pinned",
            "you.frees_a_pinned_checker": "you free a pinned checker", "opp.frees_a_pinned_checker": "the opponent frees a pinned checker",
            "you.has_all_start_checkers_moved": "you get all checkers off your start point", "opp.has_all_start_checkers_moved": "the opponent gets all checkers off its start point",
            "you.down_to_last_start_checker": "you are down to your last checker on the start point", "opp.down_to_last_start_checker": "the opponent is down to its last checker on the start point",
            "you.builds_4prime": "you build four points in a row", "opp.builds_4prime": "the opponent builds four points in a row",
            "you.builds_5prime": "you build five points in a row", "opp.builds_5prime": "the opponent builds five points in a row",
            "you.has_3plus_blots": "you have three or more lone checkers", "opp.has_3plus_blots": "the opponent has three or more lone checkers",
            "you.makes_a_home_point": "you make a new point in your home board", "opp.makes_a_home_point": "the opponent makes a new point in its home board",
            "you.bears_off_first_checker": "you bear off a first checker", "opp.bears_off_first_checker": "the opponent bears off a first checker",
            "you.wins_by_startpin": "you win by pinning the start checker", "opp.wins_by_startpin": "the opponent wins by pinning your start checker",
            "you.wins": "you win the game", "opp.wins": "the opponent wins the game",
            "you.holds_a_pin_at_horizon": "you still hold a pinned checker", "opp.holds_a_pin_at_horizon": "the opponent still holds a pinned checker",
            "you.builds_6prime": "you build six points in a row", "opp.builds_6prime": "the opponent builds six points in a row",
            "you.is_stuck_behind_a_prime": "two or more of your checkers are stuck behind a block of four or more points", "opp.is_stuck_behind_a_prime": "two or more of the opponent's checkers are stuck behind a block of four or more points",
            "you.escapes_a_prime": "your last checker gets past the block", "opp.escapes_a_prime": "the opponent's last checker gets past the block",
            "you.unlocks_the_start": "your first checker passes the opponent's start, so more of your checkers may leave", "opp.unlocks_the_start": "the opponent's first checker passes your start, so more of its checkers may leave",
            "you.has_5plus_points": "you hold five or more points", "opp.has_5plus_points": "the opponent holds five or more points",
            "you.wins_double": "you win a double game", "opp.wins_double": "the opponent wins a double game",
            "you.holds_a_4prime_at_horizon": "you still hold four points in a row", "opp.holds_a_4prime_at_horizon": "the opponent still holds four points in a row",
            "you.pins_the_mother": "you pin the opponent's mother (its last checker on its start point)", "opp.pins_the_mother": "the opponent pins your mother (your last checker on your start point)",
            "you.wins_by_mother_pin": "you win 2 points with the pinned mother", "opp.wins_by_mother_pin": "the opponent wins 2 points with the pinned mother",
            "you.wins_2_points": "you win 2 points", "opp.wins_2_points": "the opponent wins 2 points",
            "draw_reached": "both mothers are pinned, so the game is a draw",
            "you.hits_a_checker": "you hit a checker", "opp.hits_a_checker": "the opponent hits one of your checkers",
            "you.hits_2plus_in_one_turn": "you hit two checkers in one turn", "opp.hits_2plus_in_one_turn": "the opponent hits two of your checkers in one turn",
            "you.gets_hit": "one of your checkers gets hit", "opp.gets_hit": "one of the opponent's checkers gets hit",
            "you.dances_on_the_bar": "you cannot enter from the bar", "opp.dances_on_the_bar": "the opponent cannot enter from the bar",
            "you.closes_out": "you close the opponent out (all six home points held while it is on the bar)", "opp.closes_out": "the opponent closes you out (all six of its home points held while you are on the bar)",
            "you.escapes_back_checkers": "your last back checker escapes from the opponent's home board", "opp.escapes_back_checkers": "the opponent's last back checker escapes from your home board",
            "you.is_on_the_bar_at_horizon": "you still have a checker on the bar", "opp.is_on_the_bar_at_horizon": "the opponent still has a checker on the bar",
            "race_reached": "the game becomes a pure race",
        ],
        "de": [
            "you.passes": "du kannst nicht ziehen", "opp.passes": "der Gegner kann nicht ziehen",
            "you.forced_to_break_a_point": "du musst ein Feld aufgeben", "opp.forced_to_break_a_point": "der Gegner muss ein Feld aufgeben",
            "you.forced_to_leave_a_blot": "du musst einen neuen einzelnen Stein stehen lassen", "opp.forced_to_leave_a_blot": "der Gegner muss einen neuen einzelnen Stein stehen lassen",
            "you.pins_a_checker": "du setzt einen Stein fest", "opp.pins_a_checker": "der Gegner setzt einen Stein fest",
            "you.holds_2plus_pins": "du hältst zwei oder mehr Steine gleichzeitig festgesetzt", "opp.holds_2plus_pins": "der Gegner hält zwei oder mehr Steine gleichzeitig festgesetzt",
            "you.gets_a_checker_pinned": "einer deiner Steine wird festgesetzt", "opp.gets_a_checker_pinned": "ein Stein des Gegners wird festgesetzt",
            "you.frees_a_pinned_checker": "du befreist einen festgesetzten Stein", "opp.frees_a_pinned_checker": "der Gegner befreit einen festgesetzten Stein",
            "you.has_all_start_checkers_moved": "du ziehst alle Steine von deinem Startfeld", "opp.has_all_start_checkers_moved": "der Gegner zieht alle Steine von seinem Startfeld",
            "you.down_to_last_start_checker": "nur noch dein letzter Stein steht auf dem Startfeld", "opp.down_to_last_start_checker": "nur noch der letzte Stein des Gegners steht auf seinem Startfeld",
            "you.builds_4prime": "du baust vier Felder in Folge", "opp.builds_4prime": "der Gegner baut vier Felder in Folge",
            "you.builds_5prime": "du baust fünf Felder in Folge", "opp.builds_5prime": "der Gegner baut fünf Felder in Folge",
            "you.has_3plus_blots": "du hast drei oder mehr einzelne Steine", "opp.has_3plus_blots": "der Gegner hat drei oder mehr einzelne Steine",
            "you.makes_a_home_point": "du baust ein neues Feld im Heimfeld", "opp.makes_a_home_point": "der Gegner baut ein neues Feld in seinem Heimfeld",
            "you.bears_off_first_checker": "du würfelst einen ersten Stein ab", "opp.bears_off_first_checker": "der Gegner würfelt einen ersten Stein ab",
            "you.wins_by_startpin": "du gewinnst durch Festsetzen des Startsteins", "opp.wins_by_startpin": "der Gegner gewinnt durch Festsetzen deines Startsteins",
            "you.wins": "du gewinnst die Partie", "opp.wins": "der Gegner gewinnt die Partie",
            "you.holds_a_pin_at_horizon": "du hältst noch einen Stein festgesetzt", "opp.holds_a_pin_at_horizon": "der Gegner hält noch einen Stein festgesetzt",
            "you.builds_6prime": "du baust sechs Felder in Folge", "opp.builds_6prime": "der Gegner baut sechs Felder in Folge",
            "you.is_stuck_behind_a_prime": "zwei oder mehr deiner Steine stecken hinter einer Mauer aus vier oder mehr Feldern fest", "opp.is_stuck_behind_a_prime": "zwei oder mehr Steine des Gegners stecken hinter einer Mauer aus vier oder mehr Feldern fest",
            "you.escapes_a_prime": "dein letzter Stein kommt an der Mauer vorbei", "opp.escapes_a_prime": "der letzte Stein des Gegners kommt an der Mauer vorbei",
            "you.unlocks_the_start": "dein erster Stein passiert das Startfeld des Gegners, sodass mehr deiner Steine losziehen dürfen", "opp.unlocks_the_start": "der erste Stein des Gegners passiert dein Startfeld, sodass mehr seiner Steine losziehen dürfen",
            "you.has_5plus_points": "du hältst fünf oder mehr Felder", "opp.has_5plus_points": "der Gegner hält fünf oder mehr Felder",
            "you.wins_double": "du gewinnst doppelt", "opp.wins_double": "der Gegner gewinnt doppelt",
            "you.holds_a_4prime_at_horizon": "du hältst noch vier Felder in Folge", "opp.holds_a_4prime_at_horizon": "der Gegner hält noch vier Felder in Folge",
            "you.pins_the_mother": "du setzt die Mutter des Gegners fest (seinen letzten Stein auf dem Startfeld)", "opp.pins_the_mother": "der Gegner setzt deine Mutter fest (deinen letzten Stein auf dem Startfeld)",
            "you.wins_by_mother_pin": "du gewinnst 2 Punkte mit der festgesetzten Mutter", "opp.wins_by_mother_pin": "der Gegner gewinnt 2 Punkte mit der festgesetzten Mutter",
            "you.wins_2_points": "du gewinnst 2 Punkte", "opp.wins_2_points": "der Gegner gewinnt 2 Punkte",
            "draw_reached": "beide Mütter sind festgesetzt, die Partie endet unentschieden",
            "you.hits_a_checker": "du schlägst einen Stein", "opp.hits_a_checker": "der Gegner schlägt einen deiner Steine",
            "you.hits_2plus_in_one_turn": "du schlägst zwei Steine in einem Zug", "opp.hits_2plus_in_one_turn": "der Gegner schlägt zwei deiner Steine in einem Zug",
            "you.gets_hit": "einer deiner Steine wird geschlagen", "opp.gets_hit": "ein Stein des Gegners wird geschlagen",
            "you.dances_on_the_bar": "du kannst von der Bar nicht einsteigen", "opp.dances_on_the_bar": "der Gegner kann von der Bar nicht einsteigen",
            "you.closes_out": "du sperrst den Gegner aus (alle sechs Felder im Heimfeld besetzt, während er auf der Bar ist)", "opp.closes_out": "der Gegner sperrt dich aus (alle sechs Felder in seinem Heimfeld besetzt, während du auf der Bar bist)",
            "you.escapes_back_checkers": "dein letzter hinterer Stein entkommt aus dem Heimfeld des Gegners", "opp.escapes_back_checkers": "der letzte hintere Stein des Gegners entkommt aus deinem Heimfeld",
            "you.is_on_the_bar_at_horizon": "du hast noch einen Stein auf der Bar", "opp.is_on_the_bar_at_horizon": "der Gegner hat noch einen Stein auf der Bar",
            "race_reached": "die Partie wird zum reinen Wettlauf",
        ],
        "nl": [
            "you.passes": "je kunt niet spelen", "opp.passes": "de tegenstander kan niet spelen",
            "you.forced_to_break_a_point": "je moet een punt opgeven", "opp.forced_to_break_a_point": "de tegenstander moet een punt opgeven",
            "you.forced_to_leave_a_blot": "je moet een nieuwe losse steen laten staan", "opp.forced_to_leave_a_blot": "de tegenstander moet een nieuwe losse steen laten staan",
            "you.pins_a_checker": "je zet een steen vast", "opp.pins_a_checker": "de tegenstander zet een steen vast",
            "you.holds_2plus_pins": "je houdt twee of meer stenen tegelijk vast", "opp.holds_2plus_pins": "de tegenstander houdt twee of meer stenen tegelijk vast",
            "you.gets_a_checker_pinned": "een steen van jou wordt vastgezet", "opp.gets_a_checker_pinned": "een steen van de tegenstander wordt vastgezet",
            "you.frees_a_pinned_checker": "je bevrijdt een vastgezette steen", "opp.frees_a_pinned_checker": "de tegenstander bevrijdt een vastgezette steen",
            "you.has_all_start_checkers_moved": "je haalt al je stenen van je startpunt", "opp.has_all_start_checkers_moved": "de tegenstander haalt al zijn stenen van zijn startpunt",
            "you.down_to_last_start_checker": "alleen je laatste steen staat nog op het startpunt", "opp.down_to_last_start_checker": "alleen de laatste steen van de tegenstander staat nog op zijn startpunt",
            "you.builds_4prime": "je bouwt vier punten op een rij", "opp.builds_4prime": "de tegenstander bouwt vier punten op een rij",
            "you.builds_5prime": "je bouwt vijf punten op een rij", "opp.builds_5prime": "de tegenstander bouwt vijf punten op een rij",
            "you.has_3plus_blots": "je hebt drie of meer losse stenen", "opp.has_3plus_blots": "de tegenstander heeft drie of meer losse stenen",
            "you.makes_a_home_point": "je maakt een nieuw punt in je thuisbord", "opp.makes_a_home_point": "de tegenstander maakt een nieuw punt in zijn thuisbord",
            "you.bears_off_first_checker": "je speelt een eerste steen uit", "opp.bears_off_first_checker": "de tegenstander speelt een eerste steen uit",
            "you.wins_by_startpin": "je wint door de startsteen vast te zetten", "opp.wins_by_startpin": "de tegenstander wint door je startsteen vast te zetten",
            "you.wins": "je wint de partij", "opp.wins": "de tegenstander wint de partij",
            "you.holds_a_pin_at_horizon": "je houdt nog een steen vast", "opp.holds_a_pin_at_horizon": "de tegenstander houdt nog een steen vast",
            "you.builds_6prime": "je bouwt zes punten op een rij", "opp.builds_6prime": "de tegenstander bouwt zes punten op een rij",
            "you.is_stuck_behind_a_prime": "twee of meer van je stenen zitten vast achter een blokkade van vier of meer punten", "opp.is_stuck_behind_a_prime": "twee of meer stenen van de tegenstander zitten vast achter een blokkade van vier of meer punten",
            "you.escapes_a_prime": "je laatste steen komt langs de blokkade", "opp.escapes_a_prime": "de laatste steen van de tegenstander komt langs de blokkade",
            "you.unlocks_the_start": "je eerste steen passeert het startpunt van de tegenstander, zodat meer van je stenen mogen vertrekken", "opp.unlocks_the_start": "de eerste steen van de tegenstander passeert jouw startpunt, zodat meer van zijn stenen mogen vertrekken",
            "you.has_5plus_points": "je houdt vijf of meer punten", "opp.has_5plus_points": "de tegenstander houdt vijf of meer punten",
            "you.wins_double": "je wint dubbel", "opp.wins_double": "de tegenstander wint dubbel",
            "you.holds_a_4prime_at_horizon": "je houdt nog vier punten op een rij", "opp.holds_a_4prime_at_horizon": "de tegenstander houdt nog vier punten op een rij",
            "you.pins_the_mother": "je zet de moeder van de tegenstander vast (zijn laatste steen op zijn startpunt)", "opp.pins_the_mother": "de tegenstander zet jouw moeder vast (je laatste steen op je startpunt)",
            "you.wins_by_mother_pin": "je wint 2 punten met de vastgezette moeder", "opp.wins_by_mother_pin": "de tegenstander wint 2 punten met de vastgezette moeder",
            "you.wins_2_points": "je wint 2 punten", "opp.wins_2_points": "de tegenstander wint 2 punten",
            "draw_reached": "beide moeders staan vast, dus de partij eindigt gelijk",
            "you.hits_a_checker": "je slaat een steen", "opp.hits_a_checker": "de tegenstander slaat een van je stenen",
            "you.hits_2plus_in_one_turn": "je slaat twee stenen in één beurt", "opp.hits_2plus_in_one_turn": "de tegenstander slaat twee van je stenen in één beurt",
            "you.gets_hit": "een van je stenen wordt geslagen", "opp.gets_hit": "een steen van de tegenstander wordt geslagen",
            "you.dances_on_the_bar": "je kunt niet inkomen vanaf de bar", "opp.dances_on_the_bar": "de tegenstander kan niet inkomen vanaf de bar",
            "you.closes_out": "je sluit de tegenstander buiten (alle zes punten in je thuisbord bezet terwijl hij op de bar staat)", "opp.closes_out": "de tegenstander sluit jou buiten (alle zes punten in zijn thuisbord bezet terwijl jij op de bar staat)",
            "you.escapes_back_checkers": "je laatste achterblijver ontsnapt uit het thuisbord van de tegenstander", "opp.escapes_back_checkers": "de laatste achterblijver van de tegenstander ontsnapt uit jouw thuisbord",
            "you.is_on_the_bar_at_horizon": "je hebt nog een steen op de bar", "opp.is_on_the_bar_at_horizon": "de tegenstander heeft nog een steen op de bar",
            "race_reached": "de partij wordt een pure race",
        ],
        "el": [
            "you.passes": "δεν μπορείς να παίξεις", "opp.passes": "ο αντίπαλος δεν μπορεί να παίξει",
            "you.forced_to_break_a_point": "αναγκάζεσαι να χαλάσεις μια πόρτα", "opp.forced_to_break_a_point": "ο αντίπαλος αναγκάζεται να χαλάσει μια πόρτα",
            "you.forced_to_leave_a_blot": "αναγκάζεσαι να αφήσεις νέο μοναχό πούλι", "opp.forced_to_leave_a_blot": "ο αντίπαλος αναγκάζεται να αφήσει νέο μοναχό πούλι",
            "you.pins_a_checker": "πλακώνεις ένα πούλι", "opp.pins_a_checker": "ο αντίπαλος πλακώνει ένα πούλι",
            "you.holds_2plus_pins": "κρατάς δύο ή περισσότερα πούλια πλακωμένα", "opp.holds_2plus_pins": "ο αντίπαλος κρατά δύο ή περισσότερα πούλια πλακωμένα",
            "you.gets_a_checker_pinned": "πλακώνεται ένα πούλι σου", "opp.gets_a_checker_pinned": "πλακώνεται ένα πούλι του αντιπάλου",
            "you.frees_a_pinned_checker": "ελευθερώνεις ένα πλακωμένο πούλι", "opp.frees_a_pinned_checker": "ο αντίπαλος ελευθερώνει ένα πλακωμένο πούλι",
            "you.has_all_start_checkers_moved": "βγάζεις όλα τα πούλια από την αρχική σου θέση", "opp.has_all_start_checkers_moved": "ο αντίπαλος βγάζει όλα τα πούλια από την αρχική του θέση",
            "you.down_to_last_start_checker": "σου μένει μόνο η μάνα στην αρχική θέση", "opp.down_to_last_start_checker": "στον αντίπαλο μένει μόνο η μάνα στην αρχική θέση",
            "you.builds_4prime": "πιάνεις τέσσερις πόρτες στη σειρά", "opp.builds_4prime": "ο αντίπαλος πιάνει τέσσερις πόρτες στη σειρά",
            "you.builds_5prime": "πιάνεις πέντε πόρτες στη σειρά", "opp.builds_5prime": "ο αντίπαλος πιάνει πέντε πόρτες στη σειρά",
            "you.has_3plus_blots": "έχεις τρία ή περισσότερα μοναχά πούλια", "opp.has_3plus_blots": "ο αντίπαλος έχει τρία ή περισσότερα μοναχά πούλια",
            "you.makes_a_home_point": "πιάνεις νέα πόρτα στο σπίτι σου", "opp.makes_a_home_point": "ο αντίπαλος πιάνει νέα πόρτα στο σπίτι του",
            "you.bears_off_first_checker": "μαζεύεις το πρώτο πούλι", "opp.bears_off_first_checker": "ο αντίπαλος μαζεύει το πρώτο πούλι",
            "you.wins_by_startpin": "κερδίζεις πλακώνοντας τη μάνα", "opp.wins_by_startpin": "ο αντίπαλος κερδίζει πλακώνοντας τη μάνα σου",
            "you.wins": "κερδίζεις την παρτίδα", "opp.wins": "ο αντίπαλος κερδίζει την παρτίδα",
            "you.holds_a_pin_at_horizon": "κρατάς ακόμη ένα πούλι πλακωμένο", "opp.holds_a_pin_at_horizon": "ο αντίπαλος κρατά ακόμη ένα πούλι πλακωμένο",
            "you.builds_6prime": "πιάνεις έξι πόρτες στη σειρά", "opp.builds_6prime": "ο αντίπαλος πιάνει έξι πόρτες στη σειρά",
            "you.is_stuck_behind_a_prime": "δύο ή περισσότερα πούλια σου έχουν κολλήσει πίσω από τείχος τεσσάρων ή περισσότερων πορτών", "opp.is_stuck_behind_a_prime": "δύο ή περισσότερα πούλια του αντιπάλου έχουν κολλήσει πίσω από τείχος τεσσάρων ή περισσότερων πορτών",
            "you.escapes_a_prime": "το τελευταίο πούλι σου περνά το τείχος", "opp.escapes_a_prime": "το τελευταίο πούλι του αντιπάλου περνά το τείχος",
            "you.unlocks_the_start": "το πρώτο πούλι σου περνά την αρχική θέση του αντιπάλου, ώστε να φεύγουν κι άλλα πούλια σου", "opp.unlocks_the_start": "το πρώτο πούλι του αντιπάλου περνά την αρχική σου θέση, ώστε να φεύγουν κι άλλα πούλια του",
            "you.has_5plus_points": "κρατάς πέντε ή περισσότερες πόρτες", "opp.has_5plus_points": "ο αντίπαλος κρατά πέντε ή περισσότερες πόρτες",
            "you.wins_double": "κερδίζεις διπλά", "opp.wins_double": "ο αντίπαλος κερδίζει διπλά",
            "you.holds_a_4prime_at_horizon": "κρατάς ακόμη τέσσερις πόρτες στη σειρά", "opp.holds_a_4prime_at_horizon": "ο αντίπαλος κρατά ακόμη τέσσερις πόρτες στη σειρά",
            "you.pins_the_mother": "πλακώνεις τη μάνα του αντιπάλου (το τελευταίο πούλι στην αρχική του θέση)", "opp.pins_the_mother": "ο αντίπαλος πλακώνει τη μάνα σου (το τελευταίο σου πούλι στην αρχική σου θέση)",
            "you.wins_by_mother_pin": "κερδίζεις 2 πόντους με πλακωμένη μάνα", "opp.wins_by_mother_pin": "ο αντίπαλος κερδίζει 2 πόντους με πλακωμένη μάνα",
            "you.wins_2_points": "κερδίζεις 2 πόντους", "opp.wins_2_points": "ο αντίπαλος κερδίζει 2 πόντους",
            "draw_reached": "και οι δύο μάνες πλακώνονται, οπότε η παρτίδα λήγει ισόπαλη",
            "you.hits_a_checker": "χτυπάς ένα πούλι", "opp.hits_a_checker": "ο αντίπαλος χτυπά ένα πούλι σου",
            "you.hits_2plus_in_one_turn": "χτυπάς δύο πούλια σε μία κίνηση", "opp.hits_2plus_in_one_turn": "ο αντίπαλος χτυπά δύο πούλια σου σε μία κίνηση",
            "you.gets_hit": "ένα πούλι σου χτυπιέται", "opp.gets_hit": "ένα πούλι του αντιπάλου χτυπιέται",
            "you.dances_on_the_bar": "δεν μπορείς να ξαναμπείς από έξω", "opp.dances_on_the_bar": "ο αντίπαλος δεν μπορεί να ξαναμπεί από έξω",
            "you.closes_out": "κλείνεις τον αντίπαλο έξω (και οι έξι θέσεις του σπιτιού σου πιασμένες ενώ έχει πούλι έξω)", "opp.closes_out": "ο αντίπαλος σε κλείνει έξω (και οι έξι θέσεις του σπιτιού του πιασμένες ενώ έχεις πούλι έξω)",
            "you.escapes_back_checkers": "το τελευταίο σου πίσω πούλι ξεφεύγει από το σπίτι του αντιπάλου", "opp.escapes_back_checkers": "το τελευταίο πίσω πούλι του αντιπάλου ξεφεύγει από το σπίτι σου",
            "you.is_on_the_bar_at_horizon": "έχεις ακόμη πούλι έξω", "opp.is_on_the_bar_at_horizon": "ο αντίπαλος έχει ακόμη πούλι έξω",
            "race_reached": "η παρτίδα γίνεται καθαρό τρέξιμο",
        ],
        "fa": [
            "you.passes": "تو نمی‌توانی حرکت کنی", "opp.passes": "حریف نمی‌تواند حرکت کند",
            "you.forced_to_break_a_point": "مجبور می‌شوی خانه‌ای را باز کنی", "opp.forced_to_break_a_point": "حریف مجبور می‌شود خانه‌ای را باز کند",
            "you.forced_to_leave_a_blot": "مجبور می‌شوی مهرهٔ تنهای تازه‌ای بگذاری", "opp.forced_to_leave_a_blot": "حریف مجبور می‌شود مهرهٔ تنهای تازه‌ای بگذارد",
            "you.pins_a_checker": "تو مهره‌ای را حبس می‌کنی", "opp.pins_a_checker": "حریف مهره‌ای را حبس می‌کند",
            "you.holds_2plus_pins": "تو هم‌زمان دو مهره یا بیشتر را حبس نگه می‌داری", "opp.holds_2plus_pins": "حریف هم‌زمان دو مهره یا بیشتر را حبس نگه می‌دارد",
            "you.gets_a_checker_pinned": "یکی از مهره‌هایت حبس می‌شود", "opp.gets_a_checker_pinned": "یکی از مهره‌های حریف حبس می‌شود",
            "you.frees_a_pinned_checker": "مهرهٔ حبس‌شده‌ای را آزاد می‌کنی", "opp.frees_a_pinned_checker": "حریف مهرهٔ حبس‌شده‌ای را آزاد می‌کند",
            "you.has_all_start_checkers_moved": "همهٔ مهره‌هایت را از خانهٔ شروع بیرون می‌بری", "opp.has_all_start_checkers_moved": "حریف همهٔ مهره‌هایش را از خانهٔ شروع بیرون می‌برد",
            "you.down_to_last_start_checker": "فقط آخرین مهره‌ات در خانهٔ شروع می‌ماند", "opp.down_to_last_start_checker": "فقط آخرین مهرهٔ حریف در خانهٔ شروعش می‌ماند",
            "you.builds_4prime": "چهار خانهٔ پشت‌سرهم می‌بندی", "opp.builds_4prime": "حریف چهار خانهٔ پشت‌سرهم می‌بندد",
            "you.builds_5prime": "پنج خانهٔ پشت‌سرهم می‌بندی", "opp.builds_5prime": "حریف پنج خانهٔ پشت‌سرهم می‌بندد",
            "you.has_3plus_blots": "سه مهرهٔ تنها یا بیشتر داری", "opp.has_3plus_blots": "حریف سه مهرهٔ تنها یا بیشتر دارد",
            "you.makes_a_home_point": "خانهٔ تازه‌ای در منطقهٔ خودی می‌بندی", "opp.makes_a_home_point": "حریف خانهٔ تازه‌ای در منطقهٔ خودی‌اش می‌بندد",
            "you.bears_off_first_checker": "اولین مهره را بیرون می‌بری", "opp.bears_off_first_checker": "حریف اولین مهره را بیرون می‌برد",
            "you.wins_by_startpin": "با حبس مهرهٔ مادر می‌بری", "opp.wins_by_startpin": "حریف با حبس مهرهٔ مادر تو می‌برد",
            "you.wins": "بازی را می‌بری", "opp.wins": "حریف بازی را می‌برد",
            "you.holds_a_pin_at_horizon": "هنوز مهره‌ای را حبس نگه داشته‌ای", "opp.holds_a_pin_at_horizon": "حریف هنوز مهره‌ای را حبس نگه داشته است",
            "you.builds_6prime": "شش خانهٔ پشت‌سرهم می‌بندی", "opp.builds_6prime": "حریف شش خانهٔ پشت‌سرهم می‌بندد",
            "you.is_stuck_behind_a_prime": "دو مهره یا بیشتر از مهره‌هایت پشت دیواری از چهار خانه یا بیشتر گیر کرده‌اند", "opp.is_stuck_behind_a_prime": "دو مهره یا بیشتر از مهره‌های حریف پشت دیواری از چهار خانه یا بیشتر گیر کرده‌اند",
            "you.escapes_a_prime": "آخرین مهره‌ات از دیوار رد می‌شود", "opp.escapes_a_prime": "آخرین مهرهٔ حریف از دیوار رد می‌شود",
            "you.unlocks_the_start": "اولین مهره‌ات از خانهٔ شروع حریف رد می‌شود و مهره‌های بیشتری می‌توانند راه بیفتند", "opp.unlocks_the_start": "اولین مهرهٔ حریف از خانهٔ شروع تو رد می‌شود و مهره‌های بیشتری می‌توانند راه بیفتند",
            "you.has_5plus_points": "پنج خانه یا بیشتر در دست داری", "opp.has_5plus_points": "حریف پنج خانه یا بیشتر در دست دارد",
            "you.wins_double": "دوبل می‌بری", "opp.wins_double": "حریف دوبل می‌برد",
            "you.holds_a_4prime_at_horizon": "هنوز چهار خانهٔ پشت‌سرهم در دست داری", "opp.holds_a_4prime_at_horizon": "حریف هنوز چهار خانهٔ پشت‌سرهم در دست دارد",
            "you.pins_the_mother": "مهرهٔ مادر حریف را حبس می‌کنی (آخرین مهره‌اش در خانهٔ شروع)", "opp.pins_the_mother": "حریف مهرهٔ مادر تو را حبس می‌کند (آخرین مهره‌ات در خانهٔ شروع)",
            "you.wins_by_mother_pin": "با حبس مهرهٔ مادر ۲ امتیاز می‌بری", "opp.wins_by_mother_pin": "حریف با حبس مهرهٔ مادر ۲ امتیاز می‌برد",
            "you.wins_2_points": "۲ امتیاز می‌بری", "opp.wins_2_points": "حریف ۲ امتیاز می‌برد",
            "draw_reached": "هر دو مهرهٔ مادر حبس می‌شوند و بازی مساوی می‌شود",
            "you.hits_a_checker": "یک مهره را می‌زنی", "opp.hits_a_checker": "حریف یکی از مهره‌هایت را می‌زند",
            "you.hits_2plus_in_one_turn": "در یک نوبت دو مهره را می‌زنی", "opp.hits_2plus_in_one_turn": "حریف در یک نوبت دو مهره‌ات را می‌زند",
            "you.gets_hit": "یکی از مهره‌هایت زده می‌شود", "opp.gets_hit": "یکی از مهره‌های حریف زده می‌شود",
            "you.dances_on_the_bar": "نمی‌توانی از بار وارد شوی", "opp.dances_on_the_bar": "حریف نمی‌تواند از بار وارد شود",
            "you.closes_out": "حریف را بیرون نگه می‌داری (هر شش خانهٔ خانه‌ات بسته است و او روی بار است)", "opp.closes_out": "حریف تو را بیرون نگه می‌دارد (هر شش خانهٔ خانه‌اش بسته است و تو روی بار هستی)",
            "you.escapes_back_checkers": "آخرین مهرهٔ عقبی‌ات از خانهٔ حریف فرار می‌کند", "opp.escapes_back_checkers": "آخرین مهرهٔ عقبی حریف از خانهٔ تو فرار می‌کند",
            "you.is_on_the_bar_at_horizon": "هنوز یک مهره روی بار داری", "opp.is_on_the_bar_at_horizon": "حریف هنوز یک مهره روی بار دارد",
            "race_reached": "بازی به مسابقهٔ سرعت تبدیل می‌شود",
        ],
    ]
}
