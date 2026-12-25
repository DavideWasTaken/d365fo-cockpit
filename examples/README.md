# Fictitious clients

Invented code used to try the cockpit. Both clients own a package with the **same name**, `DemoBase`, and different content. If anything leaked from one client to the other, it would show here.

| Client | Package | What it does |
|---|---|---|
| DemoA | `DemoBase` | Adds a risk class to customers and to the customer form. High risk customers need a credit limit |
| DemoA | `DemoExt` | Blocks sales lines above the maximum of the customer's risk class. Includes three SysTest methods |
| DemoB | `DemoBase` | Adds delivery zones. Blocks sales orders of customers without a zone |

```powershell
.\scripts\new-client.ps1 -Name DemoA -Version 10.0.45 -Packages DemoBase,DemoExt
Copy-Item .\examples\DemoA\Metadata\* C:\D365\clients\DemoA\src\Metadata -Recurse
.\scripts\build.ps1 -Client DemoA
```
