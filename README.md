# boot-time-win

Baca waktu boot Windows dari event log dan lihat trennya — boot kamu
makin lambat, stabil, atau makin cepat?

Windows sendiri mencatat tiap boot selesai sebagai event
**Diagnostics-Performance Event ID 100** di log
`Microsoft-Windows-Diagnostics-Performance/Operational`.
`boot-time-win` membaca event itu dan menampilkannya sebagai tabel
yang enak dibaca, bukan XML mentah di Event Viewer.

## Yang ditampilkan

- **Total** — `BootTime`, total waktu boot.
- **MainPath** — `MainPathBootTime`, sampai desktop siap dipakai.
- **PostBoot** — `BootPostBootTime`, aktivitas sesudah desktop muncul
  sampai sistem benar-benar idle (startup app, service, dll).
- **Degradation** — `BootDegradationTime` kalau Windows menandai boot
  itu mengalami degradasi performa.
- Flag **SLOW** kalau total boot melewati ambang (default 60 detik)
  dan **DEGRADED** kalau Windows menandainya.
- Ringkasan tren: rata-rata, median, tercepat, terlambat, plus
  rata-rata 3 boot terakhir vs boot-boot sebelumnya
  (`makin lambat` / `stabil` / `makin cepat`, selisih > 2 detik).

Read-only: script ini tidak mengubah apa pun.

## Cara pakai

Butuh Windows 10/11 dengan PowerShell 5.1 atau 7+. Tidak perlu
install apa-apa, cukup jalankan script-nya:

```powershell
.\boot-time-win.ps1
```

Contoh output:

```
 # Boot             Total MainPath PostBoot Degradation Flags
 - ----             ----- -------- -------- ----------- -----
 1 2026-12-18 07:02 90.0s    55.0s    35.0s       12.0s SLOW DEGRADED
 2 2026-12-17 07:05 50.0s    30.0s    20.0s           -
 3 2026-12-16 07:01 40.0s    25.0s    15.0s           -

Ringkasan 3 boot: rata-rata 60.0s, median 50.0s, tercepat 40.0s, terlambat 90.0s.
```

Opsi lain:

```powershell
# 30 boot terakhir, SLOW kalau di atas 90 detik
.\boot-time-win.ps1 -Limit 30 -SlowThresholdSec 90

# Boot 7 hari terakhir saja
.\boot-time-win.ps1 -SinceDays 7

# JSON (buat diolah script lain) / CSV
.\boot-time-win.ps1 -AsJson
.\boot-time-win.ps1 -ExportCsv boot.csv

# Semua boot yang tercatat (Limit 0 = semua)
.\boot-time-win.ps1 -Limit 0
```

Exit code: `0` ada boot yang cocok, `1` tidak ada yang cocok,
`2` salah pakai / error — enak buat dijadwalkan atau dicek script lain.

### Baca dari ekspor XML

Berguna buat menganalisis boot mesin lain, atau mengarsipkan:

```powershell
wevtutil qe Microsoft-Windows-Diagnostics-Performance/Operational /q:"*[System[(EventID=100)]]" /f:xml > boot.xml
.\boot-time-win.ps1 -InputFile boot.xml
```

## Catatan

- Kalau hasilnya kosong: log Diagnostics-Performance kadang perlu
  diaktifkan dulu, dan event pertama baru muncul setelah boot
  berikutnya. Membaca log ini kadang juga butuh **Run as
  Administrator** — script akan bilang kalau akses ditolak.
- Fast Startup membuat "boot" tidak selalu boot penuh; angka di sini
  adalah yang dicatat Windows apa adanya.
- **Belum diuji di Windows asli.** Parsing XML event (data bernama
  maupun positional), perhitungan tren, filter, JSON/CSV, dan exit
  code diuji dengan fixture di PowerShell 7.4.6 Linux
  (`tests/smoke.ps1`, 36 asersi). Jalur live `Get-WinEvent` mengikuti
  API standar, tapi belum diverifikasi di mesin Windows sungguhan.

## Test

```powershell
pwsh -File tests/smoke.ps1
```

## Lisensi

MIT — lihat [LICENSE](LICENSE).
