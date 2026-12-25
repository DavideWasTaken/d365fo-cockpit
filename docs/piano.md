# D365FO Cockpit: piano

Una app locale per gestire più clienti Dynamics 365 F&O: codice, build, server MCP e ambiente di test.
Stato: **piano approvato il 25/12/2026, fasi 0 e 1 in corso**.

## Decisioni proposte

| Tema | Scelta | Perché |
|---|---|---|
| Tipo di app | Servizio locale su Windows, aperto in Chrome su `http://localhost:4700` | Deve lanciare TF.exe, il compilatore X++ e Docker, che stanno su Windows. Dentro un contenitore non li raggiungerebbe facilmente |
| Electron | No, per ora | Aggiunge solo la finestra. Si può mettere dopo sopra la stessa app |
| Docker | Solo per far girare Dynamics | È il compito della repo trovata |
| Tecnologia | Node 24 e TypeScript, interfaccia React | Il server MCP richiede Node 24. Sul PC c'è la 22: la 24 va affiancata |
| Repo | `DavideWasTaken/d365fo-cockpit`, privata | Nome libero sul tuo account |
| Claude | Collegato con il server MCP, non dentro la app | Claude Code e Claude Desktop hanno già la chat. Una chat interna si può aggiungere dopo |
| Codice dei clienti | Mai nella repo | Nella repo solo app, script e clienti finti |

## Come si usa

1. **Aggiungi cliente:** nome, indirizzo Azure DevOps, ramo, versione, package.
2. **Versione:** se è già sul PC viene proposta. Se manca, l'app elenca i file da scaricare da LCS. Li scarichi tu, l'app li riconosce, li controlla e li estrae.
3. **Get Latest:** con l'account di quel cliente. Prima mostra eventuali modifiche locali.
4. **Apri cliente:** parte il suo server MCP, su una porta sua.
5. **Lavora:** pulsante per aprire Claude Code già collegato a quel cliente. Più clienti aperti insieme.
6. **Compila**, poi **Avvia Dynamics** e apri l'ambiente in Chrome.

## Separazione tra clienti

```
C:\D365\
  versioni\10.0.45\        standard Microsoft, condiviso
  clienti\<nome>\
    cliente.json           versione, ramo, package, porte
    src\  build\  out\     codice e build
    mcp\                   configurazione e indice MCP
```

- Ogni cliente ha cartella, workspace TFVC, porta MCP, contenitore e database propri.
- I server MCP ascoltano solo su questo PC.
- Le credenziali restano cifrate da Windows, una per cliente. Le inserisci tu nell'app, mai in chat.
- Il check-in parte solo con una tua conferma, dopo aver visto file e commento.

## Server MCP

- Si usa il pacchetto npm originale, a versione fissata, senza copiarne il codice. Prevede già più istanze.
- **Gli strumenti non si scelgono uno per uno.** Ci sono due profili: `core` (18 strumenti) e `full`. `core` esclude `validate_code`, quindi si parte da `full`.
- TFVC, query SQL e trace restano spenti: compaiono solo se configurati. Il Get Latest lo fa l'app.
- Se servirà un taglio più preciso, l'app potrà filtrare la lista degli strumenti.
- Indice: 2-3 GB per cliente, più circa 0,5 GB di etichette in 4 lingue. La documentazione indica da 10-15 minuti a 1-2 ore per crearlo.
- Da provare: creare l'indice dello standard una volta per versione, copiarlo e aggiungere solo le custom. Il risparmio sarebbe di tempo, non di spazio.
- Funziona con Claude Code e con le app che accettano server locali. Una chat nel browser non raggiunge il PC: servirebbe esporlo su internet, e con codice dei clienti lo sconsiglio.

## Ambiente Dynamics per cliente

La repo Docker crea già, per ogni istanza, un contenitore e un database separati, e accetta la cartella del codice custom. L'app chiamerebbe:

```powershell
.\New-D365FoInstance.ps1 -Name rossi -Version 10.0.2345.233 -HttpsPort 18443 -CustomModels RossiBase,RossiExt -ModelSourceRoot C:\D365\clienti\Rossi\src\Metadata
```

**Il punto incerto:** la repo si aspetta i file Microsoft da un ambiente UDE, che non hai. L'idea è ricostruire la stessa cartella dal pacchetto completo LCS. Contiene sorgenti e motore, ma non è provato che basti. Per questo si prova presto, prima di costruirci sopra l'interfaccia.

Servono anche SQL Server Developer, un database vuoto da LCS, Azure CLI, Docker in modalità contenitori Windows e una registrazione app Entra ID per il login.

## Fasi

| Fase | Risultato | Fatta quando |
|---|---|---|
| 0. Repo | Repo privata, struttura, script già provati, clienti finti | I due clienti finti si compilano dalla repo |
| 1. Prova MCP | Due server MCP insieme sui clienti finti | Claude trova in ognuno solo le sue custom, più lo standard |
| 2. Prova Dynamics | Un ambiente con il cliente finto | Si apre in Chrome e la custom funziona. Altrimenti si documenta il blocco e si decide |
| 3. App | Clienti, versioni, build, MCP, sessioni | Si fa tutto da Chrome senza script |
| 4. Azure DevOps | Account per cliente, Get Latest, modifiche, check-in | Provato su un progetto di test, non di un cliente |
| 5. Dynamics nell'app | Avvia, ferma, aggiorna custom, lancia test | Due clienti finti in esecuzione insieme |
| 6. Primo cliente vero | Un cliente autorizzato | Solo dopo il suo ok scritto |

Le fasi 1 e 2 vengono prima dell'app perché possono cambiare il progetto.

## Limiti di questo PC

- **Disco: è il blocco principale.** Su C: restano circa 19 GB. Bastano per le fasi 0 e 1 con un indice alla volta, forse due. Per la fase 2 ne servono circa 60.
- **Consiglio:** SSD da 1 TB dedicato, NVMe se la scheda madre lo permette. Il disco D: è probabilmente troppo lento.
- **RAM, 32 GB:** ogni Dynamics acceso usa circa 2 GB più SQL Server, ogni server MCP circa 1,5 GB. Due o tre clienti insieme sono realistici, da misurare.

## Da decidere

1. Ok a nome, repo privata e app locale in Chrome?
2. Prendi l'SSD, o liberi spazio su C:?
3. In quale tenant registrare l'app Entra ID? Serve solo dalla fase 2.

Con il primo ok partono le fasi 0 e 1. Comprendono l'installazione di Node 24 affiancato e del pacchetto MCP. SQL Server, Docker e i file LCS richiedono un ok a parte.
