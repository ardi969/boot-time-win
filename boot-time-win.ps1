<#
.SYNOPSIS
    Baca waktu boot Windows dari event log + tren boot terakhir.

.DESCRIPTION
    Membaca event Diagnostics-Performance Event ID 100 ("Boot
    Performance Monitoring") dari log
    Microsoft-Windows-Diagnostics-Performance/Operational — event
    yang dicatat Windows sendiri tiap boot selesai. Menampilkan
    boot terbaru di atas: total waktu boot, MainPathBootTime
    (sampai desktop siap), BootPostBootTime (aktivitas sesudahnya
    sampai sistem idle), dan degradasi kalau Windows menandainya.

    Ringkasan tren: rata-rata, median, tercepat, terlambat, dan
    rata-rata 3 boot terakhir vs boot-boot sebelumnya — buat
    menjawab "boot gue makin lambat nggak sih?".

    Mode -InputFile membaca ekspor XML event yang sama (hasil
    `wevtutil qe Microsoft-Windows-Diagnostics-Performance/Operational
    /q:"*[System[(EventID=100)]]" /f:xml` atau gabungan ToXml()
    Get-WinEvent) tanpa menyentuh event log — berguna buat arsip,
    analisis di mesin lain, dan pengujian.

    Read-only: tidak mengubah apa pun.

    Exit code: 0 = ada boot yang cocok, 1 = tidak ada yang cocok,
    2 = salah pakai / error (termasuk bukan Windows di mode live).

.EXAMPLE
    .\boot-time-win.ps1
    Tampilkan 10 boot terakhir + ringkasan tren.

.EXAMPLE
    .\boot-time-win.ps1 -Limit 30 -SlowThresholdSec 90
    30 boot terakhir, tandai SLOW kalau total boot di atas 90 detik.

.EXAMPLE
    .\boot-time-win.ps1 -SinceDays 7 -AsJson
    Boot 7 hari terakhir sebagai JSON.

.EXAMPLE
    wevtutil qe Microsoft-Windows-Diagnostics-Performance/Operational /q:"*[System[(EventID=100)]]" /f:xml > boot.xml
    .\boot-time-win.ps1 -InputFile boot.xml
    Ekspor lalu baca lagi dari file XML-nya.
#>
[CmdletBinding()]
param(
    [int]$Limit = 10,
    [int]$SinceDays = 0,
    [double]$SlowThresholdSec = 60,
    [switch]$AsJson,
    [string]$ExportCsv,
    [string]$InputFile,
    [switch]$Quiet
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$script:ExitCode = 0
$script:LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'

function Test-IsWindows {
    # $IsWindows hanya ada di PowerShell 6+; di Windows PowerShell 5.1
    # variabelnya tidak ada, dan itu sendiri berarti Windows.
    if (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) {
        return [bool]$IsWindows
    }
    return $true
}

function ConvertTo-Seconds {
    param([AllowNull()][object]$Milliseconds)
    if ($null -eq $Milliseconds -or "$Milliseconds" -eq '') { return $null }
    $value = 0.0
    if (-not [double]::TryParse("$Milliseconds",
            [System.Globalization.NumberStyles]::Float,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [ref]$value)) { return $null }
    return [math]::Round($value / 1000.0, 1)
}

function Format-Seconds {
    param([AllowNull()][object]$Seconds)
    if ($null -eq $Seconds) { return '-' }
    return ('{0:0.0}s' -f [double]$Seconds)
}

function Get-DataValue {
    # Ambil nilai <Data Name='X'>; kalau tidak ada nama (ekspor lama /
    # provider tanpa nama), jatuh ke posisi yang dikenal buat Event 100:
    # 3=BootTime, 4=MainPathBootTime, 5=BootPostBootTime.
    param(
        [hashtable]$Named,
        [string[]]$Positional,
        [string]$Name,
        [int]$Index = -1
    )
    if ($Named.ContainsKey($Name)) { return $Named[$Name] }
    if ($Index -ge 0 -and $Index -lt $Positional.Count) {
        return $Positional[$Index]
    }
    return $null
}

function ConvertFrom-EventXml {
    # Satu elemen <Event> (namespace event log) -> satu entri boot,
    # atau $null kalau bukan Event ID 100 / tidak ada BootTime.
    param([System.Xml.XmlElement]$EventElement)

    $ns = New-Object System.Xml.XmlNamespaceManager($EventElement.OwnerDocument.NameTable)
    $ns.AddNamespace('e', 'http://schemas.microsoft.com/win/2004/08/events/event')

    $idNode = $EventElement.SelectSingleNode('e:System/e:EventID', $ns)
    if ($null -eq $idNode -or $idNode.InnerText.Trim() -ne '100') { return $null }

    $timeNode = $EventElement.SelectSingleNode('e:System/e:TimeCreated', $ns)
    $timeCreated = $null
    if ($null -ne $timeNode) {
        $systemTime = $timeNode.GetAttribute('SystemTime')
        if ($systemTime) {
            $parsed = [datetime]::MinValue
            if ([datetime]::TryParse($systemTime,
                    [System.Globalization.CultureInfo]::InvariantCulture,
                    [System.Globalization.DateTimeStyles]::RoundtripKind,
                    [ref]$parsed)) { $timeCreated = $parsed }
        }
    }

    $named = @{}
    $positional = @()
    foreach ($data in $EventElement.SelectNodes('e:EventData/e:Data', $ns)) {
        $positional += $data.InnerText.Trim()
        $name = $data.GetAttribute('Name')
        if ($name) { $named[$name] = $data.InnerText.Trim() }
    }

    $bootSec = ConvertTo-Seconds (Get-DataValue $named $positional 'BootTime' 3)
    if ($null -eq $bootSec) { return $null }

    $isDegradation = $false
    $degradationRaw = Get-DataValue $named $positional 'BootIsDegradation'
    if ($null -ne $degradationRaw) {
        $isDegradation = ($degradationRaw -in @('true', 'True', '1'))
    }

    return [pscustomobject]@{
        Index            = 0
        TimeCreated      = if ($null -ne $timeCreated) {
                               $timeCreated.ToString('yyyy-MM-ddTHH:mm:ssK')
                           } else { '' }
        BootTimeSec      = $bootSec
        MainPathSec      = ConvertTo-Seconds (Get-DataValue $named $positional 'MainPathBootTime' 4)
        PostBootSec      = ConvertTo-Seconds (Get-DataValue $named $positional 'BootPostBootTime' 5)
        DegradationSec   = ConvertTo-Seconds (Get-DataValue $named $positional 'BootDegradationTime')
        IsDegradation    = $isDegradation
        Slow             = $false
    }
}

function Read-BootEventsFromXmlText {
    # Teks XML bisa berisi satu <Event>, banyak <Event> berurutan
    # (output wevtutil), atau dibungkus <Events>. Bungkus ulang supaya
    # semuanya bisa di-parse sebagai satu dokumen.
    param([string]$XmlText)
    $clean = $XmlText -replace '^\s*<\?xml[^>]*\?>', ''
    $doc = New-Object System.Xml.XmlDocument
    try {
        $doc.LoadXml("<Root>$clean</Root>")
    } catch {
        throw "File XML tidak bisa di-parse: $($_.Exception.Message)"
    }
    $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
    $ns.AddNamespace('e', 'http://schemas.microsoft.com/win/2004/08/events/event')
    $entries = @()
    foreach ($node in $doc.SelectNodes('//e:Event', $ns)) {
        $entry = ConvertFrom-EventXml $node
        if ($null -ne $entry) { $entries += $entry }
    }
    return $entries
}

function Read-BootEventsLive {
    if (-not (Test-IsWindows)) {
        throw "Mode live hanya jalan di Windows (event log Diagnostics-Performance). Pakai -InputFile buat membaca ekspor XML."
    }
    if (-not (Get-Command Get-WinEvent -ErrorAction SilentlyContinue)) {
        throw "Get-WinEvent tidak tersedia di mesin ini."
    }
    $filter = @{ LogName = $script:LogName; Id = 100 }
    if ($SinceDays -gt 0) {
        $filter.StartTime = (Get-Date).AddDays(-$SinceDays)
    }
    try {
        $events = @(Get-WinEvent -FilterHashtable $filter -ErrorAction Stop)
    } catch {
        # Log kosong / belum ada event 100 bukan error fatal buat user:
        # Get-WinEvent melempar "No events were found" di kasus itu.
        if ($_.Exception.Message -match 'No events were found') { return @() }
        throw "Gagal membaca event log '$($script:LogName)': $($_.Exception.Message) (mungkin butuh Run as Administrator)"
    }
    $entries = @()
    foreach ($event in $events) {
        $parsed = @(Read-BootEventsFromXmlText $event.ToXml())
        if ($parsed.Count -gt 0) { $entries += $parsed[0] }
    }
    return $entries
}

function Get-BootSummary {
    param([object[]]$Entries)
    if ($Entries.Count -eq 0) { return $null }
    $times = @($Entries | ForEach-Object { [double]$_.BootTimeSec })
    $sorted = @($times | Sort-Object)
    $median = if ($sorted.Count % 2 -eq 1) {
        $sorted[[int]($sorted.Count / 2)]
    } else {
        ($sorted[$sorted.Count / 2 - 1] + $sorted[$sorted.Count / 2]) / 2
    }
    $avg = ($times | Measure-Object -Average).Average
    # Tren: rata-rata 3 boot terbaru (urutan Entries terbaru di atas)
    # vs sisanya. Butuh minimal 4 boot supaya perbandingannya berarti.
    $recentAvg = $null; $olderAvg = $null; $trend = $null
    if ($times.Count -ge 4) {
        $recentAvg = [math]::Round((($times[0..2] | Measure-Object -Average).Average), 1)
        $olderAvg = [math]::Round((($times[3..($times.Count - 1)] | Measure-Object -Average).Average), 1)
        $trend = if ($recentAvg -gt $olderAvg + 2) { 'makin lambat' }
                 elseif ($recentAvg -lt $olderAvg - 2) { 'makin cepat' }
                 else { 'stabil' }
    }
    return [pscustomobject]@{
        Count       = $Entries.Count
        AverageSec  = [math]::Round($avg, 1)
        MedianSec   = [math]::Round($median, 1)
        FastestSec  = $sorted[0]
        SlowestSec  = $sorted[-1]
        RecentAvgSec = $recentAvg
        OlderAvgSec  = $olderAvg
        Trend       = $trend
    }
}

function Show-Entries {
    param([object[]]$Entries, [object]$Summary)
    $rows = foreach ($e in $Entries) {
        $when = $e.TimeCreated
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParse($when, [ref]$parsed)) {
            $when = $parsed.ToString('yyyy-MM-dd HH:mm')
        }
        $flags = @()
        if ($e.Slow) { $flags += 'SLOW' }
        if ($e.IsDegradation) { $flags += 'DEGRADED' }
        [pscustomobject]@{
            '#'         = $e.Index
            Boot        = $when
            Total       = Format-Seconds $e.BootTimeSec
            MainPath    = Format-Seconds $e.MainPathSec
            PostBoot    = Format-Seconds $e.PostBootSec
            Degradation = Format-Seconds $e.DegradationSec
            Flags       = $flags -join ' '
        }
    }
    $rows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
    if ($null -ne $Summary) {
        Write-Host ("Ringkasan {0} boot: rata-rata {1}, median {2}, tercepat {3}, terlambat {4}." -f `
            $Summary.Count, (Format-Seconds $Summary.AverageSec),
            (Format-Seconds $Summary.MedianSec), (Format-Seconds $Summary.FastestSec),
            (Format-Seconds $Summary.SlowestSec))
        if ($null -ne $Summary.Trend) {
            Write-Host ("Tren: 3 boot terakhir rata-rata {0} vs sebelumnya {1} -> {2}." -f `
                (Format-Seconds $Summary.RecentAvgSec),
                (Format-Seconds $Summary.OlderAvgSec), $Summary.Trend)
        }
    }
}

