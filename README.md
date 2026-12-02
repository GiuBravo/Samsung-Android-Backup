# Samsung Android Backup Tools

**Use apenas:** `Backup-Android.ps1`  
Os demais arquivos em `lib\` são motores internos.

Backups dos aparelhos ficam em `E:\Samsung\...` (e cópias em HDs externos, ex. `F:\Samsung`). Este repositório versiona **só os scripts**.

## Comece por aqui

```powershell
cd E:\Github\GiuBravo\Samsung-Android-Backup   # ou E:\Samsung
.\Backup-Android.ps1
```

Isso mostra conexão (ADB/MTP), checklist do que falta, relatórios recentes e os próximos comandos.

## Comandos do dia a dia

```powershell
# Ver status / o que falta
.\Backup-Android.ps1

# Limpar HD externo (cache/jogos/OBB) — lista, depois apaga
.\Backup-Android.ps1 Cleanup -BackupRoot "F:\Samsung" -IncludeRebaixavel
.\Backup-Android.ps1 Cleanup -BackupRoot "F:\Samsung" -IncludeRebaixavel -Execute -Fast

# Sincronizar o que falta entre HDs (sem apagar no destino)
.\Backup-Android.ps1 Sync -BackupRoot "E:\Samsung" -SyncTo "F:\Samsung" -DryRun
.\Backup-Android.ps1 Sync -BackupRoot "E:\Samsung" -SyncTo "F:\Samsung"

# Classificar pastas Android já no HD
.\Backup-Android.ps1 Classify -DeviceName "Galaxy S23 FE SM-S711B DS"

# Simular / copiar o que falta do telefone
.\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun
.\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS"

# Forçar MTP
.\Backup-Android.ps1 Backup -Transport Mtp -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"

# Limpar Databases do WhatsApp (só msgstore.db.crypt14)
.\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone
```

Durante Backup/Cleanup/Sync você verá progresso `[3/40] (7%) ...`.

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
| `backup-rules.json` | Política de o que copiar/pular/apagar |
| `Backup-Rules.ps1` / `lib\*` | Motores internos |
| `legacy\` | Scripts antigos (não use) |
