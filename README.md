# Samsung Android Backup Tools

**Use apenas:** `Backup-Android.ps1`  
Os demais arquivos são motores internos (`lib\`, `Backup-FromMtp.ps1`) ou legado.

Backups dos aparelhos ficam em `E:\Samsung\...`. Este repositório versiona **só os scripts**.

## Comece por aqui

```powershell
cd E:\Github\GiuBravo\Samsung-Android-Backup   # ou E:\Samsung
.\Backup-Android.ps1
```

Isso mostra conexão (ADB/MTP) e um **checklist do que falta**, com os próximos comandos.

## Comandos do dia a dia

```powershell
# Ver status / o que falta
.\Backup-Android.ps1

# Simular o que ainda falta copiar
.\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun

# Copiar o que falta (Auto = ADB se disponível, senão MTP)
.\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS"

# Forçar MTP
.\Backup-Android.ps1 Backup -Transport Mtp -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"

# Limpar Databases do WhatsApp (só msgstore.db.crypt14)
.\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone
```

Durante Backup você verá fases (`1/3`, `2/3`, `3/3`) e progresso `[3/40] (7%) ...`.

## Transportes

| `-Transport` | Uso |
|--------------|-----|
| `Auto` (padrão) | ADB se conectado; senão MTP |
| `Adb` | Depuração USB |
| `Mtp` | Este Computador (exige `-DeviceMatch`) |
| `Disk` | Pasta/letra (`-Source`) |

## ADB

1. Opções do desenvolvedor → **Depuração USB**
2. `adb` em `E:\Samsung\tools\platform-tools\`
3. `.\Backup-Android.ps1` deve mostrar `[OK] ADB conectado`

## Arquivos

| Arquivo | Papel |
|---------|--------|
| **Backup-Android.ps1** | Único comando que você precisa |
| `backup-rules.json` | Política de o que copiar/pular |
| `Backup-Rules.ps1` / `lib\*` / `Backup-FromMtp.ps1` | Motores internos |
| `legacy\` | Scripts antigos (não use) |
