"""Add the #303 strings (one self-chosen name instead of a display name + handle, the live
"available / taken" check, search by name, recent opponents in the New online game sheet,
the new challenge push title) to ios/TavliApp/TavliApp/Localizable.xcstrings in de / nl / el
/ fa, and remove the #301 handle strings nothing uses any more. Idempotent: existing keys are
overwritten with these values. Run after add_people_strings.py. Greek and Persian await
native-speaker review, like the rest of those catalogs (glossaries in Views/REFERENCE.md).

`PUSH_CHALLENGE_RECEIVED` is the challenge push's title (server/src/push.ts), rendered with
the challenger's name as `%@`; like every `PUSH_*` key it carries an English value too and
is marked manual. The server's `test/fixtures.test.ts` checks that every push key has all
five languages."""
import json
import pathlib
import re

CATALOG = pathlib.Path(__file__).resolve().parents[1] / "TavliApp/TavliApp/Localizable.xcstrings"

PUSH = {
    "PUSH_CHALLENGE_RECEIVED": {
        "en": "%@ invites you to a game",
        "de": "%@ lädt dich zu einem Spiel ein",
        "nl": "%@ nodigt je uit voor een spel",
        "el": "%@ σε προσκαλεί σε παιχνίδι",
        "fa": "%@ شما را به بازی دعوت می‌کند",
    },
}

# App strings: key (the English source) → de, nl, el, fa.
STRINGS = {
    # Choose your name (sign-in, lobby, account page)
    "Other players see this name and find you by it. You can change it later.": {
        "de": "Andere Spieler sehen diesen Namen und finden dich darüber. Du kannst ihn später ändern.",
        "nl": "Andere spelers zien deze naam en vinden je ermee. Je kunt hem later wijzigen.",
        "el": "Οι άλλοι παίκτες βλέπουν αυτό το όνομα και σε βρίσκουν με αυτό. Μπορείς να το αλλάξεις αργότερα.",
        "fa": "بازیکنان دیگر این نام را می‌بینند و با آن پیدایت می‌کنند. بعداً می‌توانی عوضش کنی.",
    },
    "3–20 letters, digits, spaces or _ - .": {
        "de": "3–20 Buchstaben, Ziffern, Leerzeichen oder _ - .",
        "nl": "3–20 letters, cijfers, spaties of _ - .",
        "el": "3–20 γράμματα, ψηφία, κενά ή _ - .",
        "fa": "۳ تا ۲۰ حرف، رقم، فاصله یا _ - .",
    },
    "Available": {"de": "Verfügbar", "nl": "Beschikbaar", "el": "Διαθέσιμο", "fa": "آزاد است"},
    "Someone else has this name.": {
        "de": "Diesen Namen hat schon jemand.",
        "nl": "Iemand anders heeft deze naam al.",
        "el": "Αυτό το όνομα το έχει ήδη κάποιος.",
        "fa": "این نام مال کس دیگری است.",
    },
    "This name is reserved.": {
        "de": "Dieser Name ist reserviert.",
        "nl": "Deze naam is gereserveerd.",
        "el": "Αυτό το όνομα είναι δεσμευμένο.",
        "fa": "این نام رزرو شده است.",
    },
    "Someone else has that name. Try another one.": {
        "de": "Diesen Namen hat schon jemand. Versuch einen anderen.",
        "nl": "Iemand anders heeft die naam al. Probeer een andere.",
        "el": "Αυτό το όνομα το έχει ήδη κάποιος. Δοκίμασε άλλο.",
        "fa": "این نام مال کس دیگری است. یکی دیگر امتحان کن.",
    },
    "Choose your name before playing online.": {
        "de": "Wähle zuerst deinen Namen, dann kannst du online spielen.",
        "nl": "Kies eerst je naam om online te spelen.",
        "el": "Διάλεξε πρώτα το όνομά σου για να παίξεις online.",
        "fa": "پیش از بازی آنلاین نامت را انتخاب کن.",
    },
    "Friends find you by this name in Play Online → Find player.": {
        "de": "Freunde finden dich über diesen Namen unter Online spielen → Spieler finden.",
        "nl": "Vrienden vinden je met deze naam via Online spelen → Speler zoeken.",
        "el": "Οι φίλοι σε βρίσκουν με αυτό το όνομα από Παίξε online → Βρες παίκτη.",
        "fa": "دوستانت با این نام از «بازی آنلاین ← پیدا کردن بازیکن» پیدایت می‌کنند.",
    },
    "Find me on Tavtav: %@ (Play Online → Find player)": {
        "de": "Finde mich auf Tavtav: %@ (Online spielen → Spieler finden)",
        "nl": "Vind me op Tavtav: %@ (Online spelen → Speler zoeken)",
        "el": "Βρες με στο Tavtav: %@ (Παίξε online → Βρες παίκτη)",
        "fa": "در Tavtav پیدایم کن: %@ (بازی آنلاین ← پیدا کردن بازیکن)",
    },
    "Share name": {"de": "Namen teilen", "nl": "Naam delen", "el": "Κοινοποίηση ονόματος", "fa": "اشتراک‌گذاری نام"},
    # Search by name
    "Type at least 2 letters of their name.": {
        "de": "Tippe mindestens 2 Buchstaben des Namens.",
        "nl": "Typ minstens 2 letters van de naam.",
        "el": "Πληκτρολόγησε τουλάχιστον 2 γράμματα από το όνομα.",
        "fa": "دست‌کم ۲ حرف از نامش را بنویس.",
    },
    "Nobody with that name.": {
        "de": "Niemand mit diesem Namen.",
        "nl": "Niemand met die naam.",
        "el": "Κανείς με αυτό το όνομα.",
        "fa": "کسی با این نام نیست.",
    },
    "People you play show up here. Find a friend by their name.": {
        "de": "Hier stehen die Leute, mit denen du spielst. Finde Freunde über ihren Namen.",
        "nl": "Hier staan de mensen met wie je speelt. Zoek een vriend op naam.",
        "el": "Εδώ εμφανίζονται όσοι παίζεις μαζί τους. Βρες φίλους με το όνομά τους.",
        "fa": "کسانی که با آن‌ها بازی می‌کنی اینجا می‌آیند. دوستانت را با نامشان پیدا کن.",
    },
    # New online game: recent opponents
    "Recent opponents": {"de": "Letzte Gegner", "nl": "Recente tegenstanders", "el": "Πρόσφατοι αντίπαλοι", "fa": "حریف‌های اخیر"},
}

