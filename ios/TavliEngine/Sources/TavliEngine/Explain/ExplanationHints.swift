import Foundation

/// The drill's hints (#327): what is wrong with a move — **without giving the solution** —
/// and, one step further, a direction to look in. Built from the same `ExplanationPacket`
/// as `ExplanationText` (the "why", shown after the solution), but only from facts that
/// describe the explained move itself:
///
/// - `problems`: the costly part of the move, the opponent's rolls that punish it, and
///   simulated consequences that are worse than they need to be. Never the best move's
///   notation, its points, the one-checker fix (`edit`), or the best move's numbers.
/// - `nudges`: a direction derived from what the best move does better ("look for a safer
///   play", "is there a pin?", "think about building a wall"), phrased without a move.
///
/// Deterministic, in the five app languages; empty when the facts are too weak (the drill
/// then offers no hint rather than an invented one).
public enum ExplanationHints {
    public struct Hints: Equatable, Sendable {
        /// The detailed facts ("More detail"), with numbers.
        public let problems: [String]
        /// Plain directions (`ExplanationSimple.nudge`), strongest first.
        public let nudges: [String]
        /// One plain sentence — what the drill shows first (`ExplanationSimple.problem`).
        public let simpleProblem: String?
        public var isEmpty: Bool { problems.isEmpty && nudges.isEmpty && simpleProblem == nil }
    }

    /// The hints for `packet` in `language` (anything unknown → English).
    public static func hints(_ packet: ExplanationPacket, language: String) -> Hints {
        let lang = ExplanationText.languages.contains(language) ? language : "en"
        func f(_ key: String, _ args: [String: String] = [:]) -> String {
            var s = table[lang]?[key] ?? table["en"]![key]!
            for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
            return s
        }
        var problems: [String] = []
        // 1. The costly part of the explained move (its own notation only).
        if let s = packet.segments.filter({ $0.played && $0.pp >= 0.5 }).max(by: { $0.pp < $1.pp }) {
            problems.append(f("costlyPart", ["part": ExplanationText.isolate(ExplanationText.part(s), lang)]))
        }
        // 2. The opponent's rolls that punish it (only where it is worse than it needs to be).
        let worseRolls = packet.rolls.filter { $0.played > $0.best && $0.kind != "pass" }
        if let pinOn = worseRolls.first(where: { $0.kind == "pinOn" || $0.kind == "hitOn" }) {
            problems.append(f("roll_" + pinOn.kind, ["a": "\(pinOn.played)", "p": "\(pinOn.point ?? 0)"]))
        } else if let r = worseRolls.first {
            problems.append(f("roll_" + r.kind, ["a": "\(r.played)"]))
        }
        if let pass = packet.rolls.first(where: { $0.kind == "pass" && $0.played < $0.best }) {
            problems.append(f("roll_passFewer", ["a": "\(pass.played)"]))
        }
        // 3. One simulated consequence that is bad for the mover.
        for e in packet.events {
            guard let polarity = eventPolarity(e.event), let phrase = ExplanationText.eventPhrase(e.event, lang) else { continue }
            let what = phrase.what.prefix(1).uppercased() + phrase.what.dropFirst()
            let pct = ExplanationText.num(e.played * 100, 0, lang)
            let one = phrase.rounds == 1
            if polarity < 0 && e.played > e.best {
                problems.append(f(one ? "event_bad_one" : "event_bad", ["What": what, "a": pct, "r": "\(phrase.rounds)"]))
                break
            }
            if polarity > 0 && e.played < e.best && e.played >= 0.01 {
                problems.append(f(one ? "event_missed_one" : "event_missed", ["What": what, "a": pct, "r": "\(phrase.rounds)"]))
                break
            }
        }
        return Hints(problems: Array(problems.prefix(3)),
                     nudges: nudges(packet).map { ExplanationSimple.nudge($0, language: lang) },
                     simpleProblem: ExplanationSimple.problem(packet, language: lang))
    }

