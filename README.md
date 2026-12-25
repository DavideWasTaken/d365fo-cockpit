# D365FO Cockpit

Gestione locale di più clienti Dynamics 365 F&O: codice, build, server MCP e, in seguito, ambiente di test.

**In questa repo non entrano mai** codice dei clienti, file Microsoft o credenziali. In `esempi/` ci sono solo clienti finti.

## Dove stanno le cose

| Percorso | Contenuto |
|---|---|
| `C:\D365\versioni\<versione>` | File Microsoft, condivisi tra i clienti |
| `C:\D365\clienti\<nome>` | Codice, build e indice MCP di un cliente |
| `C:\D365\strumenti` | Node 24 e server MCP |
| `C:\D365\cockpit` | Questa repo |

La radice si cambia con la variabile d'ambiente `D365_ROOT`.

Il piano è in [docs/piano.md](docs/piano.md).
