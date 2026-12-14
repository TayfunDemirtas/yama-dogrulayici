#Requires -Version 5.1
<#
.SYNOPSIS
    Windows Server'ların aylık güncelleme durumunu baseline dosyasına göre denetler.

.DESCRIPTION
    Sunuculara WinRM (Invoke-Command) ile bağlanır ve yalnızca okuma yapar.
    Toplanan bilgiler: build/UBR, kurulu KB'ler, DC olup olmadığı, IIS, bekleyen yeniden başlatma.
    Sonuçlar baseline JSON'daki MinimumUBR / KB listesine göre değerlendirilir.
    ImportExcel modülü varsa renkli .xlsx, yoksa Excel'in Türkçe karakterleri doğru açtığı CSV üretir.

.PARAMETER BaselinePath
    Ay için hazırlanmış baseline JSON (bkz. ornekler\baseline-ornek.json).

.PARAMETER ComputerName
    Denetlenecek sunucular. Verilmezse Active Directory'deki etkin Windows Server bilgisayar hesapları alınır.

.PARAMETER SearchBase
    AD sorgusunu bir OU ile sınırlamak için (ör. "OU=Sunucular,DC=ornek,DC=local").

.EXAMPLE
    .\Invoke-PatchAudit.ps1 -BaselinePath .\ornekler\baseline-ornek.json

.EXAMPLE
    .\Invoke-PatchAudit.ps1 -BaselinePath .\baseline.json -ComputerName SRV01,SRV02 -Credential (Get-Credential)
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $BaselinePath,

    [string[]] $ComputerName,

    [string] $SearchBase,

    [pscredential] $Credential,

    [string] $OutputFolder = (Join-Path $PWD 'rapor'),

    [ValidateRange(1, 256)]
    [int] $ThrottleLimit = 32
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\PatchAudit.Functions.ps1')

$baseline = Import-PatchBaseline -Path $BaselinePath
Write-Host "Baseline: $($baseline.Name)" -ForegroundColor Cyan

# 1) Hedef listesi
# .bat'tan "SRV01,SRV02" tek metin olarak gelebilir; virgül/boşlukla ayır
$ComputerName = @($ComputerName | ForEach-Object { $_ -split '[,;\s]+' } | Where-Object { $_ })
if (-not $ComputerName) {
    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
        throw 'ComputerName verilmedi ve ActiveDirectory modülü yok. RSAT kurun ya da -ComputerName kullanın.'
    }
    Import-Module ActiveDirectory
    $adParams = @{
        Filter     = 'OperatingSystem -like "*Server*" -and Enabled -eq $true'
        Properties = 'DNSHostName'
    }
    if ($SearchBase) { $adParams.SearchBase = $SearchBase }
    $ComputerName = Get-ADComputer @adParams |
        ForEach-Object { if ($_.DNSHostName) { $_.DNSHostName } else { $_.Name } }
}
$ComputerName = @($ComputerName | Sort-Object -Unique)
Write-Host "$($ComputerName.Count) sunucu denetlenecek..." -ForegroundColor Cyan

# 2) Toplama (paralel, salt okunur)
$icmParams = @{
    ComputerName  = $ComputerName
    ScriptBlock   = ${function:Get-RemoteServerState}
    ThrottleLimit = $ThrottleLimit
    ErrorAction   = 'SilentlyContinue'
    ErrorVariable = 'remoteErrors'
}
if ($Credential) { $icmParams.Credential = $Credential }

$states = @(Invoke-Command @icmParams)

# 3) Değerlendirme
$results = [System.Collections.Generic.List[object]]::new()
foreach ($s in $states) {
    $s | Add-Member -NotePropertyName ComputerName -NotePropertyValue $s.PSComputerName -Force
    $results.Add((Get-PatchStatus -State $s -Baseline $baseline))
}

$reached = @($states | ForEach-Object PSComputerName)
foreach ($name in $ComputerName | Where-Object { $_ -notin $reached }) {
    $err = $remoteErrors | Where-Object { $_.TargetObject -eq $name -or "$_" -match [regex]::Escape($name) } | Select-Object -First 1
    $results.Add([pscustomobject]@{
        Sunucu = $name; Isletim_Sistemi = ''; Build = ''; DC = $false; IIS = $false
        Yeniden_Baslat = $false; Son_Acilis = $null; Durum = 'ERISILEMEDI'
        Aciklama = if ($err) { "$($err.Exception.Message)".Split("`n")[0] } else { 'WinRM ile bağlanılamadı.' }
    })
}

$sorted = $results | Sort-Object { Get-StatusPriority -Status $_.Durum -IsDC $_.DC }, Sunucu

# 4) Rapor
New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null
$stamp = Get-Date -Format 'yyyy-MM-dd_HHmm'

if (Get-Module -ListAvailable -Name ImportExcel) {
    $file = Join-Path $OutputFolder "yama-denetimi_$stamp.xlsx"
    $cond = @(
        New-ConditionalText -Text 'ERISILEMEDI'    -BackgroundColor '#D9D9D9' -ConditionalTextColor '#000000'
        New-ConditionalText -Text 'EKSIK'          -BackgroundColor '#F4CCCC' -ConditionalTextColor '#990000'
        New-ConditionalText -Text 'YENIDEN_BASLAT' -BackgroundColor '#FFF2CC' -ConditionalTextColor '#7F6000'
        New-ConditionalText -Text 'BASELINE_YOK'   -BackgroundColor '#DDEBF7' -ConditionalTextColor '#1F4E79'
        New-ConditionalText -Text 'UYUMLU'         -BackgroundColor '#D9EAD3' -ConditionalTextColor '#274E13'
    )
    $sorted | Export-Excel -Path $file -WorksheetName 'Denetim' -AutoSize -FreezeTopRow -BoldTopRow `
        -AutoFilter -ConditionalText $cond
}
else {
    $file = Join-Path $OutputFolder "yama-denetimi_$stamp.csv"
    # BOM'lu UTF-8 + ';' -> Türkçe Excel'de doğrudan doğru açılır
    # (5.1'de 'UTF8' zaten BOM'lu; 7'de BOM için 'utf8BOM' gerekir)
    $enc = if ($PSVersionTable.PSVersion.Major -ge 6) { 'utf8BOM' } else { 'UTF8' }
    $sorted | Export-Csv -Path $file -NoTypeInformation -Encoding $enc -Delimiter ';'
    Write-Host 'ImportExcel bulunamadı, CSV üretildi. (Install-Module ImportExcel -Scope CurrentUser)' -ForegroundColor DarkYellow
}

# 5) Konsol özeti
Write-Host ''
$sorted | Group-Object Durum | Sort-Object { Get-StatusPriority -Status $_.Name -IsDC $false } |
    ForEach-Object { '{0,-16} {1,4}' -f $_.Name, $_.Count } | Write-Host

$dcMissing = @($sorted | Where-Object { $_.DC -and $_.Durum -in 'EKSIK', 'YENIDEN_BASLAT', 'ERISILEMEDI' })
if ($dcMissing) {
    Write-Host "`nDikkat: yaması eksik ya da yeniden başlatma bekleyen DC'ler -> $($dcMissing.Sunucu -join ', ')" -ForegroundColor Red
}
$noBaseline = @($sorted | Where-Object { $_.Durum -eq 'BASELINE_YOK' })
if ($noBaseline) {
    Write-Host "`nBaseline'da değeri olmayan sunucular (değerlendirilemedi) -> $($noBaseline.Sunucu -join ', ')" -ForegroundColor DarkYellow
}
Write-Host "`nRapor: $file" -ForegroundColor Green

$sorted
