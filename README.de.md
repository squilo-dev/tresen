# Tresen

Ein kleines Menüleisten-Werkzeug für macOS 27. Es versteckt Menüleisten-Icons hinter dem `«` von macOS und zeigt Lautstärke, Helligkeit und Strom in der Notch.

![Lautstärke, Helligkeit und Strom in der Notch](docs/notch.gif)

[English](README.md)

## Was Tresen kann

- **Menüleisten-Icons verstecken.** Alles links vom Tresen-Strich liegt hinter dem `«` von macOS. Ein Klick auf `«` holt die Icons direkt in die Leiste. Nach 10 Sekunden ohne Maus in der Menüleiste sind sie wieder versteckt.
- **Notch-Anzeigen.** Bei Lautstärke, Helligkeit, Strom an oder ab, vollem oder niedrigem Akku und Stromsparmodus geht die Notch kurz auf: links ein Symbol, rechts ein Balken oder ein kurzer Text. Apples eigenes Banner für Lautstärke und Helligkeit ersetzt Tresen.
- **Abstand der Icons.** Wie Apple (16 pt), mittel oder eng, für die Icons anderer Apps.
- Start beim Anmelden, Deutsch und Englisch (folgt der Systemsprache).
- Kein Netzwerkzugriff, keine Statistik. Rund 2.500 Zeilen Swift, ohne Xcode gebaut.

## Voraussetzungen

- macOS 27 oder neuer, getestet auf 27.2.1.
- Ein Mac mit Apple-Chip. Gemacht für MacBooks mit Notch, versteckt wird nur auf dem eingebauten Bildschirm. Auf einem Bildschirm ohne Notch bleiben alle Icons sichtbar, die Notch-Anzeigen erscheinen dann oben in der Mitte des Hauptbildschirms (nicht getestet).

## Installieren

### Herunterladen

