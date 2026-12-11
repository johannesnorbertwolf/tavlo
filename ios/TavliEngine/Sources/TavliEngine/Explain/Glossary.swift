import Foundation

/// #348 — the glossary behind the tappable terms in the explanation texts.
///
/// Two kinds of terms:
/// - **rule words** (pin, point, lone checker, wall, start point, start lock, mars, home
///   board, bearing off; Portes: hit, bar): short hand-written definitions in the five app languages, with the
///   surface forms the explanation texts really use (verb forms, compounds, the way Greek and
///   Persian say them);
/// - **concepts** the computer names (`ExplainerVocabulary`, both variants): the concept's own
///   one-line summary and example, matched by its name or beginner-friendly name.
///
/// `matches(in:terms:)` finds the terms in a rendered sentence (longest match first, no
/// overlaps); the drill turns those into subtle links with a popover, and the Help glossary
/// page lists the same terms.
public struct GlossaryTerm: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case rule, concept }

    public let id: String
    public let kind: Kind
    /// The term as the glossary page and the popover title show it.
    public let title: String
    /// One or two sentences.
    public let definition: String
    /// A short example (concepts only).
    public let example: String?
    /// Regular expressions (case-insensitive, matched on word boundaries) for the term's
    /// surface forms in the explanation texts.
    let patterns: [String]

    public static func == (a: GlossaryTerm, b: GlossaryTerm) -> Bool { a.id == b.id && a.title == b.title }
}

public enum Glossary {
    public static let languages = ExplanationText.languages

    /// A found term inside a text.
    public struct Match: Equatable {
        public let range: Range<String.Index>
        public let term: GlossaryTerm
    }

    // MARK: Lookup

    /// The rule words in `language` (falls back to English).
    public static func ruleTerms(language: String) -> [GlossaryTerm] {
        let lang = languages.contains(language) ? language : "en"
        return rules.map { r in
            GlossaryTerm(id: "rule." + r.id, kind: .rule, title: r.titles[lang] ?? r.titles["en"]!,
                         definition: r.definitions[lang] ?? r.definitions["en"]!, example: nil,
                         patterns: r.patterns[lang] ?? [])
        }
    }

    /// The concepts of `vocabulary` as terms: the plain name when there is one (else the
    /// name), the summary, the example. Matched by either name.
    public static func conceptTerms(_ vocabulary: ExplainerVocabulary, language: String) -> [GlossaryTerm] {
        let lang = languages.contains(language) ? language : "en"
        return vocabulary.concepts.compactMap { c in
            let summary = c.summary(lang)
            guard !summary.isEmpty else { return nil }
            var names = [c.name(lang)]
            if let plain = c.plainName(lang) { names.append(plain) }
            let patterns = names.filter { $0.count >= 6 }.map { NSRegularExpression.escapedPattern(for: $0) }
            return GlossaryTerm(id: "concept.\(vocabulary.variant).\(c.id)", kind: .concept,
                                title: c.plainName(lang) ?? c.name(lang), definition: summary,
                                example: c.example(lang), patterns: patterns)
        }
    }

    /// What the drill matches in a text: the rule words + the concepts of the card's variant.
    public static func terms(vocabulary: ExplainerVocabulary?, language: String) -> [GlossaryTerm] {
        ruleTerms(language: language) + (vocabulary.map { conceptTerms($0, language: language) } ?? [])
    }

    /// Every concept of every bundled variant, for the Help glossary page.
    public static func conceptTermsOfAllVariants(language: String) -> [GlossaryTerm] {
        ["plakoto", "plakoto_standard", "fevga", "portes"].compactMap { ExplainerVocabulary.bundled(variant: $0) }
            .flatMap { conceptTerms($0, language: language) }
    }

    // MARK: Matching