    /// +1: good for the mover ("you" events that help you, "opp" events that hurt them);
    /// −1: bad for the mover; nil: neutral (race).
    static func eventPolarity(_ key: String) -> Int? {
        let name = String(key.split(separator: "@")[0])
        let good: Set<String> = ["pins_a_checker", "holds_2plus_pins", "frees_a_pinned_checker",
                                 "has_all_start_checkers_moved", "builds_4prime", "builds_5prime",
                                 "makes_a_home_point", "bears_off_first_checker", "wins_by_startpin", "wins",
                                 "holds_a_pin_at_horizon", "builds_6prime", "escapes_a_prime",
                                 "unlocks_the_start", "has_5plus_points", "wins_double",
                                 "holds_a_4prime_at_horizon", "pins_the_mother", "wins_by_mother_pin", "wins_2_points",
                                 // Portes (#334)
                                 "hits_a_checker", "hits_2plus_in_one_turn", "closes_out", "escapes_back_checkers"]
        let bad: Set<String> = ["passes", "forced_to_break_a_point", "forced_to_leave_a_blot",
                                "gets_a_checker_pinned", "has_3plus_blots", "down_to_last_start_checker",
                                "is_stuck_behind_a_prime", "gets_hit", "dances_on_the_bar", "is_on_the_bar_at_horizon"]
        let side = name.hasPrefix("you_") ? 1 : name.hasPrefix("opp_") ? -1 : 0
        guard side != 0 else { return nil }
        let base = String(name.dropFirst(4))
        if good.contains(base) { return side }
        if bad.contains(base) { return -side }
        return nil
    }

    /// Nudge keys, strongest first (at most two), from what the best move does better.
    static func nudges(_ packet: ExplanationPacket) -> [String] {
        var keys: [String] = []
        func add(_ k: String) { if !keys.contains(k) { keys.append(k) } }
        // shifts in the best move's favour, by size
        var signals: [(Double, String)] = []
        for r in packet.rolls {
            let d = Double(r.played - r.best)
            switch r.kind {
            case "pin", "pinOn", "hit", "hitOn": if d >= 3 { signals.append((d / 36, "nudge_safer")) }
            case "point": if d >= 3 { signals.append((d / 36, "nudge_block")) }
            case "win": if d >= 1 { signals.append((d / 36 + 0.5, "nudge_safer")) }
            case "block": if d >= 3 { signals.append((d / 36, "nudge_escape")) }
            case "pass": if -d >= 3 { signals.append((-d / 36, "nudge_trap")) }
            default: break
            }
        }
        for e in packet.events {
            let name = String(e.event.split(separator: "@")[0])
            let better = e.best - e.played      // > 0: the best move makes it more likely
            let map: [String: (Double, String)] = [
                "you_pins_a_checker": (1, "nudge_pin"),
                "you_holds_2plus_pins": (1, "nudge_pin"),
                "you_holds_a_pin_at_horizon": (1, "nudge_keepPin"),
                "opp_frees_a_pinned_checker": (-1, "nudge_keepPin"),
                "you_builds_4prime": (1, "nudge_wall"),
                "you_builds_5prime": (1, "nudge_wall"),
                "you_makes_a_home_point": (1, "nudge_wall"),
                "you_forced_to_break_a_point": (-1, "nudge_timing"),
                "you_forced_to_leave_a_blot": (-1, "nudge_together"),
                "you_has_3plus_blots": (-1, "nudge_together"),
                "you_gets_a_checker_pinned": (-1, "nudge_safer"),
                "opp_pins_a_checker": (-1, "nudge_safer"),
                "opp_builds_4prime": (-1, "nudge_block"),
                "opp_builds_5prime": (-1, "nudge_block"),
                "opp_makes_a_home_point": (-1, "nudge_block"),
                "you_has_all_start_checkers_moved": (1, "nudge_start"),
                "opp_passes": (1, "nudge_trap"),
                "opp_forced_to_break_a_point": (1, "nudge_trap"),
                "you_builds_6prime": (1, "nudge_wall"),
                "you_has_5plus_points": (1, "nudge_wall"),
                "you_holds_a_4prime_at_horizon": (1, "nudge_wall"),
                "you_is_stuck_behind_a_prime": (-1, "nudge_escape"),
                "you_escapes_a_prime": (1, "nudge_escape"),
                "you_unlocks_the_start": (1, "nudge_unlock"),
                "opp_builds_6prime": (-1, "nudge_block"),
                "opp_holds_a_4prime_at_horizon": (-1, "nudge_block"),
                "opp_is_stuck_behind_a_prime": (1, "nudge_trap"),
                "you_pins_the_mother": (1, "nudge_pin"),
                "opp_pins_the_mother": (-1, "nudge_safer"),
                // Portes (#334)
                "you_hits_a_checker": (1, "nudge_hit"),
                "you_hits_2plus_in_one_turn": (1, "nudge_hit"),
                "opp_gets_hit": (1, "nudge_hit"),
                "you_gets_hit": (-1, "nudge_safer"),
                "opp_hits_a_checker": (-1, "nudge_safer"),
                "you_closes_out": (1, "nudge_wall"),
                "opp_dances_on_the_bar": (1, "nudge_wall"),
                "you_dances_on_the_bar": (-1, "nudge_block"),
                "opp_closes_out": (-1, "nudge_block"),
                "you_escapes_back_checkers": (1, "nudge_runBack"),
            ]
            if let (sign, key) = map[name], sign * better >= 0.05 { signals.append((sign * better, key)) }
        }
        for (_, k) in signals.sorted(by: { $0.0 > $1.0 }) { add(k) }
        return Array(keys.prefix(2))
    }