1. `Tresen-x.y.z.zip` unter [Releases](https://github.com/squilo-dev/tresen/releases/latest) laden und entpacken.
2. `Tresen.app` in den Programme-Ordner ziehen.
3. Öffnen. Beim ersten Mal blockiert macOS die App, weil sie nicht notarisiert ist (dafür bräuchte es ein bezahltes Apple-Entwicklerkonto). Unter Systemeinstellungen → Datenschutz & Sicherheit nach unten scrollen und bei der Meldung zu Tresen auf **Dennoch öffnen** klicken.
   Meldet macOS, die App sei beschädigt: im Terminal `xattr -dr com.apple.quarantine /Applications/Tresen.app` ausführen und erneut öffnen.
4. Tresen zeigt eine kurze Anleitung und fragt dann nach den Bedienungshilfen. Die braucht es für Lautstärke und Helligkeit und zum Schließen von macOS' Reihe neben der Notch (siehe [Rechte](#rechte-und-datenschutz)).

Nach einem Update fragt Tresen noch einmal nach den Bedienungshilfen: Jede Version hat eine neue Signatur, die alte Erlaubnis gilt dann nicht mehr. Kommt bei den Lautstärketasten trotzdem Apples Banner, Tresen unter Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen aus- und wieder einschalten.

### Selbst bauen

```sh
xcode-select --install        # einmal, falls die Command Line Tools fehlen
git clone https://github.com/squilo-dev/tresen.git
cd tresen
./build.sh install            # baut und kopiert nach ~/Applications/Tresen.app
open ~/Applications/Tresen.app
./build.sh test               # optional: führt die Prüfungen in tests/ aus
./build.sh live               # optional: prüft das laufende Tresen an der echten Menüleiste
```

Eine selbst gebaute App braucht keinen Gatekeeper-Schritt. Jeder Build bekommt eine neue Ad-hoc-Signatur, deshalb fragt macOS nach jedem Neubau wieder nach den Bedienungshilfen; `./build.sh install` entfernt dafür den alten Eintrag.

## Bedienung

- **Versteckte Icons zeigen:** auf `«` klicken.
- **Sortieren:** solange alles gezeigt wird, mit gedrückter ⌘-Taste Icons links (versteckt) oder rechts (sichtbar) vom Strich ablegen. Neue Icons landen ganz links, sind also erst einmal versteckt.
- **Menü:** Klick auf den Strich. Darin: Icons jetzt verstecken, Zeit fürs automatische Verstecken (5 Sekunden bis nie), Abstand der Icons, Notch-Anzeigen (einzeln abschaltbar, mit Vorschau), Start beim Anmelden, Anleitung und Beenden. Steht der Strich nicht rechts neben der Notch, erklärt „Icons jetzt verstecken“, wie er dorthin kommt.
- **Lautstärke- und Helligkeitstasten:** ⌥ + Taste öffnet wie gewohnt die Systemeinstellungen, ⌥⇧ + Taste macht feine Schritte (1/64). Ist „Feedback bei Lautstärkeänderung“ an, klickt Tresen wie macOS; ⇧ + Taste kehrt das für einen Druck um.

## Notch-Anzeigen

![Alle Notch-Anzeigen](docs/notch-displays.de.png)

- Lautstärke und Stumm, Helligkeit: ein Balken, der zum neuen Wert gleitet, auch beim Halten der Taste. Stumm blendet ihn ab. Bei 0 % oder 100 % federt er sanft über sein Ende hinaus.
- Netzteil angeschlossen (grüner Blitz und Akkustand) oder getrennt (Akku und Akkustand).
- Akku voll: „Geladen“.
- Akku niedrig: ohne Netzteil, wenn der Akku auf 20 % und auf 10 % fällt, rot.
- Stromsparmodus an oder aus.

Ein neues Ereignis wartet, bis das laufende fertig ist. Lautstärke und Helligkeit verdrängen alles andere sofort. Mit „Bewegung reduzieren“ (Systemeinstellungen → Bedienungshilfen → Anzeige) gibt es keine Animation.

Die Lautstärke stellt Tresen über CoreAudio in Sechzehntelschritten ein wie macOS, die Helligkeit des eingebauten Bildschirms über DisplayServices, eine private Schnittstelle. Ausgabegeräte ohne regelbare Lautstärke (bei der Stummtaste: ohne Stummschalter) bleiben bei macOS. Die Helligkeitstasten regeln den eingebauten Bildschirm, solange der Zeiger auf ihm ist; steht er auf einem anderen Bildschirm, übernimmt macOS.

## Rechte und Datenschutz

- **Bedienungshilfen:** macOS 27 zeigt für Lautstärke und Helligkeit ein eigenes Banner oben rechts. Damit es nicht zusätzlich zur Notch erscheint, fängt Tresen die Lautstärke- und Helligkeitstasten mit einem Event Tap ab und stellt die Werte selbst ein. Der Tap hört nur auf systemdefinierte Ereignisse (die Medientasten), nicht auf normales Tippen. Außerdem liest Tresen darüber, ob macOS' Reihe links der Notch offen ist, und schließt sie beim Verstecken (siehe [Wie es funktioniert](#wie-es-funktioniert)). Ohne die Erlaubnis funktioniert alles andere: Bei Lautstärke und Helligkeit kommt Apples Banner, und nach einem Klick auf `«` muss man macOS' Reihe unter Umständen selbst schließen. Erlauben lässt es sich später im Menü (Notch-Anzeigen). Sind Lautstärke- und Helligkeitsanzeige beide aus, entfernt Tresen den Tap. Tresen ist mit gehärteter Laufzeit signiert, andere Programme können also keinen Code einschleusen, um die Erlaubnis mitzunutzen.
- **Nichts verlässt den Mac.** Tresen hat keinen Netzwerk-Code und sammelt nichts. Die Einstellungen liegen in `~/Library/Preferences/local.tresen.plist`.
- **Abstand der Icons** ist eine globale Einstellung für alle Apps. Tresen ändert sie nur, wenn im Menü ein Abstand gewählt wird.

## Wie es funktioniert

Unter macOS 27 verwaltet `MenuBarAgent` die Menüleiste. Icons, die rechts neben der Notch keinen Platz finden, legt es hinter sein `«` („Ausgeblendete Menüleistenobjekte einblenden“). Tresen nutzt das mit einem einzigen eigenen Icon, einem Platzhalter direkt neben den sichtbaren Icons:

- **Versteckt:** Der Platzhalter ist einen Tick breiter als der freie Platz bis zur Notch. Er passt nicht mehr hin, also legt macOS ihn und alle Icons links davon hinter `«`. Das `«` steht damit direkt neben den sichtbaren Icons.
- **Klick auf `«`:** macOS klappt seine Reihe auf, der Platzhalter taucht darin auf. Tresen merkt das und schrumpft auf einen schmalen Strich. Dann haben die versteckten Icons Platz und gleiten rechts in die Leiste. Was dort immer noch nicht hinpasst, bleibt in macOS' Reihe links der Notch.
- **Automatisch verstecken:** Nach der eingestellten Zeit ohne Maus in der Menüleiste (ohne offenes Menü und ohne Maus im Popover eines Menüleisten-Icons) wird der Platzhalter wieder breit. Passen die Icons nach mehreren Versuchen immer noch hinein, lässt Tresen sie sichtbar und versucht es später einmal mit derselben Breite: nach fünf Minuten, dann immer seltener (höchstens einmal pro Stunde), und nach einem Bildschirmwechsel oder dem Aufwachen.
- **macOS' Reihe:** Versteckt Tresen wieder, schließt es auch macOS' Reihe, damit die Icons hinter `«` landen und nicht darin. Ohne Bedienungshilfen geht das nicht; steht die Reihe dann noch offen, zeigt Tresen alles und versteckt wieder nach einem Menü, einem App-Wechsel oder spätestens nach 15 Sekunden plus der eingestellten Zeit. Schließt macOS seine Reihe zuerst (etwa weil ein Menü aufging), versteckt Tresen, sobald kein Menü und kein Popover mehr offen ist und die Maus die Menüleiste verlassen hat, ohne die eingestellte Zeit abzuwarten.
- **Breitengrenze:** macOS zeigt seine Reihe zwischen dem Namen der aktiven App und der Notch. Ist der versteckte Platzhalter breiter als dieser Platz, blendet macOS `«` ganz aus, und die versteckten Icons sind nicht mehr erreichbar. Der Platzhalter bleibt deshalb immer schmaler als dieser Platz. Wo der Name der App endet, liest Tresen über die Bedienungshilfen, sonst schätzt es das aus dem Namen. Kommt eine andere App nach vorne und ist der Platzhalter jetzt zu breit, misst Tresen neu. Reicht der Platz mit dieser App vorne nicht, bleiben die Icons sichtbar, bis die nächste App nach vorne kommt. Fehlt `«` trotzdem, zeigt Tresen alle Icons und versucht es später noch einmal.
- **Protokoll:** Tresen schreibt jede Entscheidung ins macOS-Log, wenige Zeilen pro Verstecken: `log show --last 1h --predicate 'subsystem == "local.tresen"'`. Abgefangene Fehler stehen dort als Fehler.

Der alte Trick, den Trenner auf 10.000 pt aufzublasen, geht unter macOS 27 nicht mehr: macOS legt dann nur dieses eine Icon in den Überlauf, der Rest bleibt sichtbar.

**Abstand:** Apps lesen die globalen Werte `NSStatusItemSpacing` und `NSStatusItemSelectionPadding` beim Start (zuerst ByHost, sonst ohne `-currentHost` geschriebene). Ein Icon ist so breit wie sein Bild plus dieser Wert. „Wie Apple“ entfernt beide Werte an beiden Stellen (AppKit nimmt dann 16), „Mittel“ setzt 8, „Eng“ 3. Eine App übernimmt die Änderung bei ihrem nächsten Start, am einfachsten also ab- und wieder anmelden. Apples eigene Symbole (WLAN, Bluetooth, Akku, Kontrollzentrum, Uhr) setzt MenuBarAgent mit fest eingebauten 16 pt Abstand, daran ändert keine Einstellung etwas.

## Stellschrauben

Neben dem Menü lassen sich ein paar Werte mit `defaults write local.tresen …` setzen:

| Schlüssel | Standard | Bedeutung |
| --- | --- | --- |
| `autoHideSeconds` | 10 | Sekunden bis zum erneuten Verstecken, 0 = nie (auch im Menü) |
| `overflowMargin` | 12 | So viele pt ist der Platzhalter breiter als der freie Platz (0 bis 200). Passt er trotzdem noch hinein, legt Tresen selbst in 20-pt-Schritten nach. |

## Skripte

Tresen hört auf die Distributed Notification `local.tresen.command`. Objekt ist `show`, `hide`, `toggle`, `log` oder `notch-demo` (alle Notch-Anzeigen nacheinander), alles andere wird ignoriert. Jedes Programm kann sie senden, deshalb gibt es keinen Befehl, der eine Einstellung dauerhaft ändert, und Tresen nimmt höchstens einen Befehl pro halbe Sekunde an. Aus dem Terminal:

```sh
echo 'import Foundation; DistributedNotificationCenter.default().postNotificationName(.init("local.tresen.command"), object: "show", deliverImmediately: true)' | swift -
```

## Entfernen

1. Auf den Strich klicken, **Beim Anmelden starten** ausschalten, Tresen beenden.
2. Wer den Abstand geändert hat, wählt vorher **Wie Apple** oder führt aus:
   `defaults -currentHost delete -g NSStatusItemSpacing; defaults -currentHost delete -g NSStatusItemSelectionPadding`.
3. `Tresen.app` löschen und `defaults delete local.tresen` ausführen.
4. Tresen unter Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen entfernen oder `tccutil reset Accessibility local.tresen` ausführen.

## Grenzen

- Getestet nur auf einem MacBook Air mit Notch, eingebautem Bildschirm, macOS 27.2.1. Externe Monitore sind nicht ausprobiert; solange der Strich auf einem Bildschirm ohne Notch steht, zeigt Tresen alles.
- Beim Klick auf `«` sieht man kurz die Einblend-Animation von macOS, bevor die Icons in der Leiste stehen.
- Passen nicht alle versteckten Icons rechts neben die Notch, bleibt der Rest hinter `«`.
- Kein „immer versteckt“-Bereich und keine Suche.
- Die Helligkeit läuft über eine private Schnittstelle, die ein macOS-Update ändern kann.
- Nicht notarisiert (siehe [Installieren](#installieren)).

## Aufbau

| Pfad | Inhalt |
| --- | --- |
| `Sources/Hider.swift` | Alle Entscheidungen zum Zeigen und Verstecken, ohne Systemzugriff |
| `Sources/LiveBar.swift` | Was die Menüleiste gerade zeigt, für `Hider` |
| `Sources/MacOSRow.swift` | Liest und schließt macOS' Reihe über die Bedienungshilfen |
| `Sources/main.swift` | Gibt Ereignisse an `Hider` und führt seine Entscheidungen aus; Menü, Abstand |
| `Sources/NotchHUD.swift` | Notch-Fenster, Federn und Zeichnen |
| `Sources/SystemEvents.swift` | Medientasten, Lautstärke, Helligkeit, Strom- und Akku-Ereignisse |
| `Sources/Rules.swift` | Entscheidungen ohne Systemzugriff, damit die Tests sie prüfen können |
| `Sources/Text.swift` | Deutsche und englische Texte |
| `icon/make_icon.swift` | Zeichnet das App-Icon (Befehl steht in `build.sh`) |
| `tools/docs/main.swift` | Rechnet die Bilder in `docs/` mit dem Zeichencode der App |
| `tests/main.swift` | Prüfungen für Schritte, Akku-Regeln, Anschlag-Feder, Medientasten, Versteck-Regeln und Warteschlange (`./build.sh test`) |
| `tests/Sim.swift` | Nachgebaute macOS-Menüleiste für die Versteck-Prüfungen |
| `tools/live/main.swift` | Prüft das laufende Tresen an der echten Menüleiste (`./build.sh live`) |
| `docs/macos-menu-bar.md` | Das gemessene Verhalten der Menüleiste, auf das sich Tresen verlässt (englisch) |

## Wie das Verstecken geprüft wird

- **Gegen ein nachgebautes macOS:** `tests/Sim.swift` baut die Menüleiste so nach, wie sie gemessen ist (siehe [docs/macos-menu-bar.md](docs/macos-menu-bar.md)), auch den Moment, in dem macOS eine neue Breite schon angebracht, die Leiste aber noch nicht neu angeordnet hat. `./build.sh test` spielt dagegen feste Abläufe durch, einen für jeden bisher behobenen Versteck-Fehler, und 300 zufällige Folgen aus Klicks, Menüs, App-Wechseln, Bildschirmwechseln, Befehlen und Pausen. Nach jedem Schritt gelten Regeln aus Sicht des Nutzers: Versteckte Icons bleiben erreichbar, kein breiter Platzhalter bleibt stehen, nichts flackert, Icons werden versteckt, wenn niemand die Leiste benutzt, und Tresen gibt nur auf, wenn Verstecken wirklich nicht geht. Eine fehlgeschlagene Folge nennt ihren Startwert und lässt sich nachspielen: `TRESEN_SEED=<Startwert> TRESEN_RUNS=1 build/tests`. Mehr Folgen: `TRESEN_RUNS=20000 build/tests`.
- **An der echten Menüleiste:** `./build.sh live` prüft das laufende Tresen. Es versteckt, klickt `«`, wartet auf das automatische Verstecken, schließt macOS' Reihe, holt eine App mit langem Namen nach vorne, schickt schnell hintereinander Befehle und prüft das Protokoll. Es braucht die Bedienungshilfen für das Terminal und bewegt die Maus nicht.

## Lizenz

[MIT](LICENSE). Tresen hat nichts mit Apple zu tun.