    /// The terms found in `text`: longest match first, never overlapping.
    public static func matches(in text: String, terms: [GlossaryTerm]) -> [Match] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var found: [(range: NSRange, term: GlossaryTerm)] = []
        for term in terms {
            for pattern in term.patterns {
                guard let re = regex(for: pattern) else { continue }
                for m in re.matches(in: text, options: [], range: whole) where m.range.length > 0 {
                    found.append((m.range, term))
                }
            }
        }
        found.sort { a, b in
            a.range.length != b.range.length ? a.range.length > b.range.length : a.range.location < b.range.location
        }
        var taken: [NSRange] = []
        var out: [Match] = []
        for f in found where !taken.contains(where: { NSIntersectionRange($0, f.range).length > 0 }) {
            guard let r = Range(f.range, in: text) else { continue }
            taken.append(f.range)
            out.append(Match(range: r, term: f.term))
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private final class RegexCache: @unchecked Sendable {
        let lock = NSLock()
        var items: [String: NSRegularExpression] = [:]
    }
    private static let cache = RegexCache()

    /// A term's pattern, wrapped so it only matches whole words.
    private static func regex(for pattern: String) -> NSRegularExpression? {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let r = cache.items[pattern] { return r }
        let wrapped = "(?<![\\p{L}\\p{M}\\p{N}])(?:" + pattern + ")(?![\\p{L}\\p{M}\\p{N}])"
        let r = try? NSRegularExpression(pattern: wrapped, options: [.caseInsensitive])
        cache.items[pattern] = r
        return r
    }

    // MARK: Rule words

    struct Rule {
        let id: String
        let titles: [String: String]
        let definitions: [String: String]
        let patterns: [String: [String]]
    }

    /// Letters + combining marks + the Persian half-space, for word endings.
    private static let w = "[\\p{L}\\p{M}\\u200c]*"
    /// Not directly after a number ("4.1 points", "3,2 Punkte"): a score, not a board point.
    private static let notScore = "(?<![\\d.,] )"

    static let rules: [Rule] = [
        Rule(
            id: "pin",
            titles: ["en": "Pin", "de": "Festsetzen", "nl": "Vastzetten", "el": "Πλάκωμα", "fa": "حبس"],
            definitions: [
                "en": "In Plakoto you pin a single enemy checker by landing on it: it stays stuck under your checker and cannot move until you leave. In standard Plakoto, pinning the opponent's last checker on its start point (the mother) can win you the game.",
                "de": "Im Plakoto setzt du einen einzelnen Stein des Gegners fest, indem du auf ihn ziehst: Er bleibt unter deinem Stein gefangen und kann sich erst bewegen, wenn du weggehst. Im Standard-Plakoto kann das Festsetzen des letzten gegnerischen Steins auf seinem Startfeld (der Mutter) die Partie entscheiden.",
                "nl": "In Plakoto zet je een losse steen van de tegenstander vast door erop te landen: hij blijft onder jouw steen vastzitten en kan pas weer bewegen als jij weggaat. In standaard Plakoto kan het vastzetten van de laatste steen van de tegenstander op zijn startpunt (de moeder) de partij beslissen.",
                "el": "Στο Πλακωτό, όταν πέσεις πάνω σε ένα μοναχό πούλι του αντιπάλου, το πλακώνεις: μένει κολλημένο κάτω από το δικό σου και δεν κουνιέται ώσπου να φύγεις. Στο κανονικό Πλακωτό, αν πλακώσεις το τελευταίο πούλι του αντιπάλου στην αρχική του θέση (τη μάνα), μπορεί να κερδίσεις την παρτίδα.",
                "fa": "در پلاکوتو اگر روی مهرهٔ تنهای حریف بنشینی، آن را حبس می‌کنی: زیر مهرهٔ تو گیر می‌افتد و تا وقتی نروی نمی‌تواند حرکت کند. در پلاکوتوی استاندارد، حبس آخرین مهرهٔ حریف در خانهٔ شروعش (مادر) می‌تواند بازی را برایت ببرد.",
            ],
            patterns: [
                "en": ["pin(?:s|ned|ning)?"],
                "de": ["fest(?:setzen|setzt|setzung|gesetzt\\p{L}*)", "setz(?:t|e|en)(?=[^.]{0,90} fest\\b)"],
                "nl": ["vast(?:zet(?:ten|ting)?|gezet\\p{L}*)", "vast te zetten", "zet(?= een steen vast)"],
                "el": ["πλ[αά]κ[ωώ]\\p{L}*"],
                "fa": ["حبس" + w],
            ]),
        Rule(
            id: "point",
            titles: ["en": "Point", "de": "Feld", "nl": "Punt", "el": "Πόρτα", "fa": "خانه"],
            definitions: [
                "en": "One of the 24 triangles of the board, counted from your side from 24 down to 1 (the numbers are engraved in the frame). Your opponent cannot land on a point you hold with two or more checkers (in Fevga one is enough).",
                "de": "Eines der 24 Dreiecke des Bretts, aus deiner Sicht von 24 bis 1 gezählt (die Zahlen sind in den Rahmen graviert). Auf ein Feld, das du mit zwei oder mehr Steinen hältst, darf der Gegner nicht ziehen (in Fevga genügt ein Stein).",
                "nl": "Een van de 24 driehoeken van het bord, vanuit jouw kant geteld van 24 tot 1 (de cijfers staan in de rand gegraveerd). Op een punt waar jij twee of meer stenen hebt, mag de tegenstander niet landen (in Fevga volstaat één steen).",
                "el": "Καθεμία από τις 24 θέσεις (τρίγωνα) του ταμπλά, αριθμημένες από το 24 ως το 1 κατά τη δική σου πορεία — οι αριθμοί είναι χαραγμένοι στο πλαίσιο. Ο αντίπαλος δεν μπορεί να παίξει σε πόρτα που κρατάς με δύο ή περισσότερα πούλια (στη Φεύγα αρκεί ένα).",
                "fa": "هر یک از ۲۴ مثلث تخته که از سمت خودت از ۲۴ تا ۱ شماره‌گذاری شده‌اند (شماره‌ها روی قاب تخته حک شده‌اند). حریف نمی‌تواند روی خانه‌ای بنشیند که تو دو مهره یا بیشتر در آن داری (در فوگا یک مهره کافی است).",
            ],
            patterns: [
                "en": [notScore + "(?<!percentage )points?"],
                "de": ["Feld(?:er|es|e)?"],
                "nl": [notScore + "punt(?:en)?"],
                "el": ["πόρτ(?:α|ας|ες|ων)", "πορτ(?:ών|ων)"],
                "fa": ["خانه" + w],
            ]),
        Rule(
            id: "blot",
            titles: ["en": "Lone checker", "de": "Einzelner Stein", "nl": "Losse steen", "el": "Μοναχό πούλι", "fa": "مهرهٔ تنها"],
            definitions: [
                "en": "A checker standing alone on its point. In Plakoto the opponent can pin it, so a lone checker is an easy target.",
                "de": "Ein Stein, der allein auf seinem Feld steht. Im Plakoto kann der Gegner ihn festsetzen, deshalb ist er ein leichtes Ziel.",
                "nl": "Een steen die alleen op zijn punt staat. In Plakoto kan de tegenstander hem vastzetten, dus het is een makkelijk doelwit.",
                "el": "Ένα πούλι που στέκεται μόνο του σε μια πόρτα. Στο Πλακωτό ο αντίπαλος μπορεί να το πλακώσει, γι' αυτό είναι εύκολος στόχος.",
                "fa": "مهره‌ای که تنها روی خانه‌اش ایستاده است. در پلاکوتو حریف می‌تواند آن را حبس کند، پس هدف آسانی است.",
            ],
            patterns: [
                "en": ["lone checkers?", "stand(?:s|ing) alone", "checkers? alone"],
                "de": ["einzeln\\p{L}* Stein\\p{L}*", "allein stehen", "(?:steht|stehen) allein"],
                "nl": ["loss?e stenen?", "alleen staan", "(?:staat|staan)(?: nu)? alleen"],
                "el": ["μοναχ\\p{L}* πούλι\\p{L}*", "μόνο του", "μόνα τους"],
                "fa": ["مهر" + w + " (?:را )?تنها" + w, "تنهاست"],
            ]),
        Rule(
            id: "prime",
            titles: ["en": "Wall (prime)", "de": "Mauer", "nl": "Muur (blokkade)", "el": "Τείχος", "fa": "دیوار"],
            definitions: [
                "en": "Several of your points side by side, a wall your opponent's checkers cannot jump over. Four in a row already stop many rolls, six in a row stop every roll.",
                "de": "Mehrere Felder nebeneinander, an denen die Steine des Gegners nicht vorbeikommen. Vier in Folge sperren schon viele Würfe, sechs in Folge sperren alle.",
                "nl": "Meerdere punten naast elkaar waar de stenen van de tegenstander niet langs komen. Vier op een rij sluiten al veel worpen af, zes op een rij sluiten alles af.",
                "el": "Πολλές πόρτες δίπλα δίπλα, ένα τείχος που τα πούλια του αντιπάλου δεν μπορούν να υπερπηδήσουν. Τέσσερις στη σειρά κλείνουν ήδη τον δρόμο σε πολλές ζαριές, έξι στη σειρά τον κλείνουν τελείως.",
                "fa": "چند خانهٔ کنار هم که دیواری می‌سازند و مهره‌های حریف نمی‌توانند از آن بپرند. چهار خانهٔ پشت‌سرهم بسیاری از تاس‌ها را می‌بندد و شش خانهٔ پشت‌سرهم راه را کاملاً می‌بندد.",
            ],
            patterns: [
                "en": ["(?:wall|block) of (?:four or more )?points", "(?:four|five|six) points in a row", "wall", "behind a block", "block(?= with)", "(?<=past the )block"],
                "de": ["Mauer(?: aus (?:vier oder mehr )?Feldern)?", "(?:vier|fünf|sechs) Felder in Folge"],
                "nl": ["blokkade(?: van (?:vier of meer )?punten)?", "muur(?: van punten)?", "(?:vier|vijf|zes) punten op een rij"],
                "el": ["τείχ(?:ος|ους)(?: (?:τεσσάρων ή περισσότερων )?πορτών)?", "(?:τέσσερις|πέντε|έξι) πόρτες στη σειρά"],
                "fa": ["دیوار" + w + "(?: از چهار خانه یا بیشتر)?", "(?:چهار|پنج|شش) خانه\\p{M}? پشت\\u200cسرهم"],
            ]),
        Rule(
            id: "start",
            titles: ["en": "Start point", "de": "Startfeld", "nl": "Startpunt", "el": "Μάνα (αρχική θέση)", "fa": "خانهٔ شروع"],
            definitions: [
                "en": "The point where all your checkers begin. In standard Plakoto, the last checker there is the mother: if your opponent pins it, you usually lose the game, worth 2 points.",
                "de": "Das Feld, auf dem alle deine Steine beginnen. Im Standard-Plakoto ist der letzte Stein dort die Mutter: Setzt der Gegner sie fest, verlierst du meist die Partie, und sie zählt 2 Punkte.",
                "nl": "Het punt waar al je stenen beginnen. In standaard Plakoto is de laatste steen daar de moeder: zet de tegenstander die vast, dan verlies je meestal de partij, die 2 punten waard is.",
                "el": "Η θέση όπου ξεκινούν όλα σου τα πούλια. Στο κανονικό Πλακωτό το τελευταίο πούλι εκεί είναι η μάνα: αν την πλακώσει ο αντίπαλος, συνήθως χάνεις την παρτίδα, που μετράει 2 πόντους.",
                "fa": "خانه‌ای که همهٔ مهره‌هایت از آنجا شروع می‌کنند. در پلاکوتوی استاندارد آخرین مهره در آن خانه «مادر» است: اگر حریف آن را حبس کند، معمولاً بازی را می‌بازی و آن بازی ۲ امتیاز دارد.",
            ],
            patterns: [
                "en": ["start(?:ing)? points?", "start checkers?", "mother checker"],
                "de": ["Startfeld(?:es|s|e)?", "Startstein(?:s|es|e)?"],
                "nl": ["startpunt(?:en)?", "startsteen(?:en)?"],
                "el": ["μάνα(?:ς)?", "αρχική(?:ς)? θέση(?:ς)?"],
                "fa": ["خانه\\p{M}? شروع" + w, "مهره\\p{M}? مادر"],
            ]),
        Rule(
            id: "startlock",
            titles: ["en": "Start lock", "de": "Startsperre", "nl": "Startslot", "el": "Κλείδωμα εκκίνησης", "fa": "قفل شروع"],
            definitions: [
                "en": "In Fevga all your checkers start on one point, and at first only one of them may run. The lock opens once a checker of yours has passed the opponent's start point; then your other checkers may leave too.",
                "de": "In Fevga starten alle deine Steine auf einem Feld, und zunächst darf nur einer von ihnen laufen. Die Sperre öffnet sich, sobald ein Stein das Startfeld des Gegners passiert hat; dann dürfen auch die anderen los.",
                "nl": "In Fevga beginnen al je stenen op één punt en mag eerst maar één steen lopen. Het slot gaat open zodra een steen van jou het startpunt van de tegenstander gepasseerd is; daarna mogen ook de andere stenen weg.",
                "el": "Στη Φεύγα όλα σου τα πούλια ξεκινούν από μία θέση και στην αρχή μπορεί να τρέξει μόνο ένα. Το κλείδωμα ανοίγει όταν ένα πούλι σου περάσει την αρχική θέση του αντιπάλου· τότε μπορούν να φύγουν και τα υπόλοιπα.",
                "fa": "در فوگا همهٔ مهره‌هایت از یک خانه شروع می‌کنند و در آغاز فقط یکی از آن‌ها می‌تواند برود. قفل وقتی باز می‌شود که یکی از مهره‌هایت از خانهٔ شروع حریف رد شود؛ بعد بقیه هم می‌توانند راه بیفتند.",
            ],
            patterns: [
                "en": ["(?:passes|past) (?:the |your )?(?:opponent's|your) start(?:ing point)?", "start lock"],
                "de": ["passiert (?:das Startfeld des Gegners|dein Startfeld)", "am Startfeld des Gegners vorbei"],
                "nl": ["passeert (?:het startpunt van de tegenstander|jouw startpunt)", "langs het startpunt van de tegenstander"],
                "el": ["περνά την αρχική (?:σου )?θέση(?: του αντιπάλου)?", "από την αρχική θέση του αντιπάλου"],
                "fa": ["از خانه\\p{M}? شروع (?:حریف|تو) رد می\\u200cشود"],
            ]),
        Rule(
            id: "mars",
            titles: ["en": "Mars (double game)", "de": "Mars (doppeltes Spiel)", "nl": "Mars (dubbel spel)", "el": "Μαρς (διπλή νίκη)", "fa": "مارس (برد دوبل)"],
            definitions: [
                "en": "A double win: you win before your opponent has borne off a single checker, and it counts two points instead of one.",
                "de": "Ein doppelter Sieg: Du gewinnst, bevor der Gegner einen einzigen Stein abgewürfelt hat, und er zählt zwei Punkte statt einem.",
                "nl": "Een dubbele winst: je wint voordat de tegenstander één steen heeft uitgespeeld, en het telt voor twee punten in plaats van één.",
                "el": "Διπλή νίκη: κερδίζεις πριν ο αντίπαλος μαζέψει έστω ένα πούλι, και μετράει δύο πόντους αντί για έναν.",
                "fa": "برد دوبل: پیش از آن‌که حریف حتی یک مهره بیرون ببرد، بازی را می‌بری و به‌جای یک امتیاز دو امتیاز می‌گیری.",
            ],
            patterns: [
                "en": ["double game", "wins? double"],
                "de": ["gewinn(?:st|t) doppelt", "Mars"],
                "nl": ["wint dubbel", "dubbele partij", "mars"],
                "el": ["κερδίζ(?:εις|ει) διπλά", "μαρς"],
                "fa": ["دوبل", "مارس"],
            ]),
        Rule(
            id: "home",
            titles: ["en": "Home board", "de": "Heimfeld", "nl": "Thuisbord", "el": "Σπίτι", "fa": "منطقهٔ خودی"],
            definitions: [
                "en": "The last six points of your path, where your checkers gather before you may bear off.",
                "de": "Die letzten sechs Felder deines Wegs, in denen sich deine Steine sammeln, bevor du abwürfeln darfst.",
                "nl": "De laatste zes punten van jouw route, waar je stenen zich verzamelen voordat je ze mag uitspelen.",
                "el": "Οι τελευταίες έξι πόρτες της διαδρομής σου, όπου μαζεύονται τα πούλια σου πριν αρχίσεις να τα βγάζεις.",
                "fa": "شش خانهٔ آخر مسیر تو که مهره‌هایت پیش از بیرون بردن در آن جمع می‌شوند.",
            ],
            patterns: [
                "en": ["home board", "home quarter"],
                "de": ["Heimfeld(?:es|s|e)?"],
                "nl": ["thuisbord(?:en)?"],
                "el": ["σπίτι(?: σου| του)?"],
                "fa": ["منطقه\\p{M}? خودی(?:\\u200cاش)?"],
            ]),
        Rule(
            id: "bearoff",
            titles: ["en": "Bearing off", "de": "Abwürfeln", "nl": "Uitspelen", "el": "Μάζεμα", "fa": "بیرون بردن"],
            definitions: [
                "en": "Taking checkers off the board. You may do this only when all your checkers are in your home board.",
                "de": "Steine vom Brett nehmen. Das ist erst erlaubt, wenn alle deine Steine im Heimfeld stehen.",
                "nl": "Stenen van het bord halen. Dat mag pas als al je stenen in je thuisbord staan.",
                "el": "Το μάζεμα είναι το βγάλσιμο των πουλιών από το ταμπλά. Επιτρέπεται μόνο όταν όλα σου τα πούλια είναι στο σπίτι σου.",
                "fa": "برداشتن مهره‌ها از روی تخته. فقط وقتی مجاز است که همهٔ مهره‌هایت در منطقهٔ خودی باشند.",
            ],
            patterns: [
                "en": ["bears? off", "bear(?:ing)? off", "borne off"],
                "de": ["abwürfeln", "würfel(?:t|st)(?= einen ersten Stein ab)"],
                "nl": ["uitspelen", "speelt(?= een eerste steen uit)"],
                "el": ["μαζεύ(?:εις|ει)(?= το πρώτο πούλι)"],
                "fa": ["بیرون می\\u200cبر" + w],
            ]),
        Rule(
            id: "hit",
            titles: ["en": "Hit", "de": "Schlagen", "nl": "Slaan", "el": "Χτύπημα", "fa": "زدن"],
            definitions: [
                "en": "In Portes you hit a lone enemy checker by landing on it: it goes to the bar and must come back in at the start of its path before that side may move anything else.",
                "de": "Im Portes schlägst du einen einzelnen Stein des Gegners, indem du auf ihn ziehst: Er kommt auf die Bar und muss am Anfang seines Wegs wieder einsteigen, bevor diese Seite etwas anderes ziehen darf.",
                "nl": "In Portes sla je een losse steen van de tegenstander door erop te landen: hij gaat naar de bar en moet aan het begin van zijn route weer inkomen voordat die kant iets anders mag zetten.",
                "el": "Στις Πόρτες, όταν πέσεις πάνω σε ένα μοναχό πούλι του αντιπάλου, το χτυπάς: βγαίνει έξω και πρέπει να ξαναμπεί στην αρχή της διαδρομής του πριν κινηθεί οτιδήποτε άλλο.",
                "fa": "در پورتس اگر روی مهرهٔ تنهای حریف بنشینی، آن را می‌زنی: به بار می‌رود و باید پیش از هر حرکت دیگری از ابتدای مسیرش دوباره وارد شود.",
            ],
            patterns: [
                "en": ["hit(?:s|ting)?"],
                "de": ["schl(?:a|ä)g(?:t|st|en)", "geschlagen"],
                "nl": ["sla(?:at|an)?", "geslagen"],
                "el": ["χτυπ\\p{L}*"],
                "fa": ["(?:می\\u200c|ب)زن" + w, "زده می\\u200cشو" + w],
            ]),
        Rule(
            id: "bar",
            titles: ["en": "Bar", "de": "Die Bar", "nl": "De bar", "el": "Έξω (μπάρα)", "fa": "بار"],
            definitions: [
                "en": "Where a hit checker waits in Portes. It must come back in first, on a point of the opponent's home board that is not blocked; if all six are blocked, you cannot move at all.",
                "de": "Dort wartet im Portes ein geschlagener Stein. Er muss zuerst wieder einsteigen, auf einem nicht gesperrten Feld im Heimfeld des Gegners; sind alle sechs gesperrt, kannst du gar nicht ziehen.",
                "nl": "Daar wacht in Portes een geslagen steen. Hij moet eerst weer inkomen, op een punt in het thuisbord van de tegenstander dat niet geblokkeerd is; zijn alle zes geblokkeerd, dan kun je helemaal niet zetten.",
                "el": "Εκεί περιμένει στις Πόρτες ένα χτυπημένο πούλι. Πρέπει πρώτα να ξαναμπεί, σε μια ελεύθερη πόρτα στο σπίτι του αντιπάλου· αν είναι πιασμένες και οι έξι, δεν μπορείς να παίξεις καθόλου.",
                "fa": "جایی که در پورتس مهرهٔ زده‌شده منتظر می‌ماند. باید اول دوباره وارد شود، روی خانه‌ای در منطقهٔ خودی حریف که بسته نیست؛ اگر هر شش خانه بسته باشند، اصلاً نمی‌توانی حرکت کنی.",
            ],
            patterns: [
                "en": ["(?:on|from|to) the bar"],
                "de": ["(?:auf|von) der Bar", "einsteigen"],
                "nl": ["(?:op|vanaf|naar) de bar", "inkomen"],
                "el": ["(?:πούλι )?έξω", "ξαναμπ\\p{L}*"],
                "fa": ["(?:روی|از) بار"],
            ]),
    ]
}