function Invoke-Main {
    if ($Limit -lt 0) {
        Write-Error "-Limit tidak boleh negatif (0 = semua)." -ErrorAction Continue
        $script:ExitCode = 2; return
    }
    if ($SinceDays -lt 0) {
        Write-Error "-SinceDays tidak boleh negatif (0 = semua)." -ErrorAction Continue
        $script:ExitCode = 2; return
    }
    if ($SlowThresholdSec -le 0) {
        Write-Error "-SlowThresholdSec harus di atas 0." -ErrorAction Continue
        $script:ExitCode = 2; return
    }

    try {
        if ($InputFile) {
            if (-not (Test-Path -LiteralPath $InputFile -PathType Leaf)) {
                throw "File tidak ditemukan: $InputFile"
            }
            $entries = @(Read-BootEventsFromXmlText `
                (Get-Content -LiteralPath $InputFile -Raw))
        } else {
            $entries = @(Read-BootEventsLive)
        }
    } catch {
        Write-Error $_.Exception.Message -ErrorAction Continue
        $script:ExitCode = 2; return
    }

    # Terbaru di atas, apa pun urutan sumbernya.
    $entries = @($entries | Sort-Object TimeCreated -Descending)

    if ($SinceDays -gt 0 -and $InputFile) {
        $cutoff = (Get-Date).AddDays(-$SinceDays)
        $entries = @($entries | Where-Object {
            $parsed = [datetime]::MinValue
            [datetime]::TryParse($_.TimeCreated, [ref]$parsed) -and $parsed -ge $cutoff
        })
    }
    if ($Limit -gt 0 -and $entries.Count -gt $Limit) {
        $entries = @($entries[0..($Limit - 1)])
    }
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $entries[$i].Index = $i + 1
        $entries[$i].Slow = ([double]$entries[$i].BootTimeSec -gt $SlowThresholdSec)
    }

    $summary = Get-BootSummary $entries

    if ($ExportCsv) {
        $entries | Export-Csv -LiteralPath $ExportCsv -NoTypeInformation -Encoding UTF8
        if (-not $Quiet -and -not $AsJson) {
            Write-Host "CSV ditulis ke $ExportCsv ($($entries.Count) baris)."
        }
    }

    if ($AsJson) {
        $payload = [pscustomobject]@{
            boots   = @($entries)
            summary = $summary
        }
        Write-Output (ConvertTo-Json -InputObject $payload -Depth 4)
    } elseif (-not $Quiet) {
        if ($entries.Count -eq 0) {
            Write-Host 'Tidak ada event boot (Event ID 100) yang cocok.'
            Write-Host 'Log Diagnostics-Performance kadang perlu diaktifkan, dan event pertama muncul setelah boot berikutnya.'
        } else {
            Show-Entries -Entries $entries -Summary $summary
        }
    }

    if ($entries.Count -eq 0) { $script:ExitCode = 1; return }
    $script:ExitCode = 0; return
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-Main
    exit $script:ExitCode
}
