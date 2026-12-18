<#
    Smoke test boot-time-win.ps1.
    Jalan di pwsh mana pun (termasuk Linux): mode -InputFile dipakai
    buat menguji parsing XML event + tren tanpa event log Windows.
    Jalankan:  pwsh -File tests/smoke.ps1
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:Pass = 0
$script:Fail = 0
function Assert {
    param([bool]$Condition, [string]$Name)
    if ($Condition) {
        $script:Pass++
        Write-Host "  ok   $Name"
    } else {
        $script:Fail++
        Write-Host "  FAIL $Name"
    }
}

$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $root 'boot-time-win.ps1'
$pwsh = (Get-Process -Id $PID).Path
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("boot-time-win-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null

function Invoke-Target {
    param([string[]]$InvokeArgs)
    $out = & $pwsh -NoProfile -File $target @InvokeArgs 2>&1 | Out-String
    return @{ Output = $out; Exit = $LASTEXITCODE }
}

function New-BootEventXml {
    param(
        [datetime]$When,
        [int]$BootMs,
        [int]$MainMs,
        [int]$PostMs,
        [bool]$Degraded = $false,
        [int]$DegradationMs = 0,
        [switch]$Positional,
        [int]$EventId = 100
    )
    $stamp = $When.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffffffZ')
    if ($Positional) {
        $data = "<Data>2</Data><Data>0</Data><Data>0</Data>" +
                "<Data>$BootMs</Data><Data>$MainMs</Data><Data>$PostMs</Data>"
    } else {
        $data = "<Data Name='BootTsVersion'>2</Data>" +
                "<Data Name='BootTime'>$BootMs</Data>" +
                "<Data Name='MainPathBootTime'>$MainMs</Data>" +
                "<Data Name='BootPostBootTime'>$PostMs</Data>" +
                "<Data Name='BootIsDegradation'>$($Degraded.ToString().ToLower())</Data>" +
                "<Data Name='BootDegradationTime'>$DegradationMs</Data>"
    }
    return "<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'>" +
           "<System><EventID>$EventId</EventID>" +
           "<TimeCreated SystemTime='$stamp'/></System>" +
           "<EventData>$data</EventData></Event>"
}

try {
    # 5 boot: terbaru 90s (SLOW + DEGRADED), lalu 50/40/30/20s.
    # Rata-rata 46, median 40, 3 terakhir avg 60 vs lama 25 -> lambat.
    $now = Get-Date
    $fixture = Join-Path $tmp 'boot.xml'
    $xml = @(
        (New-BootEventXml $now.AddDays(-40) 20000 12000 8000)
        (New-BootEventXml $now.AddDays(-30) 30000 18000 12000)
        (New-BootEventXml $now.AddDays(-2) 40000 25000 15000 -Positional)
        (New-BootEventXml $now.AddDays(-1) 50000 30000 20000)
        (New-BootEventXml $now 90000 55000 35000 -Degraded $true -DegradationMs 12000)
        (New-BootEventXml $now 999000 1 1 -EventId 200)
    ) -join "`n"
    Set-Content -LiteralPath $fixture -Value $xml -Encoding UTF8

    Write-Host '== tampil semua =='
    $r = Invoke-Target @('-InputFile', $fixture)
    Assert ($r.Exit -eq 0) 'exit 0 saat ada boot'
    Assert ($r.Output -match '90\.0s') 'boot terbaru 90.0s tampil'
    Assert ($r.Output -match 'SLOW') 'boot di atas 60s ditandai SLOW'
    Assert ($r.Output -match 'DEGRADED') 'degradasi ditandai'
    Assert ($r.Output -match '12\.0s') 'degradation time tampil'
    Assert ($r.Output -notmatch '999') 'Event ID 200 diabaikan'
    Assert ($r.Output -match 'rata-rata 46\.0s') 'rata-rata 46.0s benar'
    Assert ($r.Output -match 'median 40\.0s') 'median 40.0s benar'
    Assert ($r.Output -match 'tercepat 20\.0s') 'tercepat benar'
    Assert ($r.Output -match 'terlambat 90\.0s') 'terlambat benar'
    Assert ($r.Output -match 'makin lambat') 'tren makin lambat terdeteksi'
    # Terbaru di atas: 90s muncul sebelum 20s di output.
    Assert ($r.Output.IndexOf('90.0s') -lt $r.Output.IndexOf('20.0s')) 'terbaru di atas'
    # Boot positional (tanpa Name) ikut terbaca: 40s main 25 post 15.
    Assert ($r.Output -match '40\.0s\s+25\.0s\s+15\.0s') 'data positional terbaca'

    Write-Host '== limit + threshold =='
    $r = Invoke-Target @('-InputFile', $fixture, '-Limit', '2')
    Assert ($r.Exit -eq 0 -and $r.Output -match 'Ringkasan 2 boot') 'limit 2'
    Assert ($r.Output -notmatch 'tercepat 20\.0s') 'limit membuang boot lama'
    $r = Invoke-Target @('-InputFile', $fixture, '-SlowThresholdSec', '100')
    Assert ($r.Output -notmatch 'SLOW') 'threshold 100: tidak ada SLOW'
    $r = Invoke-Target @('-InputFile', $fixture, '-Limit', '0')
    Assert ($r.Output -match 'Ringkasan 5 boot') 'limit 0 = semua'

    Write-Host '== since-days =='
    $r = Invoke-Target @('-InputFile', $fixture, '-SinceDays', '7')
    Assert ($r.Exit -eq 0 -and $r.Output -match 'Ringkasan 3 boot') '7 hari terakhir = 3 boot'

    Write-Host '== JSON =='
    $r = Invoke-Target @('-InputFile', $fixture, '-AsJson')
    Assert ($r.Exit -eq 0) 'JSON exit 0'
    $payload = $r.Output | ConvertFrom-Json
    Assert (@($payload.boots).Count -eq 5) 'JSON 5 boot'
    Assert ($payload.boots[0].BootTimeSec -eq 90) 'JSON boot terbaru 90'
    Assert ($payload.boots[0].Slow -eq $true) 'JSON Slow true'
    Assert ($payload.boots[0].IsDegradation -eq $true) 'JSON IsDegradation true'
    Assert ($payload.summary.AverageSec -eq 46) 'JSON summary average 46'
    Assert ($payload.summary.Trend -eq 'makin lambat') 'JSON summary trend'

    Write-Host '== CSV + quiet =='
    $csv = Join-Path $tmp 'boot.csv'
    $r = Invoke-Target @('-InputFile', $fixture, '-ExportCsv', $csv)
    Assert ($r.Exit -eq 0 -and (Test-Path $csv)) 'CSV tertulis'
    Assert ((Get-Content $csv).Count -eq 6) 'CSV header + 5 baris'
    $r = Invoke-Target @('-InputFile', $fixture, '-Quiet')
    Assert ($r.Exit -eq 0 -and $r.Output.Trim() -eq '') 'quiet tanpa output'

    Write-Host '== kosong / rusak / salah pakai =='
    $empty = Join-Path $tmp 'empty.xml'
    Set-Content -LiteralPath $empty -Value (New-BootEventXml $now 1000 1 1 -EventId 200) -Encoding UTF8
    $r = Invoke-Target @('-InputFile', $empty)
    Assert ($r.Exit -eq 1) 'tidak ada Event 100 -> exit 1'
    $r = Invoke-Target @('-InputFile', $empty, '-AsJson')
    $payload = $r.Output | ConvertFrom-Json
    Assert ($r.Exit -eq 1 -and @($payload.boots).Count -eq 0) 'JSON kosong tetap array'
    $bad = Join-Path $tmp 'bad.xml'
    Set-Content -LiteralPath $bad -Value 'ini bukan xml <' -Encoding UTF8
    $r = Invoke-Target @('-InputFile', $bad)
    Assert ($r.Exit -eq 2) 'XML rusak -> exit 2'
    $r = Invoke-Target @('-InputFile', (Join-Path $tmp 'tidak-ada.xml'))
    Assert ($r.Exit -eq 2) 'file hilang -> exit 2'
    $r = Invoke-Target @('-InputFile', $fixture, '-Limit', '-1')
    Assert ($r.Exit -eq 2) 'limit negatif -> exit 2'
    $r = Invoke-Target @('-InputFile', $fixture, '-SlowThresholdSec', '0')
    Assert ($r.Exit -eq 2) 'threshold 0 -> exit 2'

    Write-Host '== mode live di non-Windows =='
    $isWin = $false
    if (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) { $isWin = $IsWindows }
    if (-not $isWin) {
        $r = Invoke-Target @()
        Assert ($r.Exit -eq 2) 'live di Linux -> exit 2'
        Assert ($r.Output -match 'InputFile') 'pesan live menyebut -InputFile'
    } else {
        Write-Host '  skip (jalan di Windows)'
    }

    Write-Host ''
    Write-Host "Hasil: $($script:Pass) lolos, $($script:Fail) gagal"
    if ($script:Fail -gt 0) { exit 1 }
    exit 0
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
