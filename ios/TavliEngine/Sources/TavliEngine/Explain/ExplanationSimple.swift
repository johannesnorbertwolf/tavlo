import Foundation

/// The plain-language layer of the drill explanations: the first thing a player reads,
/// written for someone who knows the rules but no strategy yet. One sentence (two at
/// most), no percentages, no "of 36 rolls", no strategy jargon (wall, prime, timing,
/// blot) and never a technical concept name: a discovered concept appears only by its
/// beginner name (`Concept.plainName`, round 2 #336). Rule words (pin, point) stay. Numbers
/// become words ("about half of their rolls"); simulated consequences become
/// comparisons ("more often"). The detailed texts (`ExplanationHints.problems`,
/// `ExplanationText`) sit behind "More detail" in the drill.
///
/// Built from the same `ExplanationPacket`, so every sentence is still a computed fact:
/// - `problem`: what is wrong with the explained move — never the solution.
/// - `nudge(key)`: the plain text of an `ExplanationHints.nudges` key.
/// - `why`: after the solution, the main reason the best move is better.
public enum ExplanationSimple {

    /// What is wrong with the explained move, in one plain sentence (nil = nothing
    /// clear enough to say).
    public static func problem(_ p: ExplanationPacket, language: String) -> String? {
        let lang = ExplanationText.languages.contains(language) ? language : "en"
        let costly = p.segments.filter { $0.played && $0.pp >= 0.5 }.max { $0.pp < $1.pp }
        let worse = p.rolls.filter { $0.played > $0.best && $0.kind != "pass" }
        // 1. The opponent can pin a checker of yours (the clearest, most concrete danger).
        if let r = worse.first(where: { $0.kind == "pinOn" }), let point = r.point, r.played - r.best >= 2 {
            let moved = p.segments.contains { $0.played && $0.to == point }
            return f(lang, moved ? "prob_pinOn_moved" : "prob_pinOn",
                     ["p": "\(point)", "rolls": rolls(r.played, lang)])
        }
        // Portes: the opponent can hit a lone checker of yours (#334).
        if let r = worse.first(where: { $0.kind == "hitOn" }), let point = r.point, r.played - r.best >= 2 {
            let moved = p.segments.contains { $0.played && $0.to == point }
            return f(lang, moved ? "prob_hitOn_moved" : "prob_hitOn",
                     ["p": "\(point)", "rolls": rolls(r.played, lang)])
        }
        if let r = worse.first(where: { $0.kind == "hit" }), r.played - r.best >= 2 {
            return f(lang, "prob_hit", ["rolls": rolls(r.played, lang)])
        }
        if let r = worse.first(where: { $0.kind == "pin" }), r.played - r.best >= 2 {
            return f(lang, "prob_pin", ["rolls": rolls(r.played, lang)])
        }
        if let r = worse.first(where: { $0.kind == "win" }) {
            return f(lang, "prob_win", ["rolls": rolls(r.played, lang)])
        }
        if let r = worse.first(where: { $0.kind == "point" }), r.played - r.best >= 3 {
            return f(lang, "prob_point")
        }
        if let r = worse.first(where: { $0.kind == "block" }), r.played - r.best >= 3 {
            return f(lang, "prob_block")
        }
        // 2. A simulated consequence that is worse for you, as a comparison.
        for e in p.events {
            let name = String(e.event.split(separator: "@")[0])
            if let key = eventProblem[name], e.played > e.best { return f(lang, key) }
            if let key = eventMissed[name], e.played < e.best { return f(lang, key) }
        }
        // 3. Only the costly part of the move is known.
        if let s = costly {
            return f(lang, "prob_part", ["part": ExplanationText.isolate(ExplanationText.part(s), lang)])
        }
        return nil
    }

    /// The plain text of a nudge key from `ExplanationHints.nudges`.
    public static func nudge(_ key: String, language: String) -> String {
        f(ExplanationText.languages.contains(language) ? language : "en", key)
    }

    /// After the solution: the main reason the best move is better, in one or two plain
    /// sentences (nil = nothing clear enough to say).
    /// With `vocabulary`, a concept that carries a large part of the gap in favour of the
    /// best move is added by its plain name ("The computer's key idea here: …").
    public static func why(_ p: ExplanationPacket, vocabulary: ExplainerVocabulary? = nil,
                           language: String) -> String? {
        let lang = ExplanationText.languages.contains(language) ? language : "en"
        let idea = keyConcept(p, vocabulary).flatMap { $0.plainName(lang) }
            .map { f(lang, "why_concept", ["name": $0]) }
        guard let base = whyBase(p, lang) else { return idea }
        return idea.map { base + " " + $0 } ?? base
    }

    /// The named reason that carries the most of the gap for the best move, if it carries
    /// enough (>= 1pp and >= a quarter of the net's own gap) and has a plain name.
    public static func keyConcept(_ p: ExplanationPacket, _ vocabulary: ExplainerVocabulary?) -> ExplainerVocabulary.Concept? {
        guard let voc = vocabulary else { return nil }
        let need = max(1.0, 0.25 * abs(p.staticPP))
        return p.reasons.filter { $0.pp >= need }.sorted { $0.pp > $1.pp }
            .lazy.compactMap { voc.byUnit[$0.unit] }.first { $0.plainName("en") != nil }
    }

    static func whyBase(_ p: ExplanationPacket, _ lang: String) -> String? {
        guard let theme = ExplanationHints.nudges(p).first else {
            if let s = p.segments.first, abs(s.pp) >= 0.5 {
                return f(lang, s.played ? "why_partPlayed" : "why_partBest",
                         ["part": ExplanationText.isolate(ExplanationText.part(s), lang)])
            }
            return nil
        }
        let portes = p.vocabulary.hasPrefix("portes")
        var out = f(lang, "why_" + theme.dropFirst("nudge_".count) + (portes && theme == "nudge_safer" ? "Hit" : ""))
        // A concrete comparison for the most common case: how often you can be pinned (Portes: hit).
        if theme == "nudge_safer",
           let r = p.rolls.filter({ ["pin", "pinOn", "hit", "hitOn"].contains($0.kind) && $0.played - $0.best >= 3 })
               .max(by: { $0.played - $0.best < $1.played - $1.best }) {
            let k = portes ? "why_hitRolls" : "why_pinRolls"
            out += " " + f(lang, r.best == 0 ? k + "_none" : k,
                           ["a": rolls(r.played, lang), "b": rolls(r.best, lang)])
        }
        return out
    }

    // MARK: Helpers

    /// "about half of their rolls" — a share of the 36 rolls in words.
    static func rolls(_ n: Int, _ lang: String) -> String {
        let key: String
        switch n {
        case ...0: key = "r_none"
        case 1...3: key = "r_few"
        case 4...7: key = "r_some"
        case 8...14: key = "r_third"
        case 15...22: key = "r_half"
        case 23...30: key = "r_most"
        default: key = "r_almostAll"
        }
        return f(lang, key)
    }

