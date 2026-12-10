# Pitstop

App macOS (SwiftUI) per tenere il Mac leggero: mostra cosa consuma batteria, CPU, GPU e memoria, trova i processi dimenticati e li chiude, libera spazio su disco e gestisce le porte in ascolto. Riunisce in un'unica app Dustbuster (pulizia disco) e Port Manager (porte).

## Funzionalità

- **Prestazioni**: stato del Mac in una frase, batteria, CPU, GPU e memoria con l'andamento degli ultimi 30 minuti, e chi consuma di più.
  - **Da sistemare**: server di sviluppo rimasti accesi senza terminale, processi bloccati, schede del browser pesanti, app che consumano molto, Docker acceso senza container, simulatori iOS. Si spuntano e si chiudono con **Alleggerisci**.
  - **Consigli**: disco quasi pieno, Mac caldo, batteria bassa senza risparmio energetico, salute della batteria, troppe schede aperte, Spotlight o Time Machine al lavoro, Cestino pieno, app che impediscono lo stop, Mac acceso da settimane.
- **Porte**: processi in ascolto su TCP/UDP, esposti in rete o solo locali, da terminare al volo.
- **Manutenzione**: un tagliando del Mac con cosa fare. Batteria (salute, cicli, temperatura, alimentatore, andamento nel tempo e buone abitudini), aggiornamenti in attesa, backup di Time Machine, FileVault, firewall, SIP e Gatekeeper, salute e spazio del disco, giorni senza riavvio.
- **Foto**: nella Libreria Foto (anche iCloud, anche con "Ottimizza spazio") segnala file grandi, foto nere o sfocate, screenshot e duplicati. Si eliminano tramite Foto: finiscono in "Eliminati di recente" e la cancellazione si sincronizza su iCloud. Preseleziona solo le copie identiche, mai la migliore né i preferiti.
- **NAS**: trova da solo i NAS sulla rete (Bonjour e porte di DSM), si collega a un Synology via SSH (solo con chiave, niente password) e fa i calcoli sul NAS: spazio di volumi e cartelle condivise (a richiesta, perché su archivi grandi richiede minuti), cestini (#recycle) da svuotare, snapshot, file grandi e duplicati (stessa dimensione e MD5). I file tolti finiscono nel #recycle della loro cartella condivisa con lo stesso percorso, come fa DSM. Se ssh si chiude (Interrompi, app chiusa) il lavoro sul NAS si ferma.
- **Foto › Duplicati**: ⌘-clic su una miniatura mostra l'originale nel Finder.
- **Disco**: cache e temporanei (anche quelli lasciati da Claude Code e Codex), mappa dello spazio, file grandi e vecchi, duplicati.
- **Sistema**: disinstallazione delle app con i loro resti, elementi di avvio, spazio usato da Docker.
- Icona nella barra dei menu con CPU o consumo in batteria; avviso se un processo resta critico per oltre 3 minuti.

## Sicurezza

- Preselezionati solo i server dimenticati che usano almeno un quarto di core; il resto lo spunti tu.
- Processi di sistema e di altri utenti sono protetti. PID e ora di avvio vengono ricontrollati prima di chiudere, così non si chiude mai un processo diverso con lo stesso numero.
- Le app escono normalmente e possono chiedere di salvare. I file vanno nel Cestino; i repository git non vengono mai toccati.
- Misura ogni 3 secondi solo con la finestra in primo piano o il menu aperto, ogni 10 se la finestra si vede ma usi altro, ogni 30 se è chiusa o coperta: un'app contro i consumi non deve consumare.

## Download

Scarica `Pitstop.zip` dall'ultima [release](https://github.com/friconelli/pitstop/releases/latest), decomprimilo e trascina `Pitstop.app` in Applicazioni.

L'app è firmata ad-hoc (non notarizzata): al primo avvio fai clic destro › **Apri**, oppure esegui `xattr -dr com.apple.quarantine /Applications/Pitstop.app`.

Richiede macOS 14 o successivo.

## Aggiornamenti

L'app controlla da sola le nuove versioni su GitHub, all'avvio e poi ogni ora (al massimo una richiesta ogni 6 ore). Quando ne trova una mostra un avviso con le novità: **Aggiorna e riavvia** scarica `Pitstop.zip`, verifica che sia la stessa app con la versione attesa, sostituisce quella in uso e si riapre; **Più tardi** la ripropone al prossimo avvio.

Per pubblicare una versione (serve `gh` e un albero git pulito):

    Scripts/release.sh 1.1.0 "Novità"

## Build

    ./Scripts/build_app.sh --install

Serve Xcode. Compila in release, assembla `Pitstop.app`, la firma ad-hoc e la installa in Applicazioni.

Icona: `swift Scripts/generate_icon.swift AppIcon.iconset && iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns`.

## Prove

    Pitstop.app/Contents/MacOS/Pitstop --report               # analisi testuale, non chiude nulla
    Pitstop.app/Contents/MacOS/Pitstop --maintenance          # controlli di manutenzione
    Pitstop.app/Contents/MacOS/Pitstop --report -close <pid>  # chiude quel server dimenticato, se preselezionabile
    open -a Pitstop --args -section ports -shot /percorso/file.png

`PITSTOP_MIN_AGE=3` abbassa a 3 secondi l'età minima di un server dimenticato.

## Struttura

- `Sources/Pitstop/Performance/` — misure, analisi, dashboard e barra dei menu
- `Sources/Pitstop/Disk/` — pulizia disco (da Dustbuster)
- `Sources/Pitstop/Ports/` — porte in ascolto (da Port Manager)
- `Sources/Pitstop/Maintenance/` — controlli di manutenzione
- `Sources/Pitstop/Photos/` — pulizia della Libreria Foto (PhotoKit)
- `Sources/Pitstop/Theme.swift`, `Buttons.swift` — stile condiviso
- `Scripts/` — build, release e icona
