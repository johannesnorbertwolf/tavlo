"""Add the #315 strings (the review and drill of online games: which game to review,
whose mistakes to drill, the drill's labels for the opponent's moves) to
ios/TavliApp/TavliApp/Localizable.xcstrings in de / nl / el / fa. Idempotent: existing
keys are overwritten with these values. Greek and Persian await native-speaker review,
like the rest of those catalogs (glossaries in Views/REFERENCE.md)."""
import json
import pathlib
import re

CATALOG = pathlib.Path(__file__).resolve().parents[1] / "TavliApp/TavliApp/Localizable.xcstrings"

STRINGS = {
    # Online, a decided match of several games: the game-over card's Review asks first.
    "Review which game?": {
        "de": "Welche Partie analysieren?",
        "nl": "Welke partij analyseren?",
        "el": "Ποια παρτίδα να αναλύσεις;",
        "fa": "کدام بازی را بررسی کنی؟",
    },
    "Game %lld": {
        "de": "Partie %lld",
        "nl": "Partij %lld",
        "el": "Παρτίδα %lld",
        "fa": "بازی %lld",
    },
    # The review's "Drill mistakes" when both players made some (a person as opponent).
    "Drill whose mistakes?": {
        "de": "Wessen Fehler üben?",
        "nl": "Wiens fouten oefenen?",
        "el": "Ποιανού τα λάθη να εξασκήσεις;",
        "fa": "اشتباه‌های چه کسی را تمرین کنی؟",
    },
    "Mine (%lld)": {
        "de": "Meine (%lld)",
        "nl": "Die van mij (%lld)",
        "el": "Τα δικά μου (%lld)",
        "fa": "مال من (%lld)",
    },
    # The opponent's name (online) or White / Red (two players), then the count.
    "%@ (%lld)": {
        "de": "%1$@ (%2$lld)",
        "nl": "%1$@ (%2$lld)",
        "el": "%1$@ (%2$lld)",
        "fa": "%1$@ (%2$lld)",
    },
    "Both (%lld)": {
        "de": "Beide (%lld)",
        "nl": "Allebei (%lld)",
        "el": "Και των δύο (%lld)",
        "fa": "هر دو (%lld)",
    },
    # A drill card of the opponent's move.
    "Dice %lld · %lld — find a better move for %@": {
        "de": "Würfel %1$lld · %2$lld — finde einen besseren Zug für %3$@",
        "nl": "Dobbelstenen %1$lld · %2$lld — vind een betere zet voor %3$@",
        "el": "Ζάρια %1$lld · %2$lld — βρες καλύτερη κίνηση για %3$@",
        "fa": "تاس %1$lld و %2$lld — حرکت بهتری برای %3$@ پیدا کن",
    },
    "%@ win chance vs the move played": {
        "de": "%@ Gewinnchance ggü. dem gespielten Zug",
        "nl": "%@ winstkans t.o.v. de gespeelde zet",
        "el": "%@ πιθανότητα νίκης έναντι της κίνησης που παίχτηκε",
        "fa": "%@ شانس برد نسبت به حرکت انجام‌شده",
    },
    "%@ points vs the move played": {
        "de": "%@ Punkte ggü. dem gespielten Zug",
        "nl": "%@ punten t.o.v. de gespeelde zet",
        "el": "%@ πόντοι έναντι της κίνησης που παίχτηκε",
        "fa": "%@ امتیاز نسبت به حرکت انجام‌شده",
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
