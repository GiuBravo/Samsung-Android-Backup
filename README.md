# Samsung Android Backup Tools

Ferramenta única em PowerShell para backup seletivo de dispositivos Android (Samsung e outros), com política versionada e suporte a **ADB**, **MTP** e pasta/disco.

> Os backups dos aparelhos ficam em `E:\Samsung\...`. Este repositório contém **apenas os scripts e regras**, não as mídias.

## Uso rápido

No PC (PowerShell), a partir desta pasta (ou de `E:\Samsung` se mantiver uma cópia):

```powershell
.\Backup-Android.ps1 Status
.\Backup-Android.ps1 Backup -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun
.\Backup-Android.ps1 Backup -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"
.\Backup-Android.ps1 Classify -DeviceName "Galaxy S23 FE SM-S711B DS"
.\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone
```

`BackupRoot` padrão: `E:\Samsung` (pasta onde ficam as pastas por dispositivo).

## Conexão recomendada: ADB

MTP funciona para copiar, mas é frágil para apagar arquivos no telefone.

1. Ative **Opções do desenvolvedor** (7 toques em “Número da compilação”).
2. Ligue **Depuração USB**.
3. Aceite a autorização no celular.
4. Coloque o `adb` em `tools\platform-tools\` (Android platform-tools) ou no PATH.
5. Confirme com `.\Backup-Android.ps1 Status`.

## Arquivos

| Arquivo | Função |
|---------|--------|
| `Backup-Android.ps1` | **Entrada única** (Status / Backup / Classify / CleanupWhatsAppDb) |
| `backup-rules.json` | Política: descartável / rebaixável / importante / crítico |
| `Backup-Rules.ps1` | Funções de classificação |
| `Backup-FromMtp.ps1` | Motor MTP |
| `lib\Backup-FromDisk.ps1` | Motor robocopy (letra de unidade / pasta) |
| `Classify-AndroidBackup.ps1` | Classificador (legado / usado pelo modo Classify) |
| `Backup-AndroidDevice.ps1` | Atalho legado para backup em disco |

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
