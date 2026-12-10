# App Store listing — Tavtav (v1 #184; 1.0.2 #288)

Draft texts for App Store Connect, one section per locale. Limits (App Store Connect): name ≤ 30,
subtitle ≤ 30, promotional text ≤ 170, keywords ≤ 100 (comma-separated, no spaces after commas),
description ≤ 4000 characters. `docs/app-store/check_listing.py` checks them.

Words already in the name or subtitle are left out of the keywords (Apple indexes them anyway).
Greek needs a native-speaker check, like the in-app texts.

**Listing rules (decided 2026-11-23):**
- No cultural-insider claims: describe the games, not the culture.
- Values first: free, open source (AGPL-3.0, public repo), no ads, no tracking, online or offline;
  an account only for online play (since 1.0.2, #288).
- Handicaps stay out of the listing while they are experimental.
- The drill leads the LEARN list.
- Language order: English, Greek, German, Dutch.
- **No Persian/Iran references and no Persian (fa) App Store localization** until Tavtav fully
  supports the Iranian (takhteh) rules (see `docs/playing-communities.md`, #248). The app itself
  keeps Persian, and the privacy page keeps its Persian section.
- Store name is "Tavtav: Tavli & Backgammon" (decided 2026-11-25).

## Shared fields (all locales)

| Field | Value |
|---|---|
| Primary category | Games › Board |
| Secondary category | Games › Strategy |
| Price | Free, no in-app purchases |
| Age rating | 4+ (every questionnaire item "None"; dice without betting is not simulated gambling) |
| Support URL | https://johannesnorbertwolf.github.io/tavlo/ |
| Marketing URL | https://johannesnorbertwolf.github.io/tavlo/ |
| Privacy policy URL | https://johannesnorbertwolf.github.io/tavlo/privacy.html |
| Copyright | `2026` + the name on the developer account (filled in at submission) |
| Game Center | **Off** since 1.0.2 (#288): untick Game Center for the 1.0.2 version in App Store Connect. Online play runs on our own server. |
| Sign in with Apple | On (capability in the App ID; online play only) |

**Notes for App Review** (English only, 1.0.2):

> Tavtav is a free backgammon app for the three Greek variants (Plakoto, Fevga, Portes).
> Everything except "Play Online" works offline against an on-device neural network, with no
> account.
>
> What changed in 1.0.2: Game Center was removed. Online play now runs on our own server and
> needs an account: Sign in with Apple or Sign in with Google. You can use your own Apple ID; we
> store only an account ID and the player name you choose (no e-mail address).
>
> To test online play on two devices:
> 1. Device A: tap "Play Online", sign in with Apple, choose a name (for example "Alex").
> 2. Device B: tap "Play Online", sign in with a second Apple ID or Google, choose a name ("Sam").
> 3. On A: "New game" → "Find player", type "Sam", tap the name to send a challenge (or tap
>    "Invite a friend" and open the link on B). On B, accept the challenge. A moves, B sees the
>    moves live.
>
> With one device: on "Play Online" tap "New game" → "Invite a friend". The sheet shows a link and
> a 6-character code; open the link on any second iPhone/iPad with Tavtav (or enter the code with
> "Join with a code") and play the game against yourself. "Random opponent" also starts a game
> with the next player who looks for one.
>
> Account deletion: Settings (gear on the start screen) → "Online account" → "Delete account".
> It deletes the account, its name, matches, device tokens and Apple sign-in token at once.
>
> The post-game review and drill are reached from the game-over screen ("Review").

**App Privacy** (App Store Connect → App Privacy, 1.0.2; what the server stores: `server/migrations/`,
`server/REFERENCE.md` "Accounts", "Logs"):

- Tracking: **No**, the app does not track. No third-party SDKs, no ads, no analytics.
- Data collected, all **linked to the user**, purpose **App Functionality** only:
  - **Identifiers → User ID**: the server's account ID, plus the Apple / Google account
    identifier (`sub`) the account is signed in with.
  - **Contact Info → Name**: the player name the user chooses (shown to other players).
  - **User Content → Gameplay Content**: online matches (moves, dice, results), invites,
    challenges, the people list (pinned / removed / blocked players) and the "show when I'm
    online" / "who can challenge me" settings.
- **Not collected**: e-mail address (never stored), contacts, location, payment, browsing,
  analytics, crash data.
- Judgment calls, answered **No** / not declared: the APNs push token (used only to deliver this
  app's notifications, deleted with the account), online presence and "last seen" time
  (computed for the people list, not retained beyond the account), session tokens (stored hashed),
  Apple's refresh token (kept only to revoke Sign in with Apple on deletion), and Cloudflare
  request logs (no IPs, tokens or payloads; kept 3 days).
- Account deletion in the app: Settings → Online account → Delete account (App Review 5.1.1(v)).

### What's new in 1.1

Paste into "What's New in This Version" (≤ 4000 characters). Handicaps stay out of the listing
(experimental). App Store Connect has no Persian localization; the fa text is for the website.

**en**
```
Learn from your mistakes:
• The drill now explains why the best move is better: a plain first line, more detail if you want it (Fevga and house-rules Plakoto)
• "What's wrong?" and a hint before the solution, and undo while you try
• Your game history keeps every finished game with its analysis
• Review and drill your online games too, including your opponent's mistakes
Also: four clear computer levels, resign in online games, and easier bearing off (glowing tray, bigger tap area, optional bear-off button).
```

**de**
```
Lerne aus deinen Fehlern:
• Der Drill erklärt jetzt, warum der beste Zug besser ist: erst ein einfacher Satz, auf Wunsch mehr Details (Fevga und Plakoto mit Hausregeln)
• „Was ist falsch?“ und ein Tipp vor der Lösung, und Rückgängig, während du probierst
• Dein Spielverlauf behält jede beendete Partie mit ihrer Analyse
• Analyse und Drill auch für deine Online-Partien, samt den Fehlern deines Gegners
Außerdem: vier klare Computer-Stufen, Aufgeben in Online-Partien und leichteres Herausspielen (leuchtende Ablage, größere Tippfläche, optionaler „Vom Brett“-Knopf).
```

**nl**
```
Leer van je fouten:
• De drill legt nu uit waarom de beste zet beter is: eerst één eenvoudige zin, meer details als je wilt (Fevga en Plakoto met huisregels)
• "Wat is er mis?" en een tip vóór de oplossing, en ongedaan maken terwijl je probeert
• Je spelgeschiedenis bewaart elk afgelopen potje met de analyse
• Analyse en drill ook voor je online potjes, inclusief de fouten van je tegenstander
Verder: vier duidelijke computerniveaus, opgeven in online potjes en makkelijker uitspelen (oplichtende bak, groter tikvlak, optionele knop „Uitspelen“).
```

**el** (needs a native-speaker check)
```
Μάθε από τα λάθη σου:
• Η εξάσκηση εξηγεί πλέον γιατί η καλύτερη κίνηση είναι καλύτερη: πρώτα μια απλή φράση, περισσότερες λεπτομέρειες αν θέλεις (Φεύγα και Πλακωτό με τους κανόνες του σπιτιού)
• «Τι φταίει;» και μια βοήθεια πριν από τη λύση, και αναίρεση όσο δοκιμάζεις
• Το ιστορικό σου κρατά κάθε τελειωμένη παρτίδα με την ανάλυσή της
• Ανάλυση και εξάσκηση και στις online παρτίδες σου, μαζί με τα λάθη του αντιπάλου
Επίσης: τέσσερα καθαρά επίπεδα υπολογιστή, παραίτηση σε online παρτίδες και πιο εύκολο μάζεμα (φωτεινή θήκη, μεγαλύτερη περιοχή αγγίγματος, προαιρετικό κουμπί «Μάζεμα»).
```

**fa** (needs a native-speaker check)
```
از اشتباه‌هایت یاد بگیر:
• تمرین حالا توضیح می‌دهد چرا بهترین حرکت بهتر است: اول یک جملهٔ ساده، و اگر بخواهی جزئیات بیشتر (فِوگا و پلاکوتو با قوانین خانگی)
• «چه چیزی اشتباه است؟» و یک راهنمایی پیش از راه‌حل، و برگرداندن حرکت هنگام تلاش
• تاریخچهٔ بازی‌ها هر بازی تمام‌شده را با تحلیلش نگه می‌دارد
• بازی‌های آنلاینت را هم مرور و تمرین کن، همراه با اشتباه‌های حریف
همچنین: چهار سطح روشن برای کامپیوتر، انصراف در بازی‌های آنلاین و جمع کردن آسان‌تر مهره‌ها (سینی درخشان، ناحیهٔ لمس بزرگ‌تر، دکمهٔ اختیاری جمع کردن).
```

---

### What's new in 1.0.2

Paste into "What's New in This Version" (≤ 4000 characters). App Store Connect has no Persian
localization (see the rules above); the fa text is for the website / release notes.

**en**
```
Online play now runs on our own server, no Game Center needed.
• Sign in with Apple or Google
• Choose your name and find friends by theirs
• Recent opponents first: challenge them with one tap
• See who's online
Games started in Game Center can't be continued in this version.
```

**de**
```
Online spielst du jetzt über unseren eigenen Server, ganz ohne Game Center.
• Anmelden mit Apple oder Google
• Wähle deinen Namen und finde Freunde über ihren
• Letzte Gegner zuerst: fordere sie mit einem Tipp heraus
• Sieh, wer gerade online ist
In Game Center begonnene Partien lassen sich in dieser Version nicht fortsetzen.
```

**nl**
```
Online spelen gaat nu via onze eigen server, zonder Game Center.
• Inloggen met Apple of Google
• Kies je naam en vind vrienden op hun naam
• Recente tegenstanders bovenaan: daag ze uit met één tik
• Zie wie er online is
Potjes die in Game Center zijn begonnen, kun je in deze versie niet voortzetten.
```

**el** (needs a native-speaker check)
```
Το online παιχνίδι γίνεται πλέον μέσω του δικού μας server, χωρίς Game Center.
• Σύνδεση με Apple ή Google
• Διάλεξε το όνομά σου και βρες φίλους με το δικό τους
• Πρώτα οι πρόσφατοι αντίπαλοι: προκάλεσέ τους με ένα άγγιγμα
• Δες ποιος είναι online
Παρτίδες που ξεκίνησαν στο Game Center δεν συνεχίζονται σε αυτή την έκδοση.
```

**fa** (needs a native-speaker check)
```
بازی آنلاین حالا از طریق سرور خود ما انجام می‌شود، بدون Game Center.
• ورود با Apple یا Google
• نامت را انتخاب کن و دوستانت را با نامشان پیدا کن
• اول حریفان اخیر: با یک لمس به بازی دعوتشان کن
• ببین چه کسی آنلاین است
بازی‌هایی که در Game Center شروع شده‌اند در این نسخه ادامه پیدا نمی‌کنند.
```

---

## English (en-US, primary)

**Name:** Tavtav: Tavli & Backgammon

**Subtitle:** Plakoto, Fevga & Portes

**Promotional text:**
Free and open source, with no ads and no tracking. Play Plakoto, Fevga and Portes against the computer, a friend or family online, then drill the moves you got wrong.

**Keywords:**
tavla,τάβλι,tawla,narde,mahbusa,tapa,long nardy,board game,dice,strategy,two player,offline,classic

**Description:**

```
Tavtav is free, open-source tavli. No ads, no tracking, nothing to buy. Play offline without an account, or online, on iPhone and iPad.

Three games: Plakoto, Fevga and Portes. You may know them by other names: Portes is close to backgammon (tavla), Plakoto to tapa and mahbusa, Fevga to long nardy.

PLAY
• Against the computer, at eight levels
• With a friend on one iPhone or iPad
• Online with friends and family, at your own pace
• A single game, best of three, or Full Tavli: all three in a row

LEARN
• Drill the positions you got wrong until you find the better move
• A win-chance graph of every game
• Your move next to the best move
• Inaccuracies, mistakes and blunders, and an accuracy score
• How much the dice decided, and how much you did

Dark mode. English, Greek, German and Dutch.
```

---

## Greek (el) — needs a native-speaker check

**Name:** Tavtav: Τάβλι & Backgammon

**Subtitle:** Πλακωτό, Φεύγα και Πόρτες

**Promotional text:**
Δωρεάν και ανοιχτού κώδικα, χωρίς διαφημίσεις και παρακολούθηση. Παίξε Πλακωτό, Φεύγα και Πόρτες με τον υπολογιστή, με φίλο ή online, και μετά εξασκήσου στα λάθη σου.

**Keywords:**
tavli,ταβλι,πλακωτο,φευγα,πορτες,επιτραπέζιο,ζάρια,στρατηγική,δύο παίκτες,offline,tavla,mahbusa,tapa

**Description:**

```
Το Tavtav είναι δωρεάν τάβλι ανοιχτού κώδικα. Χωρίς διαφημίσεις, χωρίς παρακολούθηση, χωρίς αγορές. Παίξε offline χωρίς λογαριασμό ή online, σε iPhone και iPad.

Τρία παιχνίδια: Πλακωτό, Φεύγα και Πόρτες. Ίσως τα ξέρεις και με άλλα ονόματα: οι Πόρτες μοιάζουν με το backgammon (tavla), το Πλακωτό με το tapa και το mahbusa, η Φεύγα με το long nardy.

ΠΑΙΞΕ
• Με τον υπολογιστή, σε οκτώ επίπεδα
• Με φίλο στο ίδιο iPhone ή iPad
• Online με φίλους και οικογένεια, με τον δικό σου ρυθμό
• Ένα παιχνίδι, 2 στα 3, ή Πλήρες Τάβλι: και τα τρία στη σειρά

ΜΑΘΕ
• Εξάσκηση: ξαναπαίξε τις θέσεις όπου έκανες λάθος, μέχρι να βρεις την καλύτερη κίνηση
• Γράφημα με την πιθανότητα νίκης σε κάθε παρτίδα
• Η κίνησή σου δίπλα στην καλύτερη
• Ανακρίβειες, λάθη και γκάφες, και βαθμός ακρίβειας
• Πόσο έκριναν τα ζάρια και πόσο εσύ

Σκοτεινή λειτουργία. Στα αγγλικά, ελληνικά, γερμανικά και ολλανδικά.
```

---

## German (de-DE)

**Name:** Tavtav: Tavli und Backgammon

(App Store Connect rejected "Tavtav: Tavli & Backgammon" for German as "already being used" on 2026-11-27 — probably a reservation left by a failed save; try the "&" form again with a later version.)

**Subtitle:** Plakoto, Fevga und Portes

**Promotional text:**
Kostenlos und Open Source, ohne Werbung und ohne Tracking. Spiele Plakoto, Fevga und Portes gegen den Computer, zu zweit oder online – und übe danach deine Fehler.

**Keywords:**
tavla,τάβλι,puff,brettspiel,würfelspiel,strategie,zwei spieler,offline,mahbusa,tapa,long nardy

**Description:**

```
Tavtav ist kostenloses Open-Source-Tavli. Keine Werbung, kein Tracking, nichts zu kaufen. Spiele offline ohne Konto oder online, auf iPhone und iPad.

Drei Spiele: Plakoto, Fevga und Portes. Vielleicht kennst du sie unter anderen Namen: Portes ähnelt Backgammon (Tavla), Plakoto Tapa und Mahbusa, Fevga Long Nardy.

SPIELEN
• Gegen den Computer, in acht Stufen
• Zu zweit auf einem iPhone oder iPad
• Online mit Freunden und Familie, in deinem Tempo
• Ein Spiel, Best of 3 oder Full Tavli: alle drei hintereinander

LERNEN
• Drill: Übe die Stellungen, in denen du danebenlagst, bis du den besseren Zug findest
• Ein Gewinnchancen-Graph jeder Partie
• Dein Zug neben dem besten Zug
• Ungenauigkeiten, Fehler und grobe Patzer, dazu eine Genauigkeit in Prozent
• Wie viel die Würfel entschieden haben und wie viel du

Dark Mode. Auf Englisch, Griechisch, Deutsch und Niederländisch.
```

---

## Dutch (nl-NL)

**Name:** Tavtav: Tavli & Backgammon

**Subtitle:** Plakoto, Fevga en Portes

**Promotional text:**
Gratis en open source, zonder advertenties en zonder tracking. Speel Plakoto, Fevga en Portes tegen de computer, met z'n tweeën of online, en oefen daarna je fouten.

**Keywords:**
tavla,τάβλι,bordspel,dobbelstenen,strategie,twee spelers,offline,klassiek,triktrak,mahbusa,tapa

**Description:**

```
Tavtav is gratis, opensource tavli. Geen advertenties, geen tracking, niets te koop. Speel offline zonder account of online, op iPhone en iPad.

Drie spellen: Plakoto, Fevga en Portes. Misschien ken je ze onder andere namen: Portes lijkt op backgammon (tavla), Plakoto op tapa en mahbusa, Fevga op long nardy.

SPELEN
• Tegen de computer, op acht niveaus
• Met z'n tweeën op één iPhone of iPad
• Online met vrienden en familie, in je eigen tempo
• Eén spel, best of 3, of Full Tavli: alle drie achter elkaar

LEREN
• Drill: oefen de stellingen waarin je de mist inging, tot je de betere zet vindt
• Een winstkansgrafiek van elke partij
• Jouw zet naast de beste zet
• Onnauwkeurigheden, fouten en blunders, en een nauwkeurigheidsscore
• Hoeveel de dobbelstenen bepaalden, en hoeveel jij

Donkere modus. In het Engels, Grieks, Duits en Nederlands.
```
