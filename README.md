<div align="center">
  <img src="assets/icons/musify_icon.png" width="128" alt="Icona Musify">

  # Musify

  **Streaming, playlist e musica locale in un unico player per Android.**

  [![Versione](https://img.shields.io/badge/versione-11.7.8-gold?style=flat-square)](https://github.com/doctorloveapp/musify/releases/latest)
  [![Android](https://img.shields.io/badge/Android-7--16-black?style=flat-square&logo=android)](https://github.com/doctorloveapp/musify)
  [![Flutter](https://img.shields.io/badge/Flutter-3.47.2-02569B?style=flat-square&logo=flutter)](https://flutter.dev/)
  [![Licenza](https://img.shields.io/github/license/doctorloveapp/musify?style=flat-square&color=D4AF37)](LICENSE)
  [![Release](https://img.shields.io/github/v/release/doctorloveapp/musify?style=flat-square&color=D4AF37)](https://github.com/doctorloveapp/musify/releases/latest)
</div>

## Panoramica

Questo repository è un **fork indipendente** di [gokadzev/Musify](https://github.com/gokadzev/Musify), il progetto creato da **Valeri Gokadze** con il contributo della sua comunità. Questa distribuzione è mantenuta da **Dan King** nel repository [doctorloveapp/musify](https://github.com/doctorloveapp/musify). Riunisce riproduzione in streaming, download offline, playlist personalizzate e file audio presenti sul dispositivo, offrendo la stessa coda e gli stessi controlli indipendentemente dall'origine del brano.

La release corrente usa il package Android `com.danilo.musify`, supporta Android da 7 a 16 e include un'integrazione MediaStore proprietaria progettata e collaudata su Android 16.

<table align="center">
  <tr>
    <th>Home</th>
    <th>Player</th>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/screen_home.jpg" width="320" alt="Schermata Home di Musify con interfaccia Liquid Glass"></td>
    <td align="center"><img src="docs/screenshots/screen_player.jpg" width="320" alt="Player di Musify 11.7.8 con interfaccia Liquid Glass e onda decorativa"></td>
  </tr>
</table>

## Credits e origine del fork

Il merito del progetto Musify originale, della sua architettura e delle funzionalità da cui questo fork deriva spetta a **Valeri Gokadze** e ai [contributori del progetto originale](https://github.com/gokadzev/Musify/graphs/contributors). Questo fork conserva gli avvisi di copyright nei sorgenti e il testo originale della licenza GPL-3.0. L'attribuzione aggiuntiva è documentata anche in [NOTICE.md](NOTICE.md).

Le principali divergenze di questo fork sono la libreria audio locale tramite MediaStore e bridge Kotlin, le playlist miste e le copertine dinamiche, il riordino drag-and-drop, la condivisione/importazione CSV, il browser musicale per Android Auto, la Home centrata sull'ultima playlist personale e il controllo aggiornamenti discreto riferito a questo repository.

**Supporto e segnalazioni di questo fork:** aprire [issue](https://github.com/doctorloveapp/musify/issues) o [pull request](https://github.com/doctorloveapp/musify/pulls) esclusivamente su `doctorloveapp/musify`. Per contattare direttamente il manutentore: [doctorloveapp@gmail.com](mailto:doctorloveapp@gmail.com). Il repository originale non è il canale di assistenza per questa distribuzione.

## Funzionalità

### Riproduzione e catalogo

- ricerca e riproduzione di musica online tramite un player basato su `audio_service` e `just_audio`;
- coda condivisa, Play, Pausa, Shuffle, Repeat, Recenti e controlli multimediali di sistema;
- opzione **Salta brani non riproducibili**, persistente e disattivata per impostazione iniziale, con avanzamento automatico e avviso discreto in caso di errore;
- download e ascolto offline dei contenuti remoti;
- radio, testi statici e sincronizzati opzionali, SponsorBlock ed equalizzatore con preset;
- **Radio dal brano**: fino a 50 brani affini, avvio dal menu condiviso, continuità del brano attivo e pagina dedicata con mosaico;
- filtri stream YouTube opzionali DRM/OTF/DRC, disattivati di default, con suggerimento non bloccante in caso di stream non riproducibile;
- statistiche di ascolto, riepiloghi e Time Machine;
- riproduzione in background e controlli dalla schermata di blocco.

### Manutenzione YouTube 11.6.2

La `11.6.2+2015` incorpora tre correzioni circoscritte, selezionate dopo un avviso della sentinella: niente cache per script player scaricati con errore HTTP o vuoti; esclusione dei formati quando il solver JavaScript già configurato fallisce; selezione automatica dei brani correlati senza live o durate note fuori dall'intervallo 30 secondi–8 minuti. La durata sconosciuta resta ammessa; brani e radio avviati manualmente non sono limitati.

Le due protezioni JavaScript sono preventive: il fork non attiva un nuovo solver e il normale percorso senza solver resta invariato. Non cambiano chiavi API, header/client, impostazioni o default dell'autoplay. I filtri avanzati rimangono OFF di default. Questi interventi non garantiscono l'eliminazione di ogni 403 o restrizione del servizio.

La [revisione tecnica completa](docs/upstream-reviews/2026-11-15.md) documenta diff, benefici, esclusioni e test. Nessun merge integrale o aggiornamento automatico del codice da parte della sentinella.

## Musica locale

- importazione dei file audio indicizzati da Android MediaStore;
- scansione completa del dispositivo oppure selezione di una cartella specifica;
- ricerca e selezione multipla nei risultati della scansione;
- libreria persistente dei brani importati nel box Hive `localLibrary`;
- riproduzione diretta degli URI `content://`, senza copiare, spostare o eliminare i file originali;
- rimozione non distruttiva dei riferimenti dalla libreria;
- identità namespaced `local:` compatibili con player, Preferiti, playlist, coda e Android Auto;
- gestione fail-closed dei permessi `READ_MEDIA_AUDIO` e `READ_EXTERNAL_STORAGE`, con query MediaStore eseguite soltanto dopo il consenso esplicito.

### Playlist e Libreria

- playlist personalizzate contenenti insieme brani online, offline e locali;
- aggiunta dei nuovi brani in prima posizione e aggiornamento immediato della schermata aperta;
- durata complessiva nota nelle playlist personali/online e nei Preferiti, aggiornata insieme alla raccolta e mostrata in minuti oppure ore/minuti;
- evidenziazione visiva del brano attualmente in riproduzione nelle playlist e nei Preferiti;
- aggiunta simultanea di tutti i brani di una playlist ai Preferiti;
- copertine automatiche persistenti con immagini uniche e layout adattivo 2×2, diviso in due o singolo;
- supporto per cover personalizzate, che hanno sempre precedenza sul mosaico automatico;
- riordino drag-and-drop dei brani, dei Preferiti e delle playlist personali con salvataggio immediato in Hive;
- cartelle, playlist fissate e card Home dedicata all'ultima playlist personale riprodotta;
- condivisione delle playlist e dei Brani Preferiti come file CSV tramite lo Share Sheet Android;
- importazione di playlist da CSV Musify o Spotify con matching per ID, titolo e artista.

### Integrazione e interfaccia

- Android Auto con navigazione standard di Playlist, Preferiti e Musica locale, miniature dei brani e mosaici delle playlist;
- interfaccia Liquid Glass 2.0 con sfondo Aurora statico, superfici colorate dal tema, riflessi direzionali, profondità multilivello e blur selettivo;
- player a schermo intero in stile Liquid Glass, con copertina incorniciata, controlli circolari, titolo su due righe e barra delle azioni satinata;
- onda decorativa opzionale nel Player, attiva di default, con colori del tema e animazione sospesa quando non serve;
- Material UI, colori dinamici, tema nero e interfaccia adattiva;
- palette di 52 colori con rosso rubino, viola, lilla, grigi e blu profondi;
- localizzazione automatica basata sulla lingua del dispositivo;
- backup e ripristino dei dati trasferibili;
- controllo aggiornamenti GitHub configurabile, indicatore nelle Impostazioni e singola SnackBar per sessione, anche con risposta di rete successiva al caricamento della Home;
- sezione Home **Novità**, tra Time Machine e Raccomandati per te, con un obiettivo di dodici scoperte recenti personalizzate ed esclusione dei brani già posseduti;
- compatibilità da Android 7 ad Android 16;
- nessuna pubblicità e nessun abbonamento.

## Menu brani e apertura album

Dalla **11.7.0+2016**, il Player dispone di un pulsante **⋮** in alto a destra, allineato alla chiusura e realizzato con gli stessi controlli Liquid Glass. Apre il menu condiviso con le liste dei brani, senza interferire con copertina, flip dei testi o controlli inferiori.

La prima voce è **Vai all'album**, al posto di **Riproduci successivo**. Se il riferimento album è già nei metadati viene riutilizzato; altrimenti il lookup parte dall'esatto ID del brano, non da una ricerca approssimativa per titolo. Le richieste uguali vengono condivise, le cache RAM sono limitate e un risultato tardivo non apre una pagina dopo il cambio brano o la chiusura del contesto.

Quando l'album è pronto, il Player si chiude e viene mostrata la pagina album esistente. Per contenuti senza un album disponibile compare una SnackBar non bloccante. I file locali non mostrano album, artista o download remoto; nel Player non sono presenti rimozione dalla playlist, rinomina o altre azioni prive di contesto esplicito. La navigazione online non avvia lookup quando è attiva la modalità offline.

## Manutenzione 11.7.8

La 11.7.8+2021 parte dalla 11.7.7 Modificata, collaudata sul Samsung S26. Rafforza il recupero dei dati e le operazioni interrotte.

- Il ripristino verifica strettamente entrambi i backup Hive prima di sostituirli. Un file troncato viene rifiutato, un backup vuoto viene respinto se cancellerebbe dati esistenti e un errore durante installazione o riapertura provoca il ripristino dei due originali.
- Una playlist risulta disponibile offline soltanto quando ogni brano è disponibile. I download riusciti vengono conservati e il tentativo successivo riprende dai mancanti. L’annullamento appartiene a ogni operazione, con file temporanei separati e pubblicazione coordinata con la cancellazione dei download.
- L’importazione CSV verifica i metadati dei brani locali anche quando coincide l’ID MediaStore. Se esistono più registrazioni plausibili, il brano resta da risolvere. Un riferimento locale irrisolto rimane nell’elenco dei mancanti.
- Novità mantiene il caricamento in corso quando cambiano gli ascolti recenti. Una modifica alle raccolte filtra immediatamente le proposte e consente di riprendere una richiesta annullata senza applicare l’attesa prevista per gli errori remoti.
- In caso di errore nell’avvio dei servizi essenziali, una schermata localizzata permette di riprovare prima di aprire il player.
- I vecchi link playlist risolvono al massimo tre brani in parallelo e rispettano un budget di tempo. L’utente conferma un risultato parziale prima dell’importazione. Zero risultati validi lascia la Libreria intatta.
- Il registro diagnostico conserva gli eventi recenti entro 300 voci e 128 Ki caratteri, mantenendo il contatore complessivo.
- Il Play di Novità avvia tutta la lista visibile dal primo brano, nell’ordine mostrato.

Le nuove indicazioni di recupero sono disponibili nelle 21 lingue supportate. **Il collaudo funzionale della 11.7.8 sul Samsung S26 è stato completato con esito positivo**, confermato dall’utente il 3 dicembre 2026.

## Novità 11.7.7 — durata delle raccolte e scoperte musicali

Le playlist personali e online, gli album aperti nella stessa pagina e i **Brani Preferiti** mostrano la durata complessiva conosciuta subito dopo il numero dei brani. Il badge riusa lo stile esistente e va a capo centrato quando manca spazio. Somma i metadati disponibili di brani remoti, scaricati e locali, senza avviare richieste di rete per quelli mancanti. Non mostra secondi: per esempio `42 min`, `18h 25m` oppure `<1 min` per una durata positiva inferiore al minuto. Resta nascosto soltanto quando la raccolta è vuota o non contiene alcuna durata positiva nota; aggiunte e rimozioni lo aggiornano immediatamente.

La Home mantiene l'ordine **Playlist suggerite → Time Machine → Novità → Raccomandati per te**. Novità punta a **dodici proposte**: parte dagli artisti ascoltati e apprezzati e amplia la ricerca agli artisti affini del catalogo YouTube Music. Incrocia le tracce delle uscite recenti con pubblicazioni YouTube degli ultimi **180 giorni**, provenienti dai canali degli artisti o corrispondenti al loro nome ufficiale. Le proposte usano le normali righe brano: riproduzione, Preferiti, playlist e menu contestuale.

Il ranking combina affinità, freschezza e popolarità. Alla prima rilevazione usa le visualizzazioni rapportate all'età della pubblicazione; quando due rilevazioni in cache sono disponibili usa anche la crescita osservata. È una selezione personalizzata, **non una classifica ufficiale YouTube**. Non vengono utilizzati servizi Apple, nuove chiavi API o un nuovo provider audio.

Preferiti e tutte le playlist dell'utente, comprese cartelle e raccolte online salvate, alimentano l'indice di esclusione. Sono esclusi identità già presenti, titoli normalizzati e versioni live/acustiche/remaster, file `local:` e dirette. Il confronto sui titoli è volutamente conservativo e può scartare anche omonimi: privilegia l'assenza di ripetizioni. Non riconosce acusticamente registrazioni con metadati completamente diversi. Se l'app non può verificare una playlist online o i metadati necessari, non pubblica proposte potenzialmente già possedute. Se i candidati verificabili sono meno di dieci, mostra soltanto quelli validi, senza riempire la sezione con brani estranei.

Novità viene caricata **dopo il primo frame**, con richieste limitate e un budget di lavoro di 18 secondi, senza attese sulla Home o popup. Una cache generica di sei ore evita richieste a ogni apertura e viene filtrata nuovamente rispetto alla libreria corrente. Dopo un tentativo senza risultati, una pausa minima di 15 minuti evita ripetizioni ravvicinate. Offline non avvia il caricamento remoto; errori e timeout lasciano utilizzabile l'intera Home. Solo dodici righe possono essere visualizzate, isolate dal resto della pagina con `RepaintBoundary`; nessun blur aggiuntivo o analisi audio.

## Onda decorativa e aggiornamenti — dalla 11.7.5

In **Impostazioni > Preferenze > Onda animata nel player**, un nuovo interruttore persistente controlla tre curve morbide sovrapposte, con estremità sfumate e colori derivati dal **Colore principale**. È **attivo per impostazione iniziale**. Il disegno conserva anche le tinte neutre e adatta la luminosità alla modalità chiara, scura o nero puro, senza aggiungere uno sfondo al Player.

L'onda occupa esclusivamente lo spazio libero tra i controlli e le azioni inferiori: copertina, slider e pulsanti mantengono le dimensioni previste. Si riduce o scompare se manca spazio, in orizzontale o con caratteri ingranditi. È una decorazione, **non una rappresentazione del segnale audio**: non analizza, scarica o decodifica file e non richiede microfono o nuovi permessi.

L'animazione funziona soltanto durante la riproduzione pronta. Pausa e buffering la fermano; Player coperto, app in background e schermo spento arrestano il ticker. La rimozione delle animazioni di sistema mantiene una forma statica; disattivare l'interruttore elimina sia il disegno sia l'animazione. Il disegno è isolato in un `RepaintBoundary`: nessun blur aggiuntivo, ricostruzione del Player o layout a ogni frame.

Il controllo aggiornamenti continua a usare esclusivamente [doctorloveapp/musify](https://github.com/doctorloveapp/musify/releases/latest). L'avviso non bloccante ora richiede un frame anche quando la UI è inattiva: una nuova versione rilevata dopo l'apertura della Home viene segnalata nella stessa sessione. L'avviso non si ripete ricreando la navigazione e viene rinviato al ritorno in primo piano se necessario. Controllo disattivato significa **nessuna richiesta di rete**; una risposta ancora pendente viene scartata se nel frattempo l'opzione è disabilitata. Le richieste simultanee restano condivise, con timeout di 12 secondi e gestione silenziosa degli errori.

Questa release non cambia il motore audio, Android Auto, Kotlin, MediaStore, Radio, testi, playlist o la politica proxy. Non introduce dipendenze né migrazioni dei dati: aggiunge soltanto una preferenza opzionale nel box delle impostazioni.

## Radio dal brano — 11.7.3

**Release stabile e funzionante: collaudo sul dispositivo confermato dall'utente il 1 dicembre 2026.** La conferma della 11.7.3+2018 si aggiunge alle verifiche automatiche riportate sotto.

La **11.7.3+2018** rafforza la pertinenza musicale: i suggerimenti vengono ora dal catalogo YouTube Music con tipo musicale e collegamento all'artista espliciti. Podcast, video generici, pubblicità e righe senza evidenza musicale vengono esclusi prima di entrare nella lista o diventare seed di espansione. Le registrazioni live finite restano ammesse. Se il catalogo non risponde, la Radio non ripiega sui video correlati generici di YouTube: usa i risultati musicali disponibili oppure comunica l'indisponibilità. Non applica blacklist di parole che penalizzerebbero titoli musicali legittimi.

Rimangono invariati il limite di 50, la deadline di 12 secondi, l'espansione L2 adattiva, la regola discografica, la continuità audio e il mosaico validato introdotti nella 11.7.2. L'accuratezza dipende comunque dai metadati del catalogo; nessun controllo di questo tipo può garantire una classificazione perfetta dei contenuti pubblicati.

### Migliorie grafiche e di raccolta della 11.7.2

**Variante Ottimizzata, versione invariata 11.7.2+2017:** deadline di generazione di **12 secondi** ed espansione adattiva di livello 2, a gruppi di tre fino a nove candidati, soltanto finché mancano brani e tempo disponibile. Filtri, deduplicazione, varietà e regola discografica restano invariati. Il mosaico verifica le immagini effettivamente decodificate, confronta anche immagini simili provenienti da URL diversi e sostituisce quelle mancanti provando risoluzioni alternative e l'intera lista. Le quattro immagini validate sono conservate per la sessione, senza riscaricamenti o icone sostitutive. Se la fonte non fornisce fisicamente quattro immagini distinte e raggiungibili, vengono mostrate soltanto quelle verificate, senza duplicarle. Sfondo del titolo sempre aderente con padding 10 px, ora meno trasparente (opacità 75–82%). File: `Musify-11.7.2-arm64-Ottimizzata.apk`.

**Release stabile, verificata dall'utente nei primi test reali sul dispositivo.** La rifinitura grafica mantiene la versione **11.7.2+2017**: lo sfondo del titolo è limitato alla label con **10 pixel di padding**, più trasparente, lasciando libera la copertina. APK aggiornato: `Musify-11.7.2-arm64-Modificata.apk`. Su richiesta dell'utente non sono state ripetute le suite per questa sola modifica visiva.

Dal menu **⋮** di un brano online, nelle liste o nel Player, scegliere **Avvia radio dal brano**, dopo album e artista. Durante la creazione compare uno spinner con **Annulla**: musica e coda attive restano inalterate fino alla preparazione della selezione. Annullamento, modalità offline o indisponibilità producono un avviso discreto.

Se il seed è già in riproduzione, la radio aggiorna la coda senza ricaricarne la sorgente o azzerarne la posizione, anche nei primi secondi. Su un brano diverso parte dal seed. Avviando dal Player, questo resta aperto: abbassandolo si trova la pagina Radio sottostante. Dalle liste si apre direttamente la pagina con il mini-player esistente.

La selezione comprende il seed e fino a 49 suggerimenti: correlati diretti, espansione controllata e un contributo moderato di Preferiti/recenti. Confronta ID e titolo/artista per evitare versioni ripetute; esclude dirette e contenuti molto lunghi, ammettendo registrazioni live con durata finita. Quando il catalogo lo consente, fra le posizioni 20 e 30 distribuisce brani dell'artista dallo stesso album, da un album precedente e dall'ultimo album distinto. Assenze e timeout lasciano disponibili i candidati validi già raccolti; non è garantito raggiungere sempre 50 brani.

La pagina mostra una copertina rettangolare con immagini uniche stabili per la sessione, titolo su sfumatura scura e lista con evidenziazione del brano corrente. La Radio non è una playlist personale e non sostituisce **Ultima Playlist** in Home. Al termine rispetta Repeat e l'Autoplay configurato. Richiede rete e non è proposta per file locali o dirette; le radio Internet preesistenti restano separate.

## Manutenzione selettiva 11.7.0

- Raccomandazioni: playlist incomplete ignorate senza perdere i risultati validi; sorgenti recenti, candidati deduplicati, esclusione dei brani sorgente e timeout di dieci secondi per sorgente, con risultati tardivi isolati.
- Preferiti: i token temporanei delle operazioni concluse vengono rilasciati, senza perdere la protezione dei like/unlike fuori ordine.
- SponsorBlock: segmenti validati, ordinati e uniti; inizio arrotondato per difetto e fine per eccesso. Un errore HTTP non viene salvato come assenza confermata di segmenti.
- Testi statici: cache RAM separata e limitata, assenze valide cinque minuti, richieste condivise e guardie contro risposte tardive. Il percorso sincronizzato e i suoi toggle restano invariati.
- Playlist offline: riuso degli ID già in memoria, mantenendo i controlli dei file locali e delle playlist ibride.

Le cinque manutenzioni sono adattate dallo [snapshot upstream e9e4b094](https://github.com/gokadzev/Musify/tree/e9e4b094d9e057bd2bf62114f55d9dc4ec6653f7), senza sostituire i servizi del fork. Il cleanup generico all'avvio era già implementato: è stato verificato ed esteso nei test, non duplicato. Nessun aggiornamento della baseline della sentinella, dei pacchetti YouTube, dei client/header o della politica proxy.

## Resilienza del player

In **Impostazioni > Preferenze**, **Salta brani non riproducibili** abilita il passaggio al prossimo elemento della coda quando un contenuto non può essere caricato o la riproduzione fallisce. La scelta viene salvata in Hive e vale per playlist, Preferiti e coda manuale. Quando avviene un salto, una SnackBar informa l'utente senza interrompere la navigazione.

Il player mantiene il tentativo di rinnovo dell'URL prima di rinunciare a uno stream. Gli errori duplicati non producono salti multipli; a fine coda o dopo un giro di soli brani non disponibili con Repeat All, l'ascolto si ferma. Con l'opzione disattivata il player resta sul brano fallito. Il cambio manuale di brano annulla il recupero dell'operazione precedente.

## Testi sincronizzati e fallback statico

Dalla `11.6.1+2014`, **Impostazioni > Testi sincronizzati** è **attivo di default quando la preferenza non esiste**. Una scelta già salvata, incluso OFF, viene rispettata durante l'aggiornamento. Quando abilitato, il retro della copertina segue la riga del testo, consente di toccarla per eseguire il seek e offre una regolazione temporale di 0,5 secondi. Lo scorrimento manuale sospende temporaneamente l'inseguimento automatico. Il tema scelto dall'utente e il player Liquid Glass restano invariati.

Il percorso sincronizzato usa LRCLIB e ripiega sulle fonti testuali statiche quando non trova timestamp utilizzabili. Disabilitando il toggle resta il percorso statico preesistente. Se tutte le fonti sono irraggiungibili o non hanno il brano, viene mostrato lo stato di testo non disponibile: la riproduzione non dipende dalla disponibilità dei testi.

Il recupero parte solo aprendo il pannello dei testi, non scorrendo le playlist. Le richieste identiche sono condivise; la cache è limitata a 50 risultati in RAM, con validità di 6 ore per i successi e 5 minuti per le assenze, e il nuovo recupero ha un budget complessivo di 15 secondi. Non viene creata una libreria di testi offline. I risultati dipendono dai metadati e dalla disponibilità dei provider: versioni live, remix o file locali con informazioni incomplete possono non avere sincronizzazione.

Modelli, parser LRC e parte del recupero sono adattati dal [progetto originale](https://github.com/gokadzev/Musify/commit/247476cb66af), mantenendone attribuzioni e licenza. La fonte dei testi è indicata nella vista.

## Filtri avanzati stream YouTube

In **Impostazioni > Avanzate > Abilita filtri avanzati stream YouTube** è possibile attivare l'esclusione dei formati DRM, OTF e DRC prevista dalla patch upstream. Il toggle è **disattivato di default**, persiste in Hive e può essere disabilitato in caso di incompatibilità. Agisce sulle nuove risoluzioni: non riavvia il brano in corso. Il percorso avanzato usa una cache URL/header separata da quella standard, senza cancellare i record precedenti.

In caso di errore terminale di uno stream online, incluso un 403, un avviso non bloccante suggerisce di provare il filtro se è spento. Non viene attivato automaticamente: il suggerimento è limitato a uno ogni due minuti, fino a tre per sessione, e non riguarda il semplice fallimento del prefetch dei brani successivi. I filtri possono aiutare la compatibilità, ma non eliminano ogni restrizione e non garantiscono di evitare la classificazione del traffico come automatizzato.

La stessa opzione abilita un fallback finito visionOS → Android e associa agli URL gli header del client che li ha generati, mantenendoli coerenti per riproduzione online, download e validazione cache. Cookie, autorizzazioni e host estranei sono esclusi. I tentativi hanno un budget limitato e si interrompono su timeout, 429 o restrizioni esplicite. OFF conserva il client e i retry standard.

Sono aggiornati anche i parser dei dati iniziali JSON, le date relative e i layout playlist, con pagination WEB_REMIX oltre 200 brani e fallback web per uploads/mix. Le patch provengono dallo [snapshot upstream revisionato](https://github.com/gokadzev/Musify/tree/86fcaaf2664708c9fc8548f9b99f1ddd1e525257), non da un merge integrale.

I proxy restano esclusivamente opt-in. Per i proxy abilitati è mantenuta la verifica TLS e vengono validati gli endpoint pubblici; la verifica usa connessioni separate dal client attivo. Nessuna attivazione implicita del proxy.

## Manutenzione automatica della cache

Una volta per avvio, dopo il primo frame, Musify elimina dal solo box generico `cache` le voci con timestamp invalido o più vecchie di 30 giorni. Le operazioni sono coordinate per preservare scritture recenti; la manutenzione cede periodicamente l'event loop e gli errori non bloccano l'avvio. Non vengono cancellati file, artwork Android Auto, download, impostazioni, playlist, Preferiti o libreria locale. I normali TTL restano invariati.

## Musica locale

Il flusso è disponibile in:

`Impostazioni > Musica locale`

Da questa sezione è possibile:

1. avviare a schermo intero una scansione completa della raccolta audio;
2. selezionare a schermo intero una singola cartella fra quelle indicizzate da MediaStore;
3. cercare per titolo, nome file, artista, album, cartella o percorso e selezionare i file da importare;
4. aprire **Visualizza brani importati**;
5. riprodurre un brano, aggiungerlo ai Preferiti o inserirlo in una playlist;
6. rimuovere un riferimento dalla libreria senza cancellare il file fisico.

Al termine di un'importazione riuscita, la schermata dei risultati si chiude automaticamente e torna alla pagina **Musica locale**.

Ogni file riceve un'identità stabile e namespaced:

```text
local:<volume-media-store>:<media-store-id>
```

Questo formato impedisce collisioni con gli identificativi dei servizi online. I riferimenti vengono salvati nel box Hive `localLibrary`; Musify non elimina né modifica il file audio originale.

## Playlist personali e condivisione CSV

La card **Ultima Playlist** nella Home mostra sempre l'ultima playlist personale effettivamente avviata. L'ascolto successivo di un brano singolo, dei Preferiti, della musica locale o di una playlist suggerita non sostituisce questo riferimento. Titolo e copertina seguono in tempo reale le modifiche della playlist; se la playlist viene eliminata, la card torna allo stato vuoto.

Le viste delle playlist osservano direttamente i `ValueNotifier` della Libreria. Quando un brano viene aggiunto o rimosso, l'elenco aperto viene aggiornato immediatamente senza riavviare l'app. Il brano attualmente caricato nel player è evidenziato sia nella pagina della playlist sia nei **Brani Preferiti**; il confronto usa l'identità source-aware e riconosce anche gli ID locali `local:`.

### Copertine dinamiche

Se non è stata scelta una cover manuale, Musify salva nella playlist la selezione usata per la copertina automatica. Le immagini vengono deduplicate e il layout si adatta al contenuto:

| Copertine uniche disponibili | Layout |
| ---: | --- |
| 4 o più | mosaico 2×2 con quattro immagini |
| 2 o 3 | divisione in due riquadri |
| 1 | immagine singola a tutto riquadro |
| 0 | icona playlist predefinita |

La selezione resta stabile fra rebuild e riavvii. Una cover impostata dall'utente ha sempre la precedenza.

### Riordino persistente

- Dal menu di una playlist personale, **Ordina brani** apre la schermata drag-and-drop dedicata.
- Lo stesso comando è disponibile anche nel dialog aperto dalla **matita** della playlist, come accesso aggiuntivo.
- Nei **Brani Preferiti**, la **matita** accanto a Condividi apre il riordino dei brani. Riproduci e Condividi restano accessibili sulla stessa riga.
- Nella sezione **Libreria > Le mie Playlist**, il comando **Ordina playlist** consente di modificare nello stesso modo l'ordine delle playlist personali.
- Ogni spostamento viene salvato immediatamente nel box Hive `user`; ID, metadati, brani e cartelle non vengono ricreati né migrati.

Il comando **Condividi** nella pagina di una playlist e il pulsante dedicato nella raccolta **Brani Preferiti** creano un file CSV UTF-8 e aprono lo Share Sheet di sistema. I Preferiti condivisi possono essere importati su un altro dispositivo come una normale playlist. Il file contiene, nell'ordine salvato in Hive:

```text
Track Name, Artist Name, Track ID, Source, Album, Duration
```

Virgole, virgolette, testo Unicode e ritorni a capo vengono codificati secondo il formato CSV. Lo stesso file può essere scelto nella funzione **Importa playlist da Spotify** già presente nell'app: Musify usa prima gli ID esatti, risolve i riferimenti `local:` contro la libreria locale del dispositivo e usa titolo/artista come fallback. Il CSV contiene soltanto metadati e non incorpora né copia i file audio.

### Permessi Android

| Versione | API | Permesso richiesto |
| --- | ---: | --- |
| Android 7–12L | 24–32 | `READ_EXTERNAL_STORAGE` |
| Android 13–16 | 33–36 | `READ_MEDIA_AUDIO` |

Il permesso viene richiesto soltanto in seguito a un'azione esplicita dell'utente. La query MediaStore viene eseguita esclusivamente dopo la conferma del grant sia nel codice Dart sia nel bridge Kotlin.

## Interfaccia Liquid Glass

La release 11.5.1 introduce il sistema **Liquid Glass 2.0**, progettato per aumentare profondità e materialità mantenendo leggibilità e fluidità sia in modalità scura sia in modalità chiara:

- un campo Aurora statico a più gradienti offre al vetro colori reali da rifrangere senza animazioni o repaint continui;
- la tinta scelta dall'utente genera automaticamente varianti vivide, profonde e speculari che colorano il vetro invece di limitarsi a icone e pulsanti;
- AppBar principali, navigazione inferiore, mini-player, dialog di conferma e card Home usano un blur reale limitato e ritagliato;
- le superfici premium combinano riflessi radiali, bordo direzionale, ombra ambientale colorata e ombra di profondità esterna al clipping;
- le altre card, i menu, i bottom sheet e le righe delle Impostazioni simulano la rifrazione mediante trasparenze e gradienti, senza moltiplicare i filtri GPU;
- il master `assets/icons/musify_launcher_master_glass.png` alimenta icone launcher legacy, adaptive foreground, maschera monocromatica e asset interno in tutte le densità Android;
- nessun `BackdropFilter` viene creato nelle liste di brani, playlist o risultati di ricerca;
- colori e opacità si adattano a modalità chiara, scura e nero puro;
- il contrasto fra testo e superficie vitrea è verificato automaticamente rispetto alla soglia WCAG AA di 4,5:1.

Il sistema è concentrato nel componente riutilizzabile `lib/widgets/liquid_glass.dart`; non modifica modelli, persistenza, motore audio, MediaStore o servizi Android Auto.

### Player a schermo intero

Dalla `11.5.4+2012`, il player riprende il linguaggio visivo della Home con controlli circolari in vetro, riflessi direzionali, ombre diffuse e una copertina incorniciata. Play/Pausa è il comando principale; Shuffle, Precedente, Successivo e Repeat restano immediatamente accessibili. Il colore scelto nelle Impostazioni si riflette nelle superfici, nei bordi e nella barra di avanzamento, sia in modalità chiara sia scura.

Il titolo dispone di due righe e il nome dell'artista conserva il collegamento alla sua pagina. Download, timer, aggiunta a playlist, coda, testi e Preferiti rimangono nella barra inferiore satinata. La copertina continua a ruotare per mostrare i testi; radio e brani locali mantengono le azioni pertinenti alla loro origine.

Il layout usa lo spazio realmente disponibile e supporta smartphone compatti, landscape, tablet e testo ingrandito. I comandi principali mantengono un'area di tocco di almeno 48 punti logici. Per limitare il lavoro della GPU, i pulsanti e la cornice simulano la rifrazione con gradienti statici: l'unico blur aggiunto dal player è circoscritto alla barra inferiore. La progressione del brano aggiorna un sottoalbero isolato, senza ridisegnare copertina e controlli.

## Android Auto

Musify espone un `MediaBrowserService` attraverso `audio_service` e rende navigabili dal sistema dell'auto tre categorie principali:

- Playlist;
- Preferiti;
- Musica locale.

Le voci restituiscono elementi browsable o playable standard, supportano i comandi della sessione multimediale e la ricerca vocale. Ogni brano espone la propria copertina anche nelle liste di navigazione; le playlist senza cover manuale usano lo stesso mosaico adattivo 4/2/1 dell'app. La musica locale è mostrata soltanto quando il relativo permesso è già stato concesso sul telefono; Android Auto non tenta di aprire dialog di autorizzazione sul cruscotto.

### Attivare la build GitHub in Android Auto

La build APK scaricata da GitHub è installata manualmente, al di fuori di uno store riconosciuto da Android Auto. Per renderla disponibile sul cruscotto:

1. sul telefono aprire **Impostazioni**, cercare **Android Auto** e aprire le relative impostazioni;
2. scorrere fino a **Informazioni**, toccare **Versione** per mostrare *Versione e informazioni sulle autorizzazioni*, quindi toccare quella sezione 10 volte e confermare l'attivazione della modalità sviluppatore;
3. aprire il menu con i tre puntini in alto a destra e scegliere **Impostazioni sviluppatore**;
4. scorrere verso il basso e attivare **Origini sconosciute**;
5. disconnettere e riconnettere Android Auto. Musify sarà disponibile tra le app multimediali.

La stessa procedura è disponibile nell'app in **Impostazioni > Altri > Android Auto**. Abilitare le origini sconosciute esclusivamente per APK provenienti da repository attendibili. Per eventuali differenze fra versioni di Android Auto, consultare la [guida ufficiale ai test su un veicolo reale](https://developer.android.com/training/cars/testing#test-using-a-real-vehicle).

### Artwork nelle liste dell'auto

Il sottosistema artwork, invariato dalla release 11.4.4, usa un `ContentProvider` dedicato e URI locali opachi nel formato:

```text
content://com.danilo.musify.androidauto.artwork/art/<sha256>
```

Questa architettura segue le indicazioni Android per le app multimediali in auto: le immagini non vengono inserite come bitmap nelle transazioni Binder e gli URL remoti non vengono inviati direttamente al sistema di infotainment. Il provider restituisce JPEG quadrati da 512 px, applica il crop centrale, genera i mosaici lato nativo e conserva una cache persistente con limite di 96 MB.

Gli elementi delle liste sono trasferiti come descrizioni compatte: titolo, artista, album, ID namespaced e URI locale dell'artwork. URL originali, percorsi di riproduzione e metadati interni restano nel modello dell'app e vengono risolti soltanto quando l'utente avvia un brano. In questo modo anche le raccolte molto grandi restano sotto il limite Binder e conservano il caricamento progressivo delle miniature.

La strategia è ibrida:

- le sorgenti vengono registrate immediatamente, senza bloccare la costruzione dell'albero multimediale;
- la pre-cache parte all'inizializzazione e viene aggiornata quando cambiano playlist, Preferiti, Recenti, download o libreria locale;
- le prime 24 copertine di ogni raccolta e le prime 12 playlist vengono registrate con priorità, con un massimo di due download simultanei;
- un'immagine non ancora in cache viene risolta su richiesta dal provider;
- ogni sorgente è limitata a 8 MB, accetta soltanto HTTPS o URI locali autorizzati e viene ridimensionata prima di essere consegnata all'auto;
- le immagini duplicate vengono eliminate prima della composizione del mosaico.

Il provider non sostituisce né modifica `AudioService`: riproduzione, sessione multimediale, bridge MediaStore e ricerca conservano il percorso già collaudato. I riferimenti tecnici principali sono [Display media artwork](https://developer.android.com/training/cars/media/create-media-browser/media-artwork), [Content styles](https://developer.android.com/training/cars/media/create-media-browser/content-styles) e la [personalizzazione HMI di Android Automotive OS](https://source.android.com/docs/automotive/hmi/media/customization).

Il Manifest include il descrittore automotive `<uses name="media"/>`, il servizio media esportato, il receiver dei pulsanti multimediali e un'icona vettoriale monocromatica per l'interfaccia dell'auto.

## Aggiornamenti

Il controllo aggiornamenti consulta esclusivamente:

```text
https://api.github.com/repos/doctorloveapp/musify/releases/latest
```

Il comportamento è intenzionalmente non invasivo:

- nessun popup bloccante viene mostrato all'avvio;
- se **Controllo aggiornamenti automatici** è disabilitato non viene eseguita alcuna richiesta;
- il tag della release viene confrontato semanticamente con la versione installata;
- quando è disponibile una versione più recente compaiono un indicatore nelle Impostazioni e uno SnackBar non bloccante all'apertura;
- il pulsante dello SnackBar o il tap sull'indicatore apre la release nel repository ufficiale di questa distribuzione.

## Requisiti di sviluppo

- Flutter `3.47.2`;
- Dart `3.13.2`;
- FVM consigliato;
- Android SDK 36;
- Java 17;
- NDK `28.2.13676358` per la build Android configurata.

Il vincolo Dart del progetto è:

```yaml
sdk: ">=3.13.0 <4.0.0"
flutter: ^3.47.2
```

## Configurazione con FVM

```bash
git clone https://github.com/doctorloveapp/musify.git
cd musify
fvm install 3.47.2
fvm use 3.47.2
fvm flutter pub get
fvm flutter gen-l10n
```

Avvio del flavor GitHub:

```bash
fvm flutter run --flavor github
```

Avvio del flavor F-Droid:

```bash
fvm flutter run --flavor fdroid
```

## Build

Build APK GitHub:

```bash
fvm flutter build apk --release --flavor github
```

Build ARM64 offuscata per Samsung Galaxy S26, mantenendo il `versionCode` dichiarato nel `pubspec.yaml`:

```powershell
fvm flutter build apk --release --flavor github `
  --target-platform android-arm64 `
  --obfuscate `
  --split-debug-info=artifacts/symbols/11.7.8-build2021/android-arm64
```

L'APK viene prodotto in `build/app/outputs/flutter-apk/app-github-release.apk`. Le dipendenze native possono includere librerie accessorie di altre ABI anche con `--target-platform android-arm64`: l'artefatto finale in `artifacts/` viene ripacchettizzato per la sola `arm64-v8a`, riallineato e rifirmato con il certificato originale. Non modificare lo ZIP dopo la firma. Non aggiungere `--split-per-abi`: Flutter applica agli APK split un offset numerico specifico per ABI. La release `11.7.8+2021` incrementa il `versionCode` a `2021`, rispetto al `2020` della base 11.7.7 Modificata.

La directory indicata con `--split-debug-info` contiene la mappa necessaria a simbolizzare gli stack trace della build offuscata. Deve essere archiviata in modo sicuro insieme alla release e non pubblicata come allegato scaricabile. Esempio:

```bash
fvm flutter symbolize \
  -i crash_stacktrace.txt \
  -d artifacts/symbols/11.7.8-build2021/android-arm64/app.android-arm64.symbols
```

Build APK F-Droid:

```bash
fvm flutter build apk --release --flavor fdroid
```

### Firma della release

Le chiavi private non fanno parte del repository. Per una build release locale creare `android/key.properties` con questa struttura:

```properties
storeFile=app/key.jks
storePassword=<password-keystore>
keyPassword=<password-chiave>
keyAlias=<alias>
```

Collocare quindi il proprio keystore in `android/app/key.jks`. Entrambi i file sono esclusi dal controllo versione e non devono essere pubblicati.

## Qualità e test

Prima di creare una release eseguire:

```bash
fvm flutter gen-l10n
fvm flutter analyze
fvm flutter test
fvm flutter build apk --release --flavor github
fvm flutter build apk --release --flavor fdroid
```

La release **11.7.8+2021** parte dalla **11.7.7 Modificata**, collaudata dall’utente sul Samsung S26. I test di regressione comprendono i casi di backup danneggiati, rollback, riconoscimento locale nel CSV, download parziali e annullati, caricamento di Novità, recupero dell’avvio, conferma delle importazioni parziali e limite del registro diagnostico.

Verifiche locali della 11.7.8 completate il 3 dicembre 2026.

- **359 test Flutter superati**, inclusi 24 nuovi casi di regressione; ulteriore verifica finale dei 18 test dei servizi della manutenzione.
- Localizzazioni generate per tutte le 21 lingue, analisi statica con zero segnalazioni e 18 test Python della sentinella superati.
- **530 file tracciati protetti con SHA-256 invariato** rispetto alla base, inclusi handler e browser Android Auto, Kotlin, MediaStore, Radio, onda, tema, testi, aggiornamenti, proxy e sentinella. La funzione di pulizia della cache è stata confrontata separatamente.
- APK ARM64 offuscata con simboli separati e certificato Dan King originale. Package, versione 11.7.8, codice 2021, firme v2/v3, allineamento ZIP e segmenti ELF a 16 KiB verificati. Sezioni debug e Build ID assenti da `libapp.so`.

Artefatto locale verificato della release

```text
artifacts/Musify-11.7.8-build2021-samsung-s26-arm64-obfuscated.apk
SHA-256 F9BBBC3FF9032DDD21CBA037863078BAA4C348B9392F8A61684CF405DC31873D
```

Il file corrisponde alla versione stabile Android **11.7.8+2021**, collaudata dall’utente con esito positivo sul Samsung S26 il 3 dicembre 2026. La precedente 11.7.7 Modificata, con 335 test e impronta `CB2129E1…`, è la base della manutenzione. L’APK può aggiornare l’app in-place con la stessa firma. Il collaudo funzionale si aggiunge alle verifiche locali descritte sopra. Un benchmark strumentale a 120 Hz resta da eseguire.

Il vecchio workflow automatico `release.yml` è stato rimosso dal manutentore. Questa manutenzione conserva i workflow correnti. Nessuna GitHub Action remota o pubblicazione è stata eseguita durante la preparazione dell’APK.

## Architettura della musica locale

```text
UI importazione
      │
      ▼
LocalAudioService ─────► Hive localLibrary
      │
      ├────► LocalTrackAdapter ─────► modello brano Musify
      │
      ▼
LocalAudioDataSource
      │
      ▼
Bridge Kotlin ─────► ContentResolver / MediaStore
```

Componenti principali:

| Percorso | Responsabilità |
| --- | --- |
| `lib/services/local_audio_service.dart` | permessi, scansione, importazione e persistenza |
| `lib/services/local_audio_data_source.dart` | contratto astratto della sorgente locale |
| `lib/services/media_store_audio_data_source.dart` | comunicazione con il bridge Android |
| `lib/utilities/local_track_adapter.dart` | conversione dei record MediaStore |
| `lib/utilities/song_source.dart` | origine e identità dei brani |
| `lib/services/audio_service.dart` | player, coda, background e Android Auto |
| `lib/services/android_auto_artwork_service.dart` | registrazione URI, deduplicazione e pre-cache degli artwork per l'auto |
| `android/app/src/main/kotlin/com/danilo/musify/AndroidAutoArtworkProvider.kt` | caricamento, crop, mosaici e cache JPEG nativa per Android Auto/AAOS |
| `lib/screens/local_audio_import_page.dart` | accesso e riepilogo della libreria locale |
| `lib/screens/local_audio_scan_page.dart` | scansione full-screen, ricerca, selezione e importazione |
| `lib/screens/user_songs_page.dart` | elenco dei brani importati |
| `lib/services/playlists_manager.dart` | ordine playlist e metadati delle cover generate |
| `lib/utilities/playlist_cover.dart` | selezione persistente degli artwork del mosaico |
| `lib/screens/playlist_reorder_page.dart` | riordino drag-and-drop dei brani |
| `lib/screens/library_playlist_reorder_page.dart` | riordino drag-and-drop delle playlist personali |
| `lib/utilities/playlist_csv.dart` | codifica e parsing CSV condivisi fra export e import |
| `lib/services/playlist_sharing.dart` | file temporaneo e apertura dello Share Sheet |
| `lib/screens/import_spotify_playlist_page.dart` | import CSV Musify/Spotify e matching per ID/metadati |
| `lib/widgets/liquid_glass.dart` | mesh gradient, superfici vitree modulari e blur selettivo mobile |

Il player è basato su `audio_service` e `just_audio`. Un adapter converte i record locali nel contratto dati già utilizzato dall'app, evitando percorsi separati per coda, playlist e Preferiti.

## Compatibilità

| Configurazione | Valore |
| --- | --- |
| Package GitHub | `com.danilo.musify` |
| Package F-Droid | `com.danilo.musify.fdroid` |
| `minSdk` | 24 — Android 7 |
| `compileSdk` | 36 — Android 16 |
| `targetSdk` | 36 — Android 16 |
| Versione | `11.7.0+2016` |

## Download e segnalazioni

- [Scarica l'ultima release](https://github.com/doctorloveapp/musify/releases/latest)
- [Segnala un problema](https://github.com/doctorloveapp/musify/issues)
- [Proponi una modifica](https://github.com/doctorloveapp/musify/pulls)

Quando viene segnalato un problema relativo alla musica locale, indicare versione Android, produttore del dispositivo, stato del permesso audio e passaggi necessari a riprodurre l'errore. Non pubblicare path personali o file audio protetti.

## Manutenzione

**Dan King**<br>
GitHub: [@doctorloveapp](https://github.com/doctorloveapp)<br>
Email: [doctorloveapp@gmail.com](mailto:doctorloveapp@gmail.com)<br>
Repository: [doctorloveapp/musify](https://github.com/doctorloveapp/musify)

## Licenza

Musify è distribuito secondo i termini della [GNU General Public License v3.0](LICENSE). Il testo della licenza è conservato **senza modifiche** rispetto al progetto di partenza; la dichiarazione del fork si trova in [NOTICE.md](NOTICE.md), non nelle clausole legali. Le distribuzioni e le modifiche devono rispettare la GPL, rendere disponibile il codice sorgente corrispondente e conservare gli avvisi di copyright e licenza presenti nei file sorgente e nelle dipendenze.

## Esclusione di responsabilità

Musify non ospita né distribuisce contenuti audio protetti. I brani online, i file locali, i marchi e i relativi metadati appartengono ai rispettivi titolari. L'utente è responsabile dell'utilizzo dell'app nel rispetto delle leggi applicabili, del diritto d'autore e delle condizioni dei servizi utilizzati.

Il software viene fornito senza garanzie. Il manutentore non incoraggia la violazione del copyright e non assume responsabilità per usi impropri dell'applicazione o delle integrazioni di terze parti.
