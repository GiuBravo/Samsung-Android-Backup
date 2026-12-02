# Samsung Android Backup Tools

Ferramenta única em PowerShell para backup seletivo de dispositivos Android (Samsung e outros), com política versionada e suporte a **ADB**, **MTP** e pasta/disco.

> Os backups dos aparelhos ficam em `E:\Samsung\...`. Este repositório contém **apenas os scripts e regras**, não as mídias.

## Uso rápido

No PC (PowerShell), a partir desta pasta (ou de `E:\Samsung` se mantiver uma cópia):

```powershell
.\Backup-Android.ps1 Status
.\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun
.\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS"
.\Backup-Android.ps1 Backup -Transport Mtp -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"
.\Backup-Android.ps1 Classify -DeviceName "Galaxy S23 FE SM-S711B DS"
.\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone
```

`BackupRoot` padrão: `E:\Samsung`.

## Transportes (`-Transport`)

| Valor | Quando usar |
|-------|-------------|
| `Auto` (padrão) | ADB se conectado; senão MTP |
| `Adb` | Forçar Depuração USB |
| `Mtp` | Forçar Explorer/MTP (`-DeviceMatch` obrigatório) |
| `Disk` | Pasta/letra local (`-Source`) |

## Conexão recomendada: ADB

1. Ative **Opções do desenvolvedor** (7 toques em “Número da compilação”).
2. Ligue **Depuração USB** e autorize o PC.
3. Coloque o `adb` em `E:\Samsung\tools\platform-tools\` (ou PATH).
4. Confirme: `.\Backup-Android.ps1 Status` → `device` + modelo.

MTP continua disponível para copiar sem depuracão; exclusões no telefone via MTP são instáveis.

## Arquivos

| Arquivo | Função |
|---------|--------|
| `Backup-Android.ps1` | **Entrada única** |
| `backup-rules.json` | Política |
| `Backup-Rules.ps1` | Classificação |
| `lib\Backup-FromAdb.ps1` | Motor ADB (`adb pull`) |
| `Backup-FromMtp.ps1` | Motor MTP |
| `lib\Backup-FromDisk.ps1` | Motor robocopy |
| `Classify-AndroidBackup.ps1` / `Backup-AndroidDevice.ps1` | Legado / auxiliares |

## Política (resumo)

- **descartável** — nunca copiar (cache, `.Trash`, thumbnails)
- **rebaixável** — não copiar por padrão (OBB, streaming, loja…)
- **importante** — copiar sempre (Music, Download, Telegram `files`…)
- **crítico** — copiar e preservar (DCIM, WhatsApp media/databases, Documents…)

Edite `backup-rules.json` para ajustar pacotes e pastas.

## WhatsApp Databases

`CleanupWhatsAppDb` mantém apenas `msgstore.db.crypt14` (mais recente/maior útil para restore) no backup e, com ADB + `-AlsoPhone`, também no telefone.

## Relatórios

Gerados em `E:\Samsung\backup-reports\` (não versionados).
