"""Add the bear-off pad strings (the big gold "Bear off" pad beside the tray, its
VoiceOver hint) to ios/TavliApp/TavliApp/Localizable.xcstrings in de / nl / el / fa,
using the words the catalog already uses for bearing off (de "abtragen", nl "uitspelen",
el "μάζεμα", fa "بیرون بردن"). Idempotent: existing keys are overwritten with these
values. Greek and Persian await native-speaker review, like the rest of those catalogs
(glossaries in Views/REFERENCE.md)."""
import json
import pathlib
import re

CATALOG = pathlib.Path(__file__).resolve().parents[1] / "TavliApp/TavliApp/Localizable.xcstrings"

STRINGS = {
    # The pad's label (also its VoiceOver label).
    "Bear off": {
        "de": "Vom Brett",
        "nl": "Uitspelen",
        "el": "Μάζεμα",
        "fa": "بیرون بردن",
    },
    # The pad's VoiceOver hint.
    "Moves the picked checker off the board.": {
        "de": "Trägt den gewählten Stein vom Brett ab.",
        "nl": "Speelt de gekozen steen van het bord uit.",
        "el": "Μαζεύει από το ταμπλό το πούλι που διάλεξες.",
        "fa": "مهرهٔ انتخاب‌شده را از صفحه بیرون می‌برد.",
    },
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
