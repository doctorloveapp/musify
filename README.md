<div align="center">
  <img src="assets/icons/musify_icon.png" width="112" alt="Icona Musify">

# Musify

**La tua musica, le tue playlist. Un solo player per Android.**

<p align="center">
  <a href="https://github.com/doctorloveapp/musify/releases"><img src="docs/badges/version.svg" alt="Versione 11.9.9"></a>
  <a href="https://github.com/doctorloveapp/musify"><img src="docs/badges/android.svg" alt="Android 7–16"></a>
  <a href="https://flutter.dev/"><img src="docs/badges/flutter.svg" alt="Flutter con FVM"></a>
  <a href="LICENSE"><img src="docs/badges/license.svg" alt="Licenza GPL-3.0"></a>
</p>

[Download](https://github.com/doctorloveapp/musify/releases) · [Funzionalità](#funzionalità) · [Android Auto](#android-auto) · [Compilazione](#compilazione) · [Supporto](#supporto)
</div>

## Panoramica

Musify riunisce streaming, file audio locali e download in una libreria personale per Android. Playlist miste, Preferiti, testi sincronizzati e controlli multimediali condividono la stessa sessione di riproduzione. L'interfaccia Liquid Glass si adatta al colore scelto dall'utente, ai temi chiaro, scuro e nero puro.

Questo repository è un **fork indipendente di [gokadzev/Musify](https://github.com/gokadzev/Musify)**, mantenuto da **Dan King**. Il supporto di questa distribuzione è gestito esclusivamente su [doctorloveapp/musify](https://github.com/doctorloveapp/musify).

<table align="center">
  <tr><th>Home</th><th>Player</th></tr>
  <tr>
    <td align="center"><img src="docs/screenshots/screen_home.jpg" width="320" alt="Home Musify con interfaccia Liquid Glass"></td>
    <td align="center"><img src="docs/screenshots/screen_player.jpg" width="320" alt="Player Musify; l'aspetto varia con stile e tema selezionati"></td>
  </tr>
  <tr><th>Player immersivo</th><th>Radio</th></tr>
  <tr>
    <td align="center"><img src="docs/screenshots/screen_immersivo.jpg" width="320" alt="Player immersivo Musify con copertina a tutto schermo"></td>
    <td align="center"><img src="docs/screenshots/screen_radio.jpg" width="320" alt="Pagina Radio Musify con mosaico e lista dei brani"></td>
  </tr>
</table>

**Versione del codice** `11.9.9+2036` · **Package Android** `com.danilo.musify`. Le immagini illustrano l'interfaccia e possono differire in base al tema e alle preferenze. Le versioni pubblicate sono disponibili nella pagina [Release](https://github.com/doctorloveapp/musify/releases).

## Funzionalità

### Ascolto e scoperta

- Ricerca di brani, artisti, album e playlist nel catalogo musicale.
- Riproduzione in background, schermata di blocco, coda, shuffle, repeat e Recenti.
- Disattivando la riproduzione casuale, la coda conserva i brani aggiunti durante l'ascolto. Pausa, Stop e la scelta di un altro brano annullano un avvio diretto ancora in attesa.
- **Radio dal brano:** fino a 50 brani affini, con continuità audio quando il brano scelto è già in riproduzione.
- **Radio da artista:** avvio dal menu del brano o dal pulsante nella pagina Artista. Parte dai brani più famosi dell'artista e li distribuisce nella sessione insieme ad affini e collaboratori ricavati dal catalogo.
- **Radio per genere:** 19 pulsanti Glass in fondo alla Home, divisi in Mainstream, Ritmo e Atmosfera, con colori e sfumature dedicati. Avvio diretto e rifornimento della coda con brani verificati.
- **Novità:** scoperte recenti personalizzate, con verifica di ID e versioni alternative già nei Preferiti o nelle playlist. La sezione punta a 12 proposte e cerca altre uscite pertinenti quando le proposte scendono sotto 10. Gli aggiornamenti conservano le scoperte ancora valide.
- Raccomandazioni, statistiche e Time Machine, con riepiloghi di ascolto.

### Libreria e playlist

- File locali tramite MediaStore, scansione completa o per cartella, selezione prima dell'importazione e riproduzione nello stesso player.
- Playlist miste con streaming, download e identità locali `local:`.
- Preferiti, cartelle, playlist fissate, aggiornamenti immediati e evidenziazione del brano in ascolto.
- Riordino drag-and-drop di brani, Preferiti e playlist; ordine persistente.
- Copertine personalizzate e mosaici automatici persistenti con immagini uniche.
- Condivisione di playlist e Preferiti come CSV tramite il pannello Android.
- Importazione CSV, M3U/M3U8 e JSON di playlist compatibili, con anteprima di corrispondenze, ambiguità e brani mancanti.
- Ricollegamento dei file su un altro telefono e correzioni dei metadati salvate nell'app, senza riscrivere i file audio.

Rimuovere un brano dalla libreria locale elimina il riferimento in Musify, non il file sul telefono. Un backup o una playlist importata non rendono automaticamente disponibili file o download mancanti.

### Player e interfaccia

- Liquid Glass, palette di colori, Aurora e superfici adattate al tema.
- **Nero puro dalla palette Colore principale:** attiva modalità scura, superfici neutre e sfondo realmente `#000000`, senza Aurora colorata; controlli e riflessi Glass restano leggibili. La scelta persiste ed è inclusa nel backup JSON completo.
- **Player immersivo attivo di default** in Impostazioni → Preferenze quando non esiste una scelta salvata. Lo stile Originale resta selezionabile e le preferenze esistenti vengono rispettate.
- Copertina a tutto schermo, comandi Musify e contrasto locale di titolo e artista.
- Copertine discografiche da fonti pubbliche, con cache e fallback alle immagini già disponibili, incluse le miniature dei live quando mancano cover ufficiali.
- Copertine coerenti tra player immersivo, mini-player e tutte le liste brani: ricerca delle righe visibili e di poche righe vicine, selezione condivisa per brano e recupero immediato delle associazioni gia salvate. Un segnaposto neutro evita immagini provvisorie diverse. Lo stile Originale conserva il proprio percorso grafico.
- Cache persistente dedicata alle immagini immersive, con miniature su disco da 256 px e budget di 256 MiB. Riuso delle immagini della precedente cache, richieste immagini limitate a due e manutenzione separata da Android Auto, libreria e download.
- In Home, le copertine dei primi 15 Raccomandati per te vengono preparate in sottofondo senza avviare brani. Le miniature immersive compaiono senza dissolvenze artificiali; quando serve spazio su disco, le copertine grandi vengono eliminate prima delle miniature delle liste.
- Testi statici e sincronizzati, tocco sul verso per il seek e regolazione Anticipa/Ritarda di 0,5 secondi, mantenuta per brano e timeline nella sessione corrente.
- Avviso “Testi non disponibili” con caratteri grandi e contrasto locale sulla copertina.
- Font dei testi maggiorato del 30%, righe intere ai bordi e rendering dei soli versi vicini all'area visibile nello stile immersivo.
- Onda decorativa opzionale: nessuna analisi audio o permesso microfono; rispetta pausa, visibilità, ciclo di vita e riduzione delle animazioni.
- **Condividi brano** come ultima voce del menu del player, sia immersivo sia Originale: apre la condivisione Android con il link YouTube diretto. La voce non compare per file locali.
- Timer di spegnimento, equalizzatore, SponsorBlock e qualità audio consultabile.

Il cambio di stile conserva posizione, coda, timer e testi attivi. Le fonti esterne non garantiscono copertine o testi per ogni registrazione; intro diverse nei videoclip possono richiedere una correzione manuale dei tempi.

### Affidabilità e impostazioni

- **Precedente** usa la voce più recente della cronologia quando la coda non ha un brano precedente. Con **Ripeti tutto**, dalla prima posizione passa all'ultimo brano della coda.
- La ricerca conserva i risultati anche se il conteggio delle visualizzazioni è incompleto. Lo spostamento tra cartelle conserva l'ultima versione della playlist personale, compresi i brani locali aggiunti nel frattempo.
- SponsorBlock sospende le richieste per i download quando è disattivato o l'app è in modalità offline.
- Con **Salta brani non riproducibili** attivo, Musify salta i brani dichiarati indisponibili. Se la richiesta viene rifiutata (HTTP 401 o 403) o il servizio limita le richieste (429), la coda si ferma sul brano scelto. **Riprova** o **Play** avviano un nuovo tentativo sullo stesso brano. La coda si ferma anche dopo tre errori consecutivi temporanei o di causa incerta.
- **Recupero dello streaming.** Se la pagina YouTube manca di alcuni metadati, Musify verifica lo stato e l’identità del video. In caso di guasto temporaneo durante il caricamento, precaricamento e lettore condividono un solo nuovo tentativo dopo 800 ms. Cambiare brano, mettere in pausa o fermare la riproduzione annulla il recupero in attesa. Se la riproduzione è già iniziata, Musify prova a riprendere dalla posizione raggiunta quando possibile.
- **Verifica dello stream.** Se il catalogo conferma il brano e la verifica dell'indirizzo audio restituisce HTTP 403, Musify richiede fino a due nuovi indirizzi allo stesso client dopo 800 ms e 1,6 s, prima delle alternative disponibili. Il recupero riguarda solo il brano richiesto in riproduzione. Se il lettore si unisce a un precaricamento durante la verifica del secondo client, Musify conserva i tentativi ancora disponibili per il brano selezionato. Restano esclusi i rifiuti del catalogo, i limiti di servizio e i contenuti soggetti a restrizioni.
- **Precaricamento.** Musify prepara gli indirizzi dei prossimi tre brani con al massimo due richieste in parallelo. La riproduzione riutilizza le richieste già in corso per lo stesso brano e le stesse impostazioni. Il buffer audio iniziale Android resta di 2,5 secondi, con 3 secondi per la ripresa dopo un’interruzione.
- **Diagnostica.** Se il problema persiste, usa **Impostazioni → Altri → Copia log** prima di chiudere Musify. Le voci `[audio]` distinguono precaricamento, riproduzione e recupero e indicano la fase e i tempi della richiesta, il client tentato, lo stato di riproducibilità disponibile e la ragione per cui il fallback non si è attivato. Controlla il contenuto prima di condividerlo e ometti informazioni personali.
- I filtri avanzati stream YouTube sono opzionali e disattivati di default. Danno priorità a visionOS e Android. iOS Producer viene valutato come ultima alternativa entro il tempo residuo, solo dopo due conferme di riproducibilità prive di un formato audio utilizzabile.
- Cache degli URL audio con controllo della scadenza effettiva, margine di sicurezza e timeout di verifica. URL e header dei client restano associati; una verifica tardiva non elimina una voce appena aggiornata.
- Controllo aggiornamenti configurabile, indirizzato soltanto a questo repository; nessuna richiesta quando disabilitato e avviso non bloccante una sola volta per sessione.
- Pulizia della sola cache ricostruibile, senza eliminare libreria, playlist, Preferiti, download o miniature Android Auto.
- Backup Hive compatibile e JSON completo e versionato, con anteprima e conferme di ripristino.

## Radio da artista e per genere

### Radio da artista

Dal menu condiviso dei brani scegliere **Avvia radio da artista**, subito dopo **Avvia radio dal brano**. In alternativa usare il pulsante nella pagina Artista: i due ingressi condividono lo stesso generatore e la pagina riusa i dati già caricati.

L'identità proviene dal catalogo musicale. I brani già salvati senza ID artista riusano il servizio della pagina Artista. Gli alias di ricerca vengono ricondotti all'ID canonico del catalogo; una corrispondenza incerta fra omonimi viene rifiutata. Il primo brano appartiene all'artista scelto; i suoi brani tornano nel corso della lista, alternati con contenuti provenienti da relazioni del catalogo. Non viene richiesta una selezione manuale del brano iniziale.

### Radio per genere

All'avvio di una radio, Musify prova in ordine fino a tre candidati entro 12 secondi. Attiva la nuova coda quando la prima sorgente è pronta. Se nessun candidato parte, conserva la coda precedente. Una radio avviata dal brano già in riproduzione può continuare dalla stessa sorgente senza interromperlo.

La sezione è **in fondo alla Home**, dopo tutte le sezioni preesistenti. Un tocco prepara e avvia la radio; il pulsante indica quale genere è in caricamento. Non apre menu o schermate intermedie.

| Gruppo | Generi |
| --- | --- |
| Mainstream · rosso | Pop, Pop Italiano, Rock, Hard Rock, Metal, Cantautori, Punk |
| Ritmo · blu | Rap, R&B, Dance, House, Funky, Reggaeton, Reggae |
| Atmosfera · giallo | Jazz, Blues, Musica Classica, Colonne Sonore / Soundtrack, Country |

Ogni voce usa una sfumatura della propria famiglia, con testo adattato al tema chiaro o scuro. Cantautori indica il catalogo italiano. Funky usa una raccolta Funk classica dedicata, senza confonderla con Phonk o Funk brasiliano.

Le fonti sono raccolte editoriali pubbliche di YouTube Music con identificativi ammessi esplicitamente. Fra queste: *Italian Pop Hits*, *Italian Singer-Songwriters*, *Rock Hits*, *Essential Hard Rock*, *Essential Heavy Metal*, *Hip-Hop Classics*, *Dance Hits*, *House Music Deep Dive*, *Old-School Funk*, *Essential Jazz*, *Essential Classical* e *Country Hits*.

All'avvio della radio l'app ricontrolla il titolo della raccolta e ammette i **singoli brani effettivamente contenuti**, attraverso il relativo identificativo di playlist. Non usa il genere presunto dell'artista, ricerche generiche di brani o parole presenti nel titolo. Preferiti e Recenti possono ordinare soltanto candidati già ammessi. La Home non attende richieste di catalogo per mostrare i comandi; una fonte non più disponibile produce un messaggio, senza riempitivi.

Ogni radio apre la propria **pagina con titolo, mosaico Musify e lista dei brani**. La lista della radio per genere si aggiorna durante i rifornimenti mantenendo stabile la copertina della sessione. Le righe conservano evidenziazione del brano corrente, riproduzione e menu condiviso. Se avviata dal Player a schermo intero, la pagina viene preparata sotto di esso, senza chiuderlo.

Ogni avvio mescola i candidati verificati e favorisce quelli non presenti nella precedente creazione dello stesso genere durante la sessione dell'app. Con almeno due brani validi cambia anche il primo brano rispetto all'avvio precedente. I rifornimenti sono mescolati e mantengono la deduplica per ID e registrazione; gli artisti vengono alternati quando il catalogo lo permette. Su cataloghi limitati gli stessi brani possono ricomparire fra radio diverse, con ordine variabile. Una nuova scelta invalida le risposte precedenti. L'autoplay generico non riempie le radio di genere: esauriti i brani verificabili, compare un avviso e l'ascolto termina alla fine della coda. Non vengono ripristinate le Web radio.

La riproduzione in corso continua durante la preparazione. Offline, annullamento, errore di catalogo o assenza di risultati validi non sostituiscono la coda attiva. Dimensioni e disponibilità dipendono dalle fonti: non vengono aggiunti riempitivi per raggiungere un numero fisso di brani. Le tre funzioni radio riusano lo stesso player.

## Backup e trasferimento

In **Impostazioni → Crea backup** scegliere esplicitamente il formato, quindi **Continua**:

| Formato | File | Impiego |
| --- | --- | --- |
| Compatibile con la 11.7.8 | `user.hive` e `settings.hive` | Trasferimento con il formato Hive storico |
| Completo | Un file `.json` | Esportazione portabile e versionata di libreria, impostazioni trasferibili e nuovi dati supportati |

**Ripristina dati utente** presenta la stessa scelta prima del selettore. Per Hive selezionare entrambi i file nello stesso passaggio: se ne manca uno, il ripristino non procede. Per il formato Completo selezionare un solo JSON e controllare l'anteprima prima di confermare. I vecchi backup restano leggibili.

Sul nuovo dispositivo i file locali devono essere presenti e ricollegati tramite corrispondenze confermate; i casi ambigui richiedono una scelta. Conservare una copia del backup fuori dal telefono. Non pubblicare backup personali, chiavi di firma o credenziali nel repository.

## Android Auto

Sul cruscotto sono disponibili **Playlist**, **Preferiti** e **Radio**. La scheda Radio raggruppa i 19 generi della Home in **Mainstream**, **Ritmo** e **Atmosfera**. Toccare un genere avvia la relativa radio con il motore già usato sul telefono. I brani locali restano riproducibili dalle playlist e dai Preferiti che li contengono. Le miniature sono servite dal provider dedicato e le liste grandi usano metadati compatti.

La ricerca del genere ha un limite di 18 secondi. Se manca la connessione, il catalogo non restituisce brani o la riproduzione non parte, Musify segnala la causa nella sessione multimediale. **Riprova** ripete la selezione dello stesso genere sui sistemi che mostrano l’azione. In alternativa, toccare di nuovo il genere. Pausa e Stop annullano una ricerca in corso. Nei log, gli eventi `radio.search` e `radio.start` riportano genere, tempi ed esito del tentativo.

Per rendere visibile un APK installato da GitHub:

1. Aprire **Impostazioni Android → Dispositivi connessi → Android Auto**, oppure cercare Android Auto nelle impostazioni del telefono.
2. Scorrere fino a **Versione** e toccare ripetutamente il numero di versione, normalmente dieci volte, fino alla conferma delle impostazioni sviluppatore.
3. Aprire il menu **⋮ → Impostazioni sviluppatore** di Android Auto.
4. Abilitare **Origini sconosciute**, quindi verificare che Musify sia consentita in **Personalizza Avvio app**.
5. Ricollegare il telefono all'auto e aprire Musify dall'elenco delle applicazioni multimediali.

La guida è disponibile anche in **Impostazioni → Altri → Android Auto**. Nomi e percorsi possono cambiare con il dispositivo; consultare la [documentazione Android Auto](https://developer.android.com/training/cars/testing#test-using-a-real-vehicle). Consentire soltanto APK di provenienza attendibile. Non è richiesta la modifica delle opzioni USB per il normale utilizzo in auto.

## Installazione e aggiornamenti

Scaricare l'APK appropriato dalla pagina [Release](https://github.com/doctorloveapp/musify/releases). Per Samsung Galaxy S26 utilizzare la variante **ARM64** quando disponibile.

Un aggiornamento in-place richiede lo stesso package e lo stesso certificato di firma della versione installata. Non disinstallare l'app per risolvere un errore di aggiornamento senza prima creare un backup: la disinstallazione può eliminare i dati dell'app.

Musify richiede accesso alla rete per il catalogo e alle risorse audio per la scansione locale: su Android 13+ usa `READ_MEDIA_AUDIO`, sulle versioni precedenti i permessi di lettura compatibili. La scansione parte soltanto dopo la concessione del permesso. Download e contenuti devono essere usati nel rispetto dei diritti applicabili e delle condizioni delle relative sorgenti.

## Compilazione

Il progetto usa **FVM** e la versione Flutter fissata in `.fvmrc`. Evitare di aggiornare l'SDK globale di altri progetti.

```console
fvm use
fvm flutter pub get
fvm flutter gen-l10n
fvm flutter analyze
fvm flutter test
```

Per una release ARM64 offuscata:

```console
fvm flutter build apk --release --flavor github --target-platform android-arm64 --obfuscate --split-debug-info=build/symbols/11.9.9
```

Output Flutter: `build/app/outputs/flutter-apk/app-github-release.apk`. Conservare privatamente i simboli per la diagnosi dei crash. Configurare la firma locale con il proprio keystore e `android/key.properties`, senza inserirli in Git. Per aggiornare un'installazione esistente deve essere riutilizzato il relativo certificato.

### Verifica delle modifiche

I test delle radio usano cataloghi e trasporti simulati: verificano identità, ammissione per genere, deduplica, rifornimento, risposte tardive, modalità offline e continuità di Radio dal brano. I test grafici verificano anche i fallback artwork e il comportamento delle interfacce coinvolte. Non sostituiscono le prove sul dispositivo e in auto.

Non sono richiesti nuovi account, credenziali, provider musicali, permessi Android o un secondo motore audio per le radio della 11.8.3.

## Supporto

- Bug e richieste: [GitHub Issues](https://github.com/doctorloveapp/musify/issues).
- Contributi: [Pull request](https://github.com/doctorloveapp/musify/pulls) con descrizione e verifiche pertinenti.
- Contatto: [doctorloveapp@gmail.com](mailto:doctorloveapp@gmail.com).

Per segnalare un problema indicare versione, dispositivo, versione Android, passaggi riproducibili e un log depurato da dati personali. Il progetto originale non gestisce l'assistenza per questo fork.

## Credits e licenza

Musify nasce dal lavoro di **Valeri Gokadze** e dei [contributori di gokadzev/Musify](https://github.com/gokadzev/Musify/graphs/contributors). Questo fork conserva gli avvisi di copyright nei sorgenti e riconosce l'architettura e le funzionalità originali su cui è costruito.

Mantenimento del fork: **Dan King** · [doctorloveapp/musify](https://github.com/doctorloveapp/musify).

Distribuito secondo **GPL-3.0**. Consultare [LICENSE](LICENSE) per il testo legale originale e [NOTICE.md](NOTICE.md) per le attribuzioni aggiuntive. Le dipendenze conservano le proprie licenze. Il nome di un servizio o la disponibilità di una fonte pubblica non implicano affiliazione o approvazione da parte del relativo fornitore.