    static func f(_ lang: String, _ key: String, _ args: [String: String] = [:]) -> String {
        var s = table[lang]?[key] ?? table["en"]![key]!
        for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
        return s
    }

    /// Events that are bad for you when the explained move makes them more likely.
    static let eventProblem: [String: String] = [
        "you_gets_a_checker_pinned": "prob_getPinned", "opp_pins_a_checker": "prob_getPinned",
        "you_forced_to_break_a_point": "prob_break",
        "you_forced_to_leave_a_blot": "prob_alone", "you_has_3plus_blots": "prob_alone",
        "you_passes": "prob_stuck",
        "opp_builds_4prime": "prob_oppBuilds", "opp_builds_5prime": "prob_oppBuilds",
        "opp_makes_a_home_point": "prob_oppBuilds",
        "opp_frees_a_pinned_checker": "prob_oppFrees",
        "you_down_to_last_start_checker": "prob_lastStart",
        "you_is_stuck_behind_a_prime": "prob_stuckPrime",
        "opp_builds_6prime": "prob_oppBuilds", "opp_holds_a_4prime_at_horizon": "prob_oppBuilds",
        "opp_has_5plus_points": "prob_oppBuilds",
        "opp_escapes_a_prime": "prob_oppEscapes", "opp_unlocks_the_start": "prob_oppUnlocks",
        // standard Plakoto (#335)
        "opp_pins_the_mother": "prob_motherPinned", "opp_wins_by_mother_pin": "prob_motherPinned",
        // Portes (#334)
        "you_gets_hit": "prob_getHit", "opp_hits_a_checker": "prob_getHit", "opp_hits_2plus_in_one_turn": "prob_getHit",
        "you_dances_on_the_bar": "prob_dance", "you_is_on_the_bar_at_horizon": "prob_dance",
        "opp_closes_out": "prob_closedOut", "opp_wins_double": "prob_double",
        "opp_escapes_back_checkers": "prob_oppEscapes",
    ]
    /// Events that are good for you when the explained move makes them less likely.
    static let eventMissed: [String: String] = [
        "you_pins_a_checker": "prob_missPin", "you_holds_2plus_pins": "prob_missPin",
        "you_holds_a_pin_at_horizon": "prob_missKeep",
        "you_builds_4prime": "prob_missBuild", "you_builds_5prime": "prob_missBuild",
        "you_makes_a_home_point": "prob_missBuild",
        "opp_passes": "prob_missTrap", "opp_forced_to_break_a_point": "prob_missTrap",
        "you_has_all_start_checkers_moved": "prob_missStart",
        "you_builds_6prime": "prob_missBuild", "you_has_5plus_points": "prob_missBuild",
        "you_holds_a_4prime_at_horizon": "prob_missBuild",
        "you_escapes_a_prime": "prob_missEscape", "you_unlocks_the_start": "prob_missUnlock",
        "opp_is_stuck_behind_a_prime": "prob_missTrap",
        "you_pins_the_mother": "prob_missMother", "you_wins_by_mother_pin": "prob_missMother",
        // Portes (#334)
        "you_hits_a_checker": "prob_missHit", "you_hits_2plus_in_one_turn": "prob_missHit", "opp_gets_hit": "prob_missHit",
        "opp_is_on_the_bar_at_horizon": "prob_missHit",
        "you_closes_out": "prob_missCloseOut", "opp_dances_on_the_bar": "prob_missCloseOut",
        "you_escapes_back_checkers": "prob_missEscapeBack", "you_wins_double": "prob_missDouble",
    ]

    // MARK: Texts