# #301 / #285 strings the name rework retired (no view uses them any more).
RETIRED = [
    "1 to 24 characters.",
    "Other players see this name in online games.",
    "Skip for now",
    "People you play show up here. Find a friend by their handle.",
    "Type at least 3 letters of their handle, like @alex. Ask them for it — it’s on their account page.",
    "Handle",
    "handle",
    "Nobody with that handle.",
    "Handles are 3–20 letters, digits or _ (no spaces).",
    "Someone else has that handle. Try another one.",
    "Your handle can be changed only once.",
    "Your handle: friends find you by it. 3–20 letters, digits or _.",
    "You can change your handle once.",
    "Copy handle",
    "Share handle",
    "Friends find you by your handle in Play Online → Find player.",
    "Change handle",
    "Find me on Tavtav: @%@ (Play Online → People → Find player)",
]


def unit(value: str) -> dict:
    return {"stringUnit": {"state": "translated", "value": value}}


def main() -> None:
    raw = CATALOG.read_text(encoding="utf-8")
    data = json.loads(raw)
    strings = data["strings"]
    for key in RETIRED:
        strings.pop(key, None)
    for key, langs in STRINGS.items():
        assert set(langs) == {"de", "nl", "el", "fa"}, key
        n = key.count("%@")
        for lang, value in langs.items():
            assert value.count("%@") == n, (key, lang)
        entry = strings.setdefault(key, {})
        locs = entry.setdefault("localizations", {})
        for lang, value in langs.items():
            locs[lang] = unit(value)
        entry["localizations"] = dict(sorted(locs.items()))
        strings[key] = dict(sorted(entry.items()))
    for key, langs in PUSH.items():
        assert set(langs) == {"en", "de", "nl", "el", "fa"}, key
        for lang, value in langs.items():
            assert value.count("%@") == 1, (key, lang)
        strings[key] = {
            "comment": "Push notification text (server/src/push.ts loc-key); %@ = the other player's name.",
            "extractionState": "manual",
            "localizations": {lang: unit(v) for lang, v in sorted(langs.items())},
        }
    text = json.dumps(data, ensure_ascii=False, indent=2, separators=(",", " : "))
    # Xcode writes an empty entry as "{\n\n<indent>}": keep its format (a small diff).
    text = re.sub(r'^( *)(.*) : \{\}', lambda m: f"{m.group(1)}{m.group(2)} : {{\n\n{m.group(1)}}}", text, flags=re.M)
    if raw.endswith("\n"):
        text += "\n"
    CATALOG.write_text(text, encoding="utf-8")
    print(f"added/updated {len(STRINGS) + len(PUSH)} keys, removed up to {len(RETIRED)}")


if __name__ == "__main__":
    main()
