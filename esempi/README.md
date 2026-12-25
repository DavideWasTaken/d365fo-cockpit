# Clienti finti

Codice inventato per provare il cockpit. I due clienti hanno un package con lo **stesso nome**, `DemoBase`, ma contenuto diverso: serve a verificare che non si mescolino.

| Cliente | Package | Cosa fa |
|---|---|---|
| DemoA | `DemoBase` | Classe di rischio sul cliente, visibile nella form. Se il rischio è alto, il fido è obbligatorio |
| DemoA | `DemoExt` | Blocca le righe ordine oltre il massimo della classe di rischio. Contiene tre test |
| DemoB | `DemoBase` | Zone di consegna. Blocca gli ordini dei clienti senza zona |

Per usarli:

```powershell
C:\D365\cockpit\strumenti\nuovo-cliente.ps1 -Nome DemoA -Versione 10.0.45 -Moduli DemoBase,DemoExt
Copy-Item C:\D365\cockpit\esempi\DemoA\Metadata\* C:\D365\clienti\DemoA\src\Metadata -Recurse
C:\D365\cockpit\strumenti\compila.ps1 -Cliente DemoA
```