    static let table: [String: [String: String]] = [
        "en": [
            "r_none": "none of their rolls", "r_few": "a few of their rolls", "r_some": "some of their rolls",
            "r_third": "about a third of their rolls", "r_half": "about half of their rolls",
            "r_most": "most of their rolls", "r_almostAll": "almost all of their rolls",
            "prob_pinOn_moved": "The checker you moved to point {p} now stands alone. Your opponent can pin it with {rolls}.",
            "prob_pinOn": "Your checker on point {p} stands alone. Your opponent can pin it with {rolls}.",
            "prob_pin": "This move leaves a checker alone. Your opponent can pin it with {rolls}.",
            "prob_win": "After this move your opponent can win straight away with {rolls}.",
            "prob_point": "This move makes it easy for your opponent to build a new point.",
            "prob_getPinned": "With this move your checkers get pinned more often.",
            "prob_break": "With this move you will soon have to give up one of your points.",
            "prob_alone": "With this move you will soon have more checkers standing alone.",
            "prob_stuck": "With this move you risk getting stuck with no move at all.",
            "prob_oppBuilds": "This move makes it easier for your opponent to block your way.",
            "prob_oppFrees": "This move makes it easier for your opponent to free their pinned checker.",
            "prob_lastStart": "With this move you soon have only one checker left on your starting point — an easy target.",
            "prob_motherPinned": "With this move your opponent pins your mother (your last checker on the start point) more often — that can cost 2 points.",
            "prob_missMother": "This move gives up chances to pin your opponent's mother — that is worth 2 points.",
            "prob_missPin": "This move gives up chances to pin your opponent's checkers.",
            "prob_missKeep": "This move makes it easier for your opponent to escape your pin.",
            "prob_missBuild": "This move gives up chances to build your own points.",
            "prob_missTrap": "This move gives your opponent more room to move.",
            "prob_missStart": "This move leaves too many of your checkers on the starting point.",
            "prob_block": "This move lets your opponent trap your checkers behind a wall of points more often.",
            "prob_stuckPrime": "With this move more of your checkers get stuck behind your opponent's wall of points.",
            "prob_oppEscapes": "This move makes it easier for your opponent to get past your wall.",
            "prob_oppUnlocks": "This move makes it easier for your opponent to get their checkers moving.",
            "prob_missEscape": "This move makes it harder for your checkers to get past your opponent's wall.",
            "prob_missUnlock": "This move makes it harder to get your checkers moving from the start.",
            "prob_part": "The part of your move that costs the most is {part}.",
            "nudge_safer": "Try to leave fewer checkers standing alone.",
            "nudge_pin": "Can you land on one of your opponent's lone checkers and pin it?",
            "nudge_keepPin": "Don't let go of a checker you are pinning too early.",
            "nudge_wall": "Try to build points next to each other, so your opponent can't get past.",
            "nudge_timing": "Don't rush: keep some moves in reserve, so you won't have to give up your points later.",
            "nudge_together": "Keep your checkers together in pairs.",
            "nudge_block": "Make it harder for your opponent to build points.",
            "nudge_start": "Bring more checkers away from your starting point.",
            "nudge_trap": "Look for a move that leaves your opponent with nowhere to go.",
            "nudge_escape": "Watch out for your opponent's wall of points: don't walk into it, and get your checkers past it in time.",
            "nudge_unlock": "Get your first checker past your opponent's starting point, so more of your checkers can move.",
            "why_safer": "The best move leaves fewer of your checkers where your opponent can pin them.",
            "why_pin": "The best move gives you more chances to pin your opponent's checkers.",
            "why_keepPin": "The best move holds on to your pin longer.",
            "why_wall": "The best move helps you build points next to each other, which are hard for your opponent to get past.",
            "why_timing": "With the best move you won't have to give up your points so soon.",
            "why_together": "The best move keeps your checkers together, so fewer stand alone.",
            "why_block": "The best move makes it harder for your opponent to build points.",
            "why_start": "The best move gets your checkers away from the starting point sooner.",
            "why_trap": "After the best move your opponent gets stuck more often.",
            "why_escape": "The best move keeps your checkers from getting stuck behind your opponent's wall of points.",
            "why_unlock": "The best move gets your first checker past your opponent's starting point sooner, so more of your checkers can move.",
            "why_pinRolls": "After your move they can pin you with {a}, after the best move with {b}.",
            "why_pinRolls_none": "After your move they can pin you with {a}, after the best move not at all.",
            "why_partPlayed": "The main difference is your {part}: it costs the most.",
            "why_partBest": "The main difference is {part} in the best move.",
            "why_concept": "The computer's key idea here: {name}.",
            "prob_hitOn_moved": "The checker you moved to point {p} now stands alone. Your opponent can hit it with {rolls}.",
            "prob_hitOn": "Your checker on point {p} stands alone. Your opponent can hit it with {rolls}.",
            "prob_hit": "This move leaves a checker alone. Your opponent can hit it with {rolls}.",
            "prob_getHit": "With this move your checkers get hit more often.",
            "prob_dance": "With this move you are more often stuck on the bar, unable to come back in.",
            "prob_closedOut": "With this move your opponent more often closes all six home points while you are on the bar.",
            "prob_double": "With this move your opponent more often wins a double game — that costs 2 points.",
            "prob_missHit": "This move gives up chances to hit your opponent's checkers.",
            "prob_missCloseOut": "This move gives up chances to keep your opponent stuck on the bar.",
            "prob_missEscapeBack": "This move makes it harder to bring your last checkers out of your opponent's home board.",
            "prob_missDouble": "This move gives up chances to win a double game — that is worth 2 points.",
            "nudge_hit": "Can you hit one of your opponent's lone checkers?",
            "nudge_runBack": "Bring your last checkers out of your opponent's home board in time.",
            "why_hit": "The best move gives you more chances to hit your opponent's checkers.",
            "why_runBack": "The best move brings your last checkers out of your opponent's home board sooner.",
            "why_saferHit": "The best move leaves fewer of your checkers where your opponent can hit them.",
            "why_hitRolls": "After your move they can hit you with {a}, after the best move with {b}.",
            "why_hitRolls_none": "After your move they can hit you with {a}, after the best move not at all.",
        ],
        "de": [
            "r_none": "keinem Wurf", "r_few": "wenigen Würfen", "r_some": "einigen Würfen",
            "r_third": "etwa einem Drittel der Würfe", "r_half": "etwa der Hälfte der Würfe",
            "r_most": "den meisten Würfen", "r_almostAll": "fast allen Würfen",
            "prob_pinOn_moved": "Der Stein, den du auf Feld {p} gezogen hast, steht jetzt allein. Der Gegner kann ihn mit {rolls} festsetzen.",
            "prob_pinOn": "Dein Stein auf Feld {p} steht allein. Der Gegner kann ihn mit {rolls} festsetzen.",
            "prob_pin": "Dieser Zug lässt einen Stein allein stehen. Der Gegner kann ihn mit {rolls} festsetzen.",
            "prob_win": "Nach diesem Zug kann der Gegner mit {rolls} sofort gewinnen.",
            "prob_point": "Dieser Zug macht es dem Gegner leicht, ein neues Feld zu bauen.",
            "prob_getPinned": "Mit diesem Zug werden deine Steine öfter festgesetzt.",
            "prob_break": "Mit diesem Zug musst du bald eines deiner Felder aufgeben.",
            "prob_alone": "Mit diesem Zug stehen bald mehr deiner Steine allein.",
            "prob_stuck": "Mit diesem Zug riskierst du, gar nicht mehr ziehen zu können.",
            "prob_oppBuilds": "Dieser Zug macht es dem Gegner leichter, dir den Weg zu versperren.",
            "prob_oppFrees": "Dieser Zug macht es dem Gegner leichter, seinen festgesetzten Stein zu befreien.",
            "prob_lastStart": "Mit diesem Zug steht bald nur noch ein Stein auf deinem Startfeld – ein leichtes Ziel.",
            "prob_motherPinned": "Mit diesem Zug setzt der Gegner deine Mutter (deinen letzten Stein auf dem Startfeld) öfter fest – das kann 2 Punkte kosten.",
            "prob_missMother": "Mit diesem Zug verschenkst du Chancen, die Mutter des Gegners festzusetzen – das bringt 2 Punkte.",
            "prob_missPin": "Mit diesem Zug verschenkst du Chancen, Steine des Gegners festzusetzen.",
            "prob_missKeep": "Dieser Zug macht es dem Gegner leichter, sich aus deiner Festsetzung zu befreien.",
            "prob_missBuild": "Mit diesem Zug verschenkst du Chancen, eigene Felder zu bauen.",
            "prob_missTrap": "Dieser Zug lässt dem Gegner mehr Platz zum Ziehen.",
            "prob_missStart": "Dieser Zug lässt zu viele deiner Steine auf dem Startfeld.",
            "prob_block": "Dieser Zug lässt den Gegner deine Steine öfter hinter einer Mauer aus Feldern einsperren.",
            "prob_stuckPrime": "Mit diesem Zug bleiben mehr deiner Steine hinter der Mauer des Gegners stecken.",
            "prob_oppEscapes": "Dieser Zug macht es dem Gegner leichter, an deiner Mauer vorbeizukommen.",
            "prob_oppUnlocks": "Dieser Zug macht es dem Gegner leichter, seine Steine in Bewegung zu bringen.",
            "prob_missEscape": "Dieser Zug macht es deinen Steinen schwerer, an der Mauer des Gegners vorbeizukommen.",
            "prob_missUnlock": "Dieser Zug macht es schwerer, deine Steine vom Startfeld loszubekommen.",
            "prob_part": "Der schwache Teil deines Zuges ist {part}.",
            "nudge_safer": "Versuch, weniger Steine allein stehen zu lassen.",
            "nudge_pin": "Kannst du auf einem einzelnen Stein des Gegners landen und ihn festsetzen?",
            "nudge_keepPin": "Lass einen festgesetzten Stein nicht zu früh los.",
            "nudge_wall": "Versuch, Felder direkt nebeneinander zu bauen, damit der Gegner nicht vorbeikommt.",
            "nudge_timing": "Nicht hetzen: Behalte Züge in Reserve, damit du deine Felder später nicht aufgeben musst.",
            "nudge_together": "Halte deine Steine paarweise zusammen.",
            "nudge_block": "Mach es dem Gegner schwerer, Felder zu bauen.",
            "nudge_start": "Hol mehr Steine von deinem Startfeld weg.",
            "nudge_trap": "Such einen Zug, nach dem der Gegner nicht mehr weiterkommt.",
            "nudge_escape": "Achte auf die Mauer des Gegners: lauf nicht hinein und bring deine Steine rechtzeitig vorbei.",
            "nudge_unlock": "Bring deinen ersten Stein am Startfeld des Gegners vorbei, damit mehr deiner Steine ziehen dürfen.",
            "why_safer": "Beim besten Zug stehen weniger deiner Steine dort, wo der Gegner sie festsetzen kann.",
            "why_pin": "Der beste Zug gibt dir mehr Chancen, Steine des Gegners festzusetzen.",
            "why_keepPin": "Mit dem besten Zug hältst du deinen festgesetzten Stein länger fest.",
            "why_wall": "Der beste Zug hilft dir, Felder nebeneinander zu bauen, an denen der Gegner schwer vorbeikommt.",
            "why_timing": "Mit dem besten Zug musst du deine Felder nicht so bald aufgeben.",
            "why_together": "Der beste Zug hält deine Steine zusammen, sodass weniger allein stehen.",
            "why_block": "Der beste Zug macht es dem Gegner schwerer, Felder zu bauen.",
            "why_start": "Mit dem besten Zug kommen deine Steine früher vom Startfeld weg.",
            "why_trap": "Nach dem besten Zug kommt der Gegner öfter nicht weiter.",
            "why_escape": "Der beste Zug verhindert, dass deine Steine hinter der Mauer des Gegners steckenbleiben.",
            "why_unlock": "Der beste Zug bringt deinen ersten Stein früher am Startfeld des Gegners vorbei, sodass mehr deiner Steine ziehen dürfen.",
            "why_pinRolls": "Nach deinem Zug kann er dich mit {a} festsetzen, nach dem besten Zug mit {b}.",
            "why_pinRolls_none": "Nach deinem Zug kann er dich mit {a} festsetzen, nach dem besten Zug gar nicht.",
            "why_partPlayed": "Der Hauptunterschied ist dein {part}: Das kostet am meisten.",
            "why_partBest": "Der Hauptunterschied ist {part} im besten Zug.",
            "why_concept": "Die Kernidee des Computers hier: {name}.",
            "prob_hitOn_moved": "Der Stein, den du auf Feld {p} gezogen hast, steht jetzt allein. Der Gegner kann ihn mit {rolls} schlagen.",
            "prob_hitOn": "Dein Stein auf Feld {p} steht allein. Der Gegner kann ihn mit {rolls} schlagen.",
            "prob_hit": "Dieser Zug lässt einen Stein allein stehen. Der Gegner kann ihn mit {rolls} schlagen.",
            "prob_getHit": "Mit diesem Zug werden deine Steine öfter geschlagen.",
            "prob_dance": "Mit diesem Zug hängst du öfter auf der Bar fest und kommst nicht wieder hinein.",
            "prob_closedOut": "Mit diesem Zug besetzt der Gegner öfter alle sechs Felder seines Heimfelds, während du auf der Bar bist.",
            "prob_double": "Mit diesem Zug gewinnt der Gegner öfter doppelt — das kostet 2 Punkte.",
            "prob_missHit": "Dieser Zug verschenkt Chancen, Steine des Gegners zu schlagen.",
            "prob_missCloseOut": "Dieser Zug verschenkt Chancen, den Gegner auf der Bar festzuhalten.",
            "prob_missEscapeBack": "Mit diesem Zug bekommst du deine letzten Steine schwerer aus dem Heimfeld des Gegners.",
            "prob_missDouble": "Dieser Zug verschenkt Chancen auf einen doppelten Sieg — der ist 2 Punkte wert.",
            "nudge_hit": "Kannst du einen einzelnen Stein des Gegners schlagen?",
            "nudge_runBack": "Hol deine letzten Steine rechtzeitig aus dem Heimfeld des Gegners.",
            "why_hit": "Der beste Zug gibt dir mehr Chancen, Steine des Gegners zu schlagen.",
            "why_runBack": "Der beste Zug holt deine letzten Steine früher aus dem Heimfeld des Gegners.",
            "why_saferHit": "Der beste Zug lässt weniger deiner Steine dort stehen, wo der Gegner sie schlagen kann.",
            "why_hitRolls": "Nach deinem Zug kann er dich mit {a} schlagen, nach dem besten Zug mit {b}.",
            "why_hitRolls_none": "Nach deinem Zug kann er dich mit {a} schlagen, nach dem besten Zug gar nicht.",
        ],
        "nl": [
            "r_none": "geen enkele worp", "r_few": "een paar worpen", "r_some": "een aantal worpen",
            "r_third": "ongeveer een derde van de worpen", "r_half": "ongeveer de helft van de worpen",
            "r_most": "de meeste worpen", "r_almostAll": "bijna alle worpen",
            "prob_pinOn_moved": "De steen die je naar punt {p} hebt gezet, staat nu alleen. De tegenstander kan hem vastzetten met {rolls}.",
            "prob_pinOn": "Je steen op punt {p} staat alleen. De tegenstander kan hem vastzetten met {rolls}.",
            "prob_pin": "Deze zet laat een steen alleen staan. De tegenstander kan hem vastzetten met {rolls}.",
            "prob_win": "Na deze zet kan de tegenstander direct winnen met {rolls}.",
            "prob_point": "Deze zet maakt het de tegenstander makkelijk om een nieuw punt te bouwen.",
            "prob_getPinned": "Met deze zet worden je stenen vaker vastgezet.",
            "prob_break": "Met deze zet moet je binnenkort een van je punten opgeven.",
            "prob_alone": "Met deze zet staan er binnenkort meer van je stenen alleen.",
            "prob_stuck": "Met deze zet loop je het risico helemaal niet meer te kunnen spelen.",
            "prob_oppBuilds": "Deze zet maakt het de tegenstander makkelijker om je de weg te versperren.",
            "prob_oppFrees": "Deze zet maakt het de tegenstander makkelijker om zijn vastgezette steen te bevrijden.",
            "prob_lastStart": "Met deze zet staat er binnenkort nog maar één steen op je startpunt — een makkelijk doelwit.",
            "prob_motherPinned": "Met deze zet zet de tegenstander je moeder (je laatste steen op je startpunt) vaker vast — dat kan 2 punten kosten.",
            "prob_missMother": "Met deze zet laat je kansen liggen om de moeder van de tegenstander vast te zetten — dat levert 2 punten op.",
            "prob_missPin": "Met deze zet laat je kansen liggen om stenen van de tegenstander vast te zetten.",
            "prob_missKeep": "Deze zet maakt het de tegenstander makkelijker om los te komen.",
            "prob_missBuild": "Met deze zet laat je kansen liggen om eigen punten te bouwen.",
            "prob_missTrap": "Deze zet geeft de tegenstander meer ruimte om te spelen.",
            "prob_missStart": "Deze zet laat te veel van je stenen op het startpunt staan.",
            "prob_block": "Deze zet laat de tegenstander je stenen vaker opsluiten achter een muur van punten.",
            "prob_stuckPrime": "Met deze zet blijven meer van je stenen vastzitten achter de muur van de tegenstander.",
            "prob_oppEscapes": "Deze zet maakt het de tegenstander makkelijker om langs jouw muur te komen.",
            "prob_oppUnlocks": "Deze zet maakt het de tegenstander makkelijker om zijn stenen in beweging te krijgen.",
            "prob_missEscape": "Deze zet maakt het voor je stenen moeilijker om langs de muur van de tegenstander te komen.",
            "prob_missUnlock": "Deze zet maakt het moeilijker om je stenen van het startpunt los te krijgen.",
            "prob_part": "Het zwakke deel van je zet is {part}.",
            "nudge_safer": "Probeer minder stenen alleen te laten staan.",
            "nudge_pin": "Kun je op een losse steen van de tegenstander landen en hem vastzetten?",
            "nudge_keepPin": "Laat een vastgezette steen niet te vroeg los.",
            "nudge_wall": "Probeer punten naast elkaar te bouwen, zodat de tegenstander er niet langs kan.",
            "nudge_timing": "Haast je niet: houd zetten in reserve, zodat je later je punten niet hoeft op te geven.",
            "nudge_together": "Houd je stenen in paren bij elkaar.",
            "nudge_block": "Maak het de tegenstander moeilijker om punten te bouwen.",
            "nudge_start": "Haal meer stenen weg van je startpunt.",
            "nudge_trap": "Zoek een zet waarna de tegenstander nergens heen kan.",
            "nudge_escape": "Pas op voor de muur van de tegenstander: loop er niet in en breng je stenen op tijd erlangs.",
            "nudge_unlock": "Breng je eerste steen langs het startpunt van de tegenstander, zodat meer van je stenen mogen spelen.",
            "why_safer": "Bij de beste zet staan minder van je stenen waar de tegenstander ze kan vastzetten.",
            "why_pin": "De beste zet geeft je meer kansen om stenen van de tegenstander vast te zetten.",
            "why_keepPin": "Met de beste zet houd je je vastgezette steen langer vast.",
            "why_wall": "De beste zet helpt je punten naast elkaar te bouwen, waar de tegenstander moeilijk langs komt.",
            "why_timing": "Met de beste zet hoef je je punten niet zo snel op te geven.",
            "why_together": "De beste zet houdt je stenen bij elkaar, zodat er minder alleen staan.",
            "why_block": "De beste zet maakt het de tegenstander moeilijker om punten te bouwen.",
            "why_start": "Met de beste zet komen je stenen sneller weg van het startpunt.",
            "why_trap": "Na de beste zet komt de tegenstander vaker vast te staan.",
            "why_escape": "De beste zet voorkomt dat je stenen vastzitten achter de muur van de tegenstander.",
            "why_unlock": "De beste zet brengt je eerste steen eerder langs het startpunt van de tegenstander, zodat meer van je stenen mogen spelen.",
            "why_pinRolls": "Na jouw zet kan hij je vastzetten met {a}, na de beste zet met {b}.",
            "why_pinRolls_none": "Na jouw zet kan hij je vastzetten met {a}, na de beste zet helemaal niet.",
            "why_partPlayed": "Het grootste verschil is jouw {part}: dat kost het meest.",
            "why_partBest": "Het grootste verschil is {part} in de beste zet.",
            "why_concept": "Het hoofdidee van de computer hier: {name}.",
            "prob_hitOn_moved": "De steen die je naar punt {p} hebt gezet, staat nu alleen. De tegenstander kan hem slaan met {rolls}.",
            "prob_hitOn": "Je steen op punt {p} staat alleen. De tegenstander kan hem slaan met {rolls}.",
            "prob_hit": "Deze zet laat een steen alleen staan. De tegenstander kan hem slaan met {rolls}.",
            "prob_getHit": "Met deze zet worden je stenen vaker geslagen.",
            "prob_dance": "Met deze zet sta je vaker vast op de bar en kom je niet meer in.",
            "prob_closedOut": "Met deze zet bezet de tegenstander vaker alle zes punten van zijn thuisbord terwijl jij op de bar staat.",
            "prob_double": "Met deze zet wint de tegenstander vaker dubbel — dat kost 2 punten.",
            "prob_missHit": "Deze zet laat kansen liggen om stenen van de tegenstander te slaan.",
            "prob_missCloseOut": "Deze zet laat kansen liggen om de tegenstander op de bar vast te houden.",
            "prob_missEscapeBack": "Met deze zet krijg je je laatste stenen moeilijker uit het thuisbord van de tegenstander.",
            "prob_missDouble": "Deze zet laat kansen liggen om dubbel te winnen — dat is 2 punten waard.",
            "nudge_hit": "Kun je een losse steen van de tegenstander slaan?",
            "nudge_runBack": "Haal je laatste stenen op tijd uit het thuisbord van de tegenstander.",
            "why_hit": "De beste zet geeft je meer kansen om stenen van de tegenstander te slaan.",
            "why_runBack": "De beste zet haalt je laatste stenen eerder uit het thuisbord van de tegenstander.",
            "why_saferHit": "De beste zet laat minder van je stenen staan waar de tegenstander ze kan slaan.",
            "why_hitRolls": "Na jouw zet kan hij je slaan met {a}, na de beste zet met {b}.",
            "why_hitRolls_none": "Na jouw zet kan hij je slaan met {a}, na de beste zet helemaal niet.",
        ],
        "el": [
            "r_none": "καμία ζαριά", "r_few": "λίγες ζαριές", "r_some": "αρκετές ζαριές",
            "r_third": "περίπου το ένα τρίτο των ζαριών", "r_half": "περίπου τις μισές ζαριές",
            "r_most": "τις περισσότερες ζαριές", "r_almostAll": "σχεδόν όλες τις ζαριές",
            "prob_pinOn_moved": "Το πούλι που έπαιξες στη θέση {p} μένει τώρα μόνο του. Ο αντίπαλος μπορεί να το πλακώσει με {rolls}.",
            "prob_pinOn": "Το πούλι σου στη θέση {p} είναι μόνο του. Ο αντίπαλος μπορεί να το πλακώσει με {rolls}.",
            "prob_pin": "Αυτή η κίνηση αφήνει ένα πούλι μόνο του. Ο αντίπαλος μπορεί να το πλακώσει με {rolls}.",
            "prob_win": "Μετά από αυτή την κίνηση ο αντίπαλος μπορεί να κερδίσει αμέσως με {rolls}.",
            "prob_point": "Αυτή η κίνηση διευκολύνει τον αντίπαλο να πιάσει νέα πόρτα.",
            "prob_getPinned": "Με αυτή την κίνηση τα πούλια σου πλακώνονται πιο συχνά.",
            "prob_break": "Με αυτή την κίνηση σύντομα θα πρέπει να χαλάσεις μια πόρτα σου.",
            "prob_alone": "Με αυτή την κίνηση σύντομα θα έχεις περισσότερα πούλια μόνα τους.",
            "prob_stuck": "Με αυτή την κίνηση κινδυνεύεις να μη μπορείς να παίξεις καθόλου.",
            "prob_oppBuilds": "Αυτή η κίνηση διευκολύνει τον αντίπαλο να σου κλείσει τον δρόμο.",
            "prob_oppFrees": "Αυτή η κίνηση διευκολύνει τον αντίπαλο να ελευθερώσει το πλακωμένο πούλι του.",
            "prob_lastStart": "Με αυτή την κίνηση σύντομα μένει μόνο ένα πούλι στη μάνα σου — εύκολος στόχος.",
            "prob_motherPinned": "Με αυτή την κίνηση ο αντίπαλος πλακώνει πιο συχνά τη μάνα σου (το τελευταίο πούλι στην αρχική σου θέση) — αυτό μπορεί να κοστίσει 2 πόντους.",
            "prob_missMother": "Με αυτή την κίνηση χάνεις ευκαιρίες να πλακώσεις τη μάνα του αντιπάλου — αυτό αξίζει 2 πόντους.",
            "prob_missPin": "Με αυτή την κίνηση χάνεις ευκαιρίες να πλακώσεις πούλια του αντιπάλου.",
            "prob_missKeep": "Αυτή η κίνηση διευκολύνει τον αντίπαλο να ξεφύγει από το πλάκωμά σου.",
            "prob_missBuild": "Με αυτή την κίνηση χάνεις ευκαιρίες να πιάσεις δικές σου πόρτες.",
            "prob_missTrap": "Αυτή η κίνηση αφήνει στον αντίπαλο περισσότερο χώρο να παίξει.",
            "prob_missStart": "Αυτή η κίνηση αφήνει πάρα πολλά πούλια σου στη μάνα.",
            "prob_block": "Αυτή η κίνηση αφήνει τον αντίπαλο να εγκλωβίζει τα πούλια σου πιο συχνά πίσω από τείχος πορτών.",
            "prob_stuckPrime": "Με αυτή την κίνηση περισσότερα πούλια σου κολλάνε πίσω από το τείχος του αντιπάλου.",
            "prob_oppEscapes": "Αυτή η κίνηση διευκολύνει τον αντίπαλο να περάσει το τείχος σου.",
            "prob_oppUnlocks": "Αυτή η κίνηση διευκολύνει τον αντίπαλο να κινήσει τα πούλια του.",
            "prob_missEscape": "Αυτή η κίνηση δυσκολεύει τα πούλια σου να περάσουν το τείχος του αντιπάλου.",
            "prob_missUnlock": "Αυτή η κίνηση δυσκολεύει να ξεκινήσουν τα πούλια σου από την αρχική θέση.",
            "prob_part": "Το αδύναμο κομμάτι της κίνησής σου είναι το {part}.",
            "nudge_safer": "Προσπάθησε να αφήσεις λιγότερα πούλια μόνα τους.",
            "nudge_pin": "Μπορείς να πέσεις πάνω σε ένα μοναχό πούλι του αντιπάλου και να το πλακώσεις;",
            "nudge_keepPin": "Μην αφήσεις πολύ νωρίς ένα πούλι που πλακώνεις.",
            "nudge_wall": "Προσπάθησε να πιάσεις πόρτες τη μία δίπλα στην άλλη, για να μην περνά ο αντίπαλος.",
            "nudge_timing": "Μη βιάζεσαι: κράτα κινήσεις σε εφεδρεία, για να μη χαλάσεις τις πόρτες σου αργότερα.",
            "nudge_together": "Κράτα τα πούλια σου μαζί, ανά δύο.",
            "nudge_block": "Δυσκόλεψε τον αντίπαλο να πιάνει πόρτες.",
            "nudge_start": "Βγάλε περισσότερα πούλια από τη μάνα σου.",
            "nudge_trap": "Ψάξε κίνηση που αφήνει τον αντίπαλο χωρίς διέξοδο.",
            "nudge_escape": "Πρόσεξε το τείχος του αντιπάλου: μην μπεις μέσα του και πέρασε τα πούλια σου εγκαίρως.",
            "nudge_unlock": "Πέρασε το πρώτο σου πούλι από την αρχική θέση του αντιπάλου, για να μπορούν να παίξουν κι άλλα πούλια σου.",
            "why_safer": "Με την καλύτερη κίνηση λιγότερα πούλια σου μένουν εκεί όπου μπορεί να τα πλακώσει ο αντίπαλος.",
            "why_pin": "Η καλύτερη κίνηση σου δίνει περισσότερες ευκαιρίες να πλακώσεις πούλια του αντιπάλου.",
            "why_keepPin": "Με την καλύτερη κίνηση κρατάς το πλάκωμά σου περισσότερο.",
            "why_wall": "Η καλύτερη κίνηση σε βοηθά να πιάσεις πόρτες τη μία δίπλα στην άλλη, που ο αντίπαλος περνά δύσκολα.",
            "why_timing": "Με την καλύτερη κίνηση δεν θα χρειαστεί να χαλάσεις τις πόρτες σου τόσο σύντομα.",
            "why_together": "Η καλύτερη κίνηση κρατά τα πούλια σου μαζί, ώστε λιγότερα να μένουν μόνα τους.",
            "why_block": "Η καλύτερη κίνηση δυσκολεύει τον αντίπαλο να πιάνει πόρτες.",
            "why_start": "Με την καλύτερη κίνηση τα πούλια σου φεύγουν νωρίτερα από τη μάνα.",
            "why_trap": "Μετά την καλύτερη κίνηση ο αντίπαλος κολλάει πιο συχνά.",
            "why_escape": "Η καλύτερη κίνηση αποτρέπει να κολλήσουν τα πούλια σου πίσω από το τείχος του αντιπάλου.",
            "why_unlock": "Η καλύτερη κίνηση περνά νωρίτερα το πρώτο σου πούλι από την αρχική θέση του αντιπάλου, ώστε να παίζουν κι άλλα πούλια σου.",
            "why_pinRolls": "Μετά την κίνησή σου μπορεί να σε πλακώσει με {a}, μετά την καλύτερη κίνηση με {b}.",
            "why_pinRolls_none": "Μετά την κίνησή σου μπορεί να σε πλακώσει με {a}, μετά την καλύτερη κίνηση καθόλου.",
            "why_partPlayed": "Η κύρια διαφορά είναι το δικό σου {part}: αυτό κοστίζει περισσότερο.",
            "why_partBest": "Η κύρια διαφορά είναι το {part} της καλύτερης κίνησης.",
            "why_concept": "Η βασική ιδέα του υπολογιστή εδώ: {name}.",
            "prob_hitOn_moved": "Το πούλι που έπαιξες στη θέση {p} μένει τώρα μόνο του. Ο αντίπαλος μπορεί να το χτυπήσει με {rolls}.",
            "prob_hitOn": "Το πούλι σου στη θέση {p} είναι μόνο του. Ο αντίπαλος μπορεί να το χτυπήσει με {rolls}.",
            "prob_hit": "Αυτή η κίνηση αφήνει ένα πούλι μόνο του. Ο αντίπαλος μπορεί να το χτυπήσει με {rolls}.",
            "prob_getHit": "Με αυτή την κίνηση τα πούλια σου χτυπιούνται πιο συχνά.",
            "prob_dance": "Με αυτή την κίνηση μένεις πιο συχνά με πούλι έξω χωρίς να μπορείς να ξαναμπείς.",
            "prob_closedOut": "Με αυτή την κίνηση ο αντίπαλος κλείνει πιο συχνά και τις έξι θέσεις του σπιτιού του ενώ έχεις πούλι έξω.",
            "prob_double": "Με αυτή την κίνηση ο αντίπαλος κερδίζει πιο συχνά διπλά — αυτό κοστίζει 2 πόντους.",
            "prob_missHit": "Αυτή η κίνηση χάνει ευκαιρίες να χτυπήσεις πούλια του αντιπάλου.",
            "prob_missCloseOut": "Αυτή η κίνηση χάνει ευκαιρίες να κρατήσεις τον αντίπαλο έξω.",
            "prob_missEscapeBack": "Με αυτή την κίνηση βγάζεις πιο δύσκολα τα τελευταία σου πούλια από το σπίτι του αντιπάλου.",
            "prob_missDouble": "Αυτή η κίνηση χάνει ευκαιρίες για διπλή νίκη — αυτή αξίζει 2 πόντους.",
            "nudge_hit": "Μπορείς να χτυπήσεις ένα μοναχό πούλι του αντιπάλου;",
            "nudge_runBack": "Βγάλε έγκαιρα τα τελευταία σου πούλια από το σπίτι του αντιπάλου.",
            "why_hit": "Η καλύτερη κίνηση σου δίνει περισσότερες ευκαιρίες να χτυπήσεις πούλια του αντιπάλου.",
            "why_runBack": "Η καλύτερη κίνηση βγάζει νωρίτερα τα τελευταία σου πούλια από το σπίτι του αντιπάλου.",
            "why_saferHit": "Η καλύτερη κίνηση αφήνει λιγότερα πούλια σου εκεί όπου ο αντίπαλος μπορεί να τα χτυπήσει.",
            "why_hitRolls": "Μετά την κίνησή σου μπορεί να σε χτυπήσει με {a}, μετά την καλύτερη κίνηση με {b}.",
            "why_hitRolls_none": "Μετά την κίνησή σου μπορεί να σε χτυπήσει με {a}, μετά την καλύτερη κίνηση καθόλου.",
        ],
        "fa": [
            "r_none": "هیچ تاسی", "r_few": "چند تاس", "r_some": "تعدادی از تاس‌ها",
            "r_third": "حدود یک‌سوم تاس‌ها", "r_half": "حدود نیمی از تاس‌ها",
            "r_most": "بیشتر تاس‌ها", "r_almostAll": "تقریباً همهٔ تاس‌ها",
            "prob_pinOn_moved": "مهره‌ای که به خانهٔ {p} بردی حالا تنهاست. حریف با {rolls} می‌تواند آن را حبس کند.",
            "prob_pinOn": "مهره‌ات در خانهٔ {p} تنهاست. حریف با {rolls} می‌تواند آن را حبس کند.",
            "prob_pin": "این حرکت یک مهره را تنها می‌گذارد. حریف با {rolls} می‌تواند آن را حبس کند.",
            "prob_win": "پس از این حرکت حریف با {rolls} می‌تواند فوراً ببرد.",
            "prob_point": "این حرکت بستن خانهٔ تازه را برای حریف آسان می‌کند.",
            "prob_getPinned": "با این حرکت مهره‌هایت بیشتر حبس می‌شوند.",
            "prob_break": "با این حرکت به‌زودی مجبور می‌شوی یکی از خانه‌هایت را باز کنی.",
            "prob_alone": "با این حرکت به‌زودی مهره‌های تنهای بیشتری خواهی داشت.",
            "prob_stuck": "با این حرکت ممکن است اصلاً نتوانی حرکت کنی.",
            "prob_oppBuilds": "این حرکت بستن راهت را برای حریف آسان‌تر می‌کند.",
            "prob_oppFrees": "این حرکت آزاد کردن مهرهٔ حبس‌شدهٔ حریف را آسان‌تر می‌کند.",
            "prob_lastStart": "با این حرکت به‌زودی فقط یک مهره در خانهٔ شروعت می‌ماند — هدفی آسان.",
            "prob_motherPinned": "با این حرکت حریف بیشتر مهرهٔ مادرت (آخرین مهره‌ات در خانهٔ شروع) را حبس می‌کند — این می‌تواند ۲ امتیاز خرج داشته باشد.",
            "prob_missMother": "با این حرکت فرصت حبس کردن مهرهٔ مادر حریف را از دست می‌دهی — این ۲ امتیاز ارزش دارد.",
            "prob_missPin": "با این حرکت فرصت حبس کردن مهره‌های حریف را از دست می‌دهی.",
            "prob_missKeep": "این حرکت فرار از حبس تو را برای حریف آسان‌تر می‌کند.",
            "prob_missBuild": "با این حرکت فرصت بستن خانه‌های خودت را از دست می‌دهی.",
            "prob_missTrap": "این حرکت به حریف جای بیشتری برای حرکت می‌دهد.",
            "prob_missStart": "این حرکت مهره‌های زیادی را در خانهٔ شروع نگه می‌دارد.",
            "prob_block": "این حرکت به حریف اجازه می‌دهد مهره‌هایت را بیشتر پشت دیواری از خانه‌ها گیر بیندازد.",
            "prob_stuckPrime": "با این حرکت مهره‌های بیشتری از تو پشت دیوار حریف گیر می‌کنند.",
            "prob_oppEscapes": "این حرکت رد شدن از دیوار تو را برای حریف آسان‌تر می‌کند.",
            "prob_oppUnlocks": "این حرکت راه انداختن مهره‌ها را برای حریف آسان‌تر می‌کند.",
            "prob_missEscape": "این حرکت رد شدن مهره‌هایت از دیوار حریف را سخت‌تر می‌کند.",
            "prob_missUnlock": "این حرکت راه انداختن مهره‌هایت از خانهٔ شروع را سخت‌تر می‌کند.",
            "prob_part": "بخش ضعیف حرکتت {part} است.",
            "nudge_safer": "سعی کن مهره‌های کمتری را تنها بگذاری.",
            "nudge_pin": "آیا می‌توانی روی یک مهرهٔ تنهای حریف بنشینی و آن را حبس کنی؟",
            "nudge_keepPin": "مهره‌ای را که حبس کرده‌ای زود رها نکن.",
            "nudge_wall": "سعی کن خانه‌ها را کنار هم ببندی تا حریف نتواند رد شود.",
            "nudge_timing": "عجله نکن: حرکت‌هایی ذخیره نگه دار تا بعداً مجبور نشوی خانه‌هایت را باز کنی.",
            "nudge_together": "مهره‌هایت را دوتایی کنار هم نگه دار.",
            "nudge_block": "بستن خانه را برای حریف سخت‌تر کن.",
            "nudge_start": "مهره‌های بیشتری را از خانهٔ شروع بیرون بیاور.",
            "nudge_trap": "دنبال حرکتی باش که حریف را بی‌راه بگذارد.",
            "nudge_escape": "مواظب دیوار حریف باش: واردش نشو و مهره‌هایت را به‌موقع از آن رد کن.",
            "nudge_unlock": "اولین مهره‌ات را از خانهٔ شروع حریف رد کن تا مهره‌های بیشتری بتوانند حرکت کنند.",
            "why_safer": "با بهترین حرکت مهره‌های کمتری از تو جایی می‌مانند که حریف بتواند حبسشان کند.",
            "why_pin": "بهترین حرکت فرصت بیشتری برای حبس کردن مهره‌های حریف به تو می‌دهد.",
            "why_keepPin": "با بهترین حرکت حبست را بیشتر نگه می‌داری.",
            "why_wall": "بهترین حرکت کمکت می‌کند خانه‌ها را کنار هم ببندی تا حریف به‌سختی رد شود.",
            "why_timing": "با بهترین حرکت لازم نیست به این زودی خانه‌هایت را باز کنی.",
            "why_together": "بهترین حرکت مهره‌هایت را کنار هم نگه می‌دارد تا کمتر تنها بمانند.",
            "why_block": "بهترین حرکت بستن خانه را برای حریف سخت‌تر می‌کند.",
            "why_start": "با بهترین حرکت مهره‌هایت زودتر از خانهٔ شروع بیرون می‌آیند.",
            "why_trap": "پس از بهترین حرکت حریف بیشتر گیر می‌کند.",
            "why_escape": "بهترین حرکت نمی‌گذارد مهره‌هایت پشت دیوار حریف گیر کنند.",
            "why_unlock": "بهترین حرکت اولین مهره‌ات را زودتر از خانهٔ شروع حریف رد می‌کند تا مهره‌های بیشتری بتوانند حرکت کنند.",
            "why_pinRolls": "پس از حرکت تو حریف با {a} می‌تواند حبست کند، پس از بهترین حرکت با {b}.",
            "why_pinRolls_none": "پس از حرکت تو حریف با {a} می‌تواند حبست کند، پس از بهترین حرکت اصلاً نه.",
            "why_partPlayed": "تفاوت اصلی {part} توست: بیشترین هزینه را دارد.",
            "why_partBest": "تفاوت اصلی {part} در بهترین حرکت است.",
            "why_concept": "ایدهٔ اصلی کامپیوتر اینجا: {name}.",
            "prob_hitOn_moved": "مهره‌ای که به خانهٔ {p} بردی حالا تنهاست. حریف با {rolls} می‌تواند آن را بزند.",
            "prob_hitOn": "مهره‌ات در خانهٔ {p} تنهاست. حریف با {rolls} می‌تواند آن را بزند.",
            "prob_hit": "این حرکت یک مهره را تنها می‌گذارد. حریف با {rolls} می‌تواند آن را بزند.",
            "prob_getHit": "با این حرکت مهره‌هایت بیشتر زده می‌شوند.",
            "prob_dance": "با این حرکت بیشتر روی بار گیر می‌افتی و نمی‌توانی وارد شوی.",
            "prob_closedOut": "با این حرکت حریف بیشتر هر شش خانهٔ خانه‌اش را می‌بندد، وقتی تو روی بار هستی.",
            "prob_double": "با این حرکت حریف بیشتر دوبل می‌برد — این ۲ امتیاز هزینه دارد.",
            "prob_missHit": "این حرکت فرصت زدن مهره‌های حریف را از دست می‌دهد.",
            "prob_missCloseOut": "این حرکت فرصت نگه داشتن حریف روی بار را از دست می‌دهد.",
            "prob_missEscapeBack": "با این حرکت بیرون آوردن آخرین مهره‌هایت از خانهٔ حریف سخت‌تر می‌شود.",
            "prob_missDouble": "این حرکت فرصت بردن دوبل را از دست می‌دهد — که ۲ امتیاز ارزش دارد.",
            "nudge_hit": "می‌توانی یکی از مهره‌های تنهای حریف را بزنی؟",
            "nudge_runBack": "آخرین مهره‌هایت را به‌موقع از خانهٔ حریف بیرون بیاور.",
            "why_hit": "بهترین حرکت فرصت بیشتری برای زدن مهره‌های حریف به تو می‌دهد.",
            "why_runBack": "بهترین حرکت آخرین مهره‌هایت را زودتر از خانهٔ حریف بیرون می‌آورد.",
            "why_saferHit": "بهترین حرکت مهره‌های کمتری از تو را جایی می‌گذارد که حریف بتواند آن‌ها را بزند.",
            "why_hitRolls": "پس از حرکت تو حریف با {a} می‌تواند تو را بزند، پس از بهترین حرکت با {b}.",
            "why_hitRolls_none": "پس از حرکت تو حریف با {a} می‌تواند تو را بزند، پس از بهترین حرکت اصلاً نه.",
        ],
    ]
}