    static let table: [String: [String: String]] = [
        "en": [
            "costlyPart": "The costly part of this move is {part}.",
            "roll_pin": "After this move the opponent can pin one of your checkers with {a} of 36 rolls.",
            "roll_pinOn": "After this move the opponent can pin your checker on your {p}-point with {a} of 36 rolls.",
            "roll_hit": "After this move the opponent can hit one of your checkers with {a} of 36 rolls.",
            "roll_hitOn": "After this move the opponent can hit your checker on your {p}-point with {a} of 36 rolls.",
            "roll_point": "After this move the opponent makes a new point with {a} of 36 rolls.",
            "roll_win": "After this move the opponent can win at once with {a} of 36 rolls.",
            "roll_block": "After this move the opponent can trap more of your checkers behind a block with {a} of 36 rolls.",
            "roll_passFewer": "After this move the opponent is stuck with only {a} of 36 rolls.",
            "event_bad": "{What} in {a}% of simulated games within {r} rounds.",
            "event_bad_one": "{What} on the next turn in {a}% of simulated games.",
            "event_missed": "{What} within {r} rounds in only {a}% of simulated games — that can be better.",
            "event_missed_one": "{What} on the next turn in only {a}% of simulated games — that can be better.",
        ],
        "de": [
            "costlyPart": "Der teure Teil dieses Zuges ist {part}.",
            "roll_pin": "Nach diesem Zug kann der Gegner mit {a} von 36 Würfen einen deiner Steine festsetzen.",
            "roll_pinOn": "Nach diesem Zug kann der Gegner deinen Stein auf deinem {p}er-Feld mit {a} von 36 Würfen festsetzen.",
            "roll_hit": "Nach diesem Zug kann der Gegner mit {a} von 36 Würfen einen deiner Steine schlagen.",
            "roll_hitOn": "Nach diesem Zug kann der Gegner deinen Stein auf deinem {p}er-Feld mit {a} von 36 Würfen schlagen.",
            "roll_point": "Nach diesem Zug baut der Gegner mit {a} von 36 Würfen ein neues Feld.",
            "roll_win": "Nach diesem Zug kann der Gegner mit {a} von 36 Würfen sofort gewinnen.",
            "roll_block": "Nach diesem Zug kann der Gegner mit {a} von 36 Würfen mehr deiner Steine hinter einer Mauer einsperren.",
            "roll_passFewer": "Nach diesem Zug ist der Gegner nur mit {a} von 36 Würfen blockiert.",
            "event_bad": "{What} in {a} % der simulierten Partien innerhalb von {r} Runden.",
            "event_bad_one": "{What} im nächsten Zug in {a} % der simulierten Partien.",
            "event_missed": "{What} innerhalb von {r} Runden nur in {a} % der simulierten Partien – das geht besser.",
            "event_missed_one": "{What} im nächsten Zug nur in {a} % der simulierten Partien – das geht besser.",
        ],
        "nl": [
            "costlyPart": "Het dure deel van deze zet is {part}.",
            "roll_pin": "Na deze zet kan de tegenstander met {a} van de 36 worpen een steen van jou vastzetten.",
            "roll_pinOn": "Na deze zet kan de tegenstander je steen op jouw {p}-punt vastzetten met {a} van de 36 worpen.",
            "roll_hit": "Na deze zet kan de tegenstander een van je stenen slaan met {a} van de 36 worpen.",
            "roll_hitOn": "Na deze zet kan de tegenstander je steen op jouw {p}-punt slaan met {a} van de 36 worpen.",
            "roll_point": "Na deze zet maakt de tegenstander met {a} van de 36 worpen een nieuw punt.",
            "roll_win": "Na deze zet kan de tegenstander met {a} van de 36 worpen direct winnen.",
            "roll_block": "Na deze zet kan de tegenstander met {a} van de 36 worpen meer van je stenen achter een blokkade insluiten.",
            "roll_passFewer": "Na deze zet staat de tegenstander maar met {a} van de 36 worpen vast.",
            "event_bad": "{What} in {a}% van de gesimuleerde partijen binnen {r} rondes.",
            "event_bad_one": "{What} in de volgende beurt in {a}% van de gesimuleerde partijen.",
            "event_missed": "{What} binnen {r} rondes in maar {a}% van de gesimuleerde partijen — dat kan beter.",
            "event_missed_one": "{What} in de volgende beurt in maar {a}% van de gesimuleerde partijen — dat kan beter.",
        ],
        "el": [
            "costlyPart": "Το ακριβό κομμάτι αυτής της κίνησης είναι το {part}.",
            "roll_pin": "Μετά από αυτή την κίνηση ο αντίπαλος μπορεί να πλακώσει ένα πούλι σου με {a} από τις 36 ζαριές.",
            "roll_pinOn": "Μετά από αυτή την κίνηση ο αντίπαλος μπορεί να πλακώσει το πούλι σου στη θέση {p} με {a} από τις 36 ζαριές.",
            "roll_hit": "Μετά από αυτή την κίνηση ο αντίπαλος μπορεί να χτυπήσει ένα πούλι σου με {a} από τις 36 ζαριές.",
            "roll_hitOn": "Μετά από αυτή την κίνηση ο αντίπαλος μπορεί να χτυπήσει το πούλι σου στη θέση {p} με {a} από τις 36 ζαριές.",
            "roll_point": "Μετά από αυτή την κίνηση ο αντίπαλος πιάνει νέα πόρτα με {a} από τις 36 ζαριές.",
            "roll_win": "Μετά από αυτή την κίνηση ο αντίπαλος μπορεί να κερδίσει αμέσως με {a} από τις 36 ζαριές.",
            "roll_block": "Μετά από αυτή την κίνηση ο αντίπαλος μπορεί να εγκλωβίσει περισσότερα πούλια σου πίσω από τείχος με {a} από τις 36 ζαριές.",
            "roll_passFewer": "Μετά από αυτή την κίνηση ο αντίπαλος μένει κολλημένος μόνο με {a} από τις 36 ζαριές.",
            "event_bad": "{What} στο {a}% των προσομοιωμένων παρτίδων μέσα σε {r} γύρους.",
            "event_bad_one": "{What} στον επόμενο γύρο στο {a}% των προσομοιωμένων παρτίδων.",
            "event_missed": "{What} μέσα σε {r} γύρους μόνο στο {a}% των προσομοιωμένων παρτίδων — γίνεται καλύτερα.",
            "event_missed_one": "{What} στον επόμενο γύρο μόνο στο {a}% των προσομοιωμένων παρτίδων — γίνεται καλύτερα.",
        ],
        "fa": [
            "costlyPart": "بخش پرهزینهٔ این حرکت {part} است.",
            "roll_pin": "پس از این حرکت حریف با {a} تاس از ۳۶ می‌تواند یکی از مهره‌هایت را حبس کند.",
            "roll_pinOn": "پس از این حرکت حریف با {a} تاس از ۳۶ می‌تواند مهره‌ات را در خانهٔ {p} حبس کند.",
            "roll_hit": "پس از این حرکت حریف با {a} تاس از ۳۶ می‌تواند یکی از مهره‌هایت را بزند.",
            "roll_hitOn": "پس از این حرکت حریف با {a} تاس از ۳۶ می‌تواند مهره‌ات را در خانهٔ {p} بزند.",
            "roll_point": "پس از این حرکت حریف با {a} تاس از ۳۶ خانهٔ تازه‌ای می‌بندد.",
            "roll_win": "پس از این حرکت حریف با {a} تاس از ۳۶ می‌تواند فوراً ببرد.",
            "roll_block": "پس از این حرکت حریف با {a} تاس از ۳۶ می‌تواند مهره‌های بیشتری از تو را پشت دیوار گیر بیندازد.",
            "roll_passFewer": "پس از این حرکت حریف فقط با {a} تاس از ۳۶ گیر می‌کند.",
            "event_bad": "{What} در {a}٪ بازی‌های شبیه‌سازی‌شده در {r} دور.",
            "event_bad_one": "{What} در نوبت بعد در {a}٪ بازی‌های شبیه‌سازی‌شده.",
            "event_missed": "{What} در {r} دور فقط در {a}٪ بازی‌های شبیه‌سازی‌شده — می‌شود بهتر بازی کرد.",
            "event_missed_one": "{What} در نوبت بعد فقط در {a}٪ بازی‌های شبیه‌سازی‌شده — می‌شود بهتر بازی کرد.",
        ],
    ]
}
