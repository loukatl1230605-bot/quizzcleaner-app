# Quizz Cleaner für iPhone — Build- & Installations-Anleitung (Windows + GitHub + Sideloadly)

Mit dieser Anleitung baust du **Quizz Cleaner** komplett kostenlos über **GitHub Actions** als fertige `.ipa`-Datei (ohne Mac!) und installierst sie mit **Sideloadly** auf dein iPhone.

---

## Schritt 1: `QuizzCleaner.ipa` über GitHub bauen (ca. 2–3 Minuten)

1. Erstelle auf [github.com](https://github.com) ein neues kostenloses Repository (z. B. `QuizzCleaner` — gern **Privat**).
2. Klicke auf der leeren Repository-Seite auf **„uploading an existing file“**.
3. Öffne den Ordner `c:\Users\LOOPING\Desktop\iphone speicher app`.
4. **Wichtig:** Achte darauf, dass im Windows Explorer versteckte Elemente sichtbar sind (Ansicht → Anzeigen → Ausgeblendete Elemente), damit der Ordner **`.github`** mit hochgeladen wird!
   - Drücke **`Strg + A`** und ziehe alle Dateien und Ordner per **Drag & Drop** ins GitHub-Fenster → klicke unten auf **„Commit changes“**.
   - *(Hinweis: Falls GitHub Web-Upload keine tief verschachtelten Ordner wie `.github/workflows/build-ipa.yml` akzeptiert, erstelle auf GitHub über „Add file → Create new file“ die Datei `.github/workflows/build-ipa.yml` und füge den Inhalt dort direkt ein.)*
5. Klicke im Repository oben auf den Tab **Actions** → **`Build Quizz Cleaner iPhone IPA`** → warte ~2–3 Minuten, bis der grüne Haken erscheint.
6. Scrolle im fertigen Build ganz nach unten zu **Artifacts**, lade **`QuizzCleaner-IPA.zip`** herunter und entpacke **`QuizzCleaner.ipa`**.

---

## Schritt 2: `QuizzCleaner.ipa` mit Sideloadly aufs iPhone installieren

1. Verbinde dein iPhone per USB-Kabel mit deinem Windows-PC und tippe am iPhone auf **„Vertrauen“**.
2. Öffne **Sideloadly**, ziehe **`QuizzCleaner.ipa`** ins IPA-Feld, gib deine normale **Apple-ID** ein und klicke auf **Start**.
3. Einmalig am iPhone freigeben (falls noch nicht geschehen):
   - **Einstellungen → Allgemein → VPN & Geräteverwaltung** → deine Apple-ID antippen → **Vertrauen**.
   - **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus** → einschalten.
4. Öffne **Quizz Cleaner** auf dem iPhone, erlaube den **Foto-Zugriff („Voller Zugriff“)** und tippe auf **„Jetzt scannen“**!

---

## Was Quizz Cleaner alles kann (100 % lokal auf deinem iPhone)

- **Sperrbildschirm-Foto-Erkennung (On-Device Vision OCR):** Erkennt versehentliche Lockscreen-Screenshots automatisch anhand der großen Uhrzeit, des Datums, der Sperrbildschirm-Texte sowie der Taschenlampe-/Kamera-Buttons.
- **Große & lange Videos + Video-Komprimierer:** Filtert Videos nach **≥ 5 Min**, **≥ 3 Min**, **≥ 100 MB** oder **4K**, zeigt die exakte Größe und kann Videos direkt auf dem iPhone auf 1080p/720p/Kompakt verkleinern (inkl. Erhalt von Datum & Standort).
- **Exakte Duplikate & Ähnliche Fotoserien:** Findet identische Kopien per SHA-256-Fingerprint sowie Serienbilder per Apple Vision FeaturePrint und markiert automatisch das **beste/schärfste Foto** zum Behalten.
- **Screenshots, Unscharfe & schwarze Hosentaschen-Fotos:** Erkennt verwackelte Bilder und komplett schwarze Taschenfotos automatisch; ❤️-Favoriten sind standardmäßig geschützt.
- **Live Photos & ProRAW:** Wandelt schwere Live Photos verlustfrei in platzsparende Standbilder um.
- **Swipe-Modus:** Spielerisches Aufräumen nach Monaten oder Kategorien (links wischen = in den Löschkorb, rechts = behalten, inkl. Zurück-Button & Sammelprüfung).
- **Kontakte-Reiniger:** Findet doppelte Kontakte (sicheres Zusammenführen ohne Datenverlust) und leere/unvollständige Einträge.
- **Papierkorb-Assistent & iOS-Checkliste:** Hilft beim endgültigen Leeren von *„Zuletzt gelöscht“* sowie beim schnellen Finden & Auslagern lange ungenutzter Apps, WhatsApp-Medien, Offline-Downloads und Safari-Caches.
