import SwiftUI
import TavliEngine

/// #348 — tappable terms in the explanation texts, and the Glossary page.
///
/// `LinkedExplanationText` shows a sentence from the explainer with every glossary term in it
/// (`Glossary.matches`) as a subtle link — tinted, dotted underline, no info buttons. Tapping
/// one calls `onTerm`, and the card shows `GlossaryPopover` (a 1–2 sentence definition, plus the
/// example for the computer's concepts). Pure presentation: all matching lives in the engine.
struct LinkedExplanationText: View {
    let text: String
    let terms: [GlossaryTerm]
    let onTerm: (GlossaryTerm) -> Void

    private static let scheme = "tavtav-term"

    private var matches: [Glossary.Match] { Glossary.matches(in: text, terms: terms) }

    var body: some View {
        let found = matches
        Text(attributed(found))
            // Roomier lines make each link a taller target (a link's hit box is its line).
            .lineSpacing(5)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == Self.scheme, let i = url.host.flatMap({ Int($0) }),
                      found.indices.contains(i) else { return .systemAction }
                onTerm(found[i].term)
                return .handled
            })
            // VoiceOver: the sentence, then one action per term — activating it opens the
            // definition (the popover is read out when it appears).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(text))
            .modifier(TermActions(found: found, onTerm: onTerm))
    }

    private func attributed(_ found: [Glossary.Match]) -> AttributedString {
        var out = AttributedString(text)
        for (i, m) in found.enumerated() {
            guard let lower = AttributedString.Index(m.range.lowerBound, within: out),
                  let upper = AttributedString.Index(m.range.upperBound, within: out) else { continue }
            let r = lower..<upper
            out[r].link = URL(string: "\(Self.scheme)://\(i)")
            out[r].foregroundColor = CaramelPalette.termLink
            out[r].underlineStyle = Text.LineStyle(pattern: .dot, color: CaramelPalette.termLink)
        }
        return out
    }

    /// One VoiceOver action per found term (named by the term), none when there are none.
    private struct TermActions: ViewModifier {
        let found: [Glossary.Match]
        let onTerm: (GlossaryTerm) -> Void
        func body(content: Content) -> some View {
            var view = AnyView(content)
            var seen = Set<String>()
            for m in found where seen.insert(m.term.id).inserted {
                view = AnyView(view.accessibilityAction(named: Text(verbatim: m.term.title)) { onTerm(m.term) })
            }
            return view
        }
    }
}

extension CaramelPalette {
    /// The term links in explanation texts (#348): a warm caramel, readable on the card.
    static let termLink = Color(light: 0x8a5614, dark: 0xeab36a)
}

/// The popover behind a tapped term: its title, the 1–2 sentence definition, and — for the
/// computer's concepts — a short example. Stays a popover on the phone too.
struct GlossaryPopover: View {
    let term: GlossaryTerm

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: term.title)
                .font(ChromeType.body.weight(.semibold))
                .foregroundStyle(ChromeTheme.ink)
            Text(verbatim: term.definition)
                .font(ChromeType.callout)
                .foregroundStyle(ChromeTheme.ink)
            if let example = term.example, !example.isEmpty {
                Text(verbatim: example)
                    .font(ChromeType.caption)
                    .foregroundStyle(ChromeKit.inkSecondary)
            }
        }
        // A fixed width and the full height of the wrapped text: a popover otherwise sizes
        // itself to one line and clips the definition.
        .frame(width: 290, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .padding(16)
        .presentationCompactAdaptation(.popover)
        .accessibilityElement(children: .combine)
    }
}

/// The app language for explanation texts and the glossary (the five app languages; else English).
enum ExplainLanguage {
    static var current: String {
        let code = String((Bundle.main.preferredLocalizations.first ?? "en").prefix(2))
        return Glossary.languages.contains(code) ? code : "en"
    }
}

// MARK: - Glossary page (Help)

/// Help → Glossary: every term in the current language — the rule words, then the ideas the
/// computer talks about in the drill.
struct GlossaryView: View {
    @Environment(\.dismiss) private var dismiss

    private let language = ExplainLanguage.current
    private let rules: [GlossaryTerm]
    private let concepts: [GlossaryTerm]

    init() {
        let language = ExplainLanguage.current
        rules = Glossary.ruleTerms(language: language)
        concepts = Glossary.conceptTermsOfAllVariants(language: language)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        ZStack {
            ChromeKit.pageColor.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Text("Glossary")
                            .font(ChromeType.statsTitle)
                            .foregroundStyle(ChromeTheme.ink)
                        Spacer()
                        Button("Done") { dismiss() }
                            .buttonStyle(ChromeButton(role: .secondary))
                    }
                    Text("What the words in the explanations mean.")
                        .font(ChromeType.callout)
                        .foregroundStyle(ChromeKit.inkSecondary)

                    group("Rules", terms: rules)
                    group("Ideas the computer talks about", terms: concepts)
                }
                .compactPadding(28, compact: 16)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func group(_ title: LocalizedStringKey, terms: [GlossaryTerm]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(ChromeType.headline)
                .foregroundStyle(ChromeKit.inkSecondary)
                .textCase(.uppercase)
                .accessibilityAddTraits(.isHeader)
            ForEach(terms) { term in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: term.title)
                        .font(ChromeType.body.weight(.semibold))
                        .foregroundStyle(ChromeTheme.ink)
                    Text(verbatim: term.definition)
                        .font(ChromeType.callout)
                        .foregroundStyle(ChromeTheme.ink)
                    if let example = term.example, !example.isEmpty {
                        Text(verbatim: example)
                            .font(ChromeType.caption)
                            .foregroundStyle(ChromeKit.inkSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .chromeCard(padding: 16)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The Settings → Help card that opens the glossary.
struct GlossarySettingsRow: View {
    @State private var show = false

    var body: some View {
        Button { show = true } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Glossary")
                        .font(ChromeType.body.weight(.semibold))
                        .foregroundStyle(ChromeTheme.ink)
                    Text("What pin, point, mars and the other words in the explanations mean.")
                        .font(ChromeType.caption)
                        .foregroundStyle(ChromeKit.inkSecondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                DirectionalSymbol("chevron.right")
                    .font(ChromeType.callout)
                    .foregroundStyle(ChromeKit.iconInk)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("glossaryRow")
        .sheet(isPresented: $show) { GlossaryView() }
    }
}

#Preview("Glossary") { GlossaryView() }
