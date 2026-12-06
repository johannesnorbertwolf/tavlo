"""Add the #327 strings (the drill's move explainer: "What's wrong?", the hint, "Why?") to
ios/TavliApp/TavliApp/Localizable.xcstrings in de / nl / el / fa. Idempotent. The
explanation sentences themselves live in the engine (ExplanationText / ExplanationHints).
Greek and Persian await native-speaker review, like the rest of those catalogs."""
import json
import pathlib
import re

CATALOG = pathlib.Path(__file__).resolve().parents[1] / "TavliApp/TavliApp/Localizable.xcstrings"

STRINGS = {
    "What's wrong?": {"de": "Was ist falsch?", "nl": "Wat is er mis?", "el": "Τι φταίει;", "fa": "مشکل چیست؟"},
    "Give me a hint": {"de": "Gib mir einen Tipp", "nl": "Geef me een tip", "el": "Δώσε μου μια βοήθεια", "fa": "یک راهنمایی بده"},
    "Why?": {"de": "Warum?", "nl": "Waarom?", "el": "Γιατί;", "fa": "چرا؟"},
    "Looking at this move…": {"de": "Ich sehe mir diesen Zug an …", "nl": "Even naar deze zet kijken…",
                               "el": "Εξετάζω αυτή την κίνηση…", "fa": "در حال بررسی این حرکت…"},
    "More detail": {"de": "Mehr Details", "nl": "Meer details", "el": "Περισσότερες λεπτομέρειες", "fa": "جزئیات بیشتر"},
}

SPEC = re.compile(r"%(?:\d+\$)?(@|lld)")


def main() -> None:
    raw = CATALOG.read_text(encoding="utf-8")
    data = json.loads(raw)
    strings = data["strings"]
    for key, langs in STRINGS.items():
        assert set(langs) == {"de", "nl", "el", "fa"}, key
        for lang, value in langs.items():
            assert sorted(SPEC.findall(value)) == sorted(SPEC.findall(key)), (key, lang)
        entry = strings.setdefault(key, {})
        locs = entry.setdefault("localizations", {})
        for lang, value in langs.items():
            locs[lang] = {"stringUnit": {"state": "translated", "value": value}}
        # Xcode keeps a key's languages sorted; match it so the diff stays minimal.
        entry["localizations"] = dict(sorted(locs.items()))
        strings[key] = dict(sorted(entry.items()))
    text = json.dumps(data, ensure_ascii=False, indent=2, separators=(",", " : "))
    # Xcode writes an empty entry as "{", a blank line, "}" (json.dumps writes "{}").
    text = re.sub(r'^( *)(".*" : )\{\}', lambda m: f"{m[1]}{m[2]}{{\n\n{m[1]}}}", text, flags=re.M)
    if raw.endswith("\n"):
        text += "\n"
    CATALOG.write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
