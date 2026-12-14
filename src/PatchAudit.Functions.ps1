#Requires -Version 5.1
<#
    Yama Doğrulayıcı - yardımcı fonksiyonlar.
    Invoke-PatchAudit.ps1 bu dosyayı dot-source eder; Pester testleri de doğrudan bunu kullanır.
#>

# Windows Server ana build numarası -> okunabilir ad
$script:ServerBuildNames = @{
    '14393' = 'Windows Server 2016'
    '17763' = 'Windows Server 2019'
    '20348' = 'Windows Server 2022'
    '26100' = 'Windows Server 2025'
}

function ConvertTo-PlainHashtable {
    # ConvertFrom-Json çıktısını (PSCustomObject) iç içe hashtable/dizi yapısına çevirir
    param($InputObject)

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $InputObject.PSObject.Properties) {
            $h[$p.Name] = ConvertTo-PlainHashtable -InputObject $p.Value
        }
        return $h
    }
    if ($InputObject -is [System.Collections.IEnumerable] -and $InputObject -isnot [string]) {
        return , @($InputObject | ForEach-Object { ConvertTo-PlainHashtable -InputObject $_ })
    }
    return $InputObject
}

function Import-PatchBaseline {
    <#
    .SYNOPSIS
        Baseline JSON dosyasını okur ve temel doğrulama yapar.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Baseline dosyası bulunamadı: $Path"
    }

    # -AsHashtable yalnızca PowerShell 6+'da var; 5.1 uyumu için elle dönüştürülüyor
    $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $baseline = ConvertTo-PlainHashtable -InputObject $json

    foreach ($key in 'Name', 'Builds') {
        if (-not $baseline.ContainsKey($key)) {
            throw "Baseline dosyasında '$key' alanı eksik: $Path"
        }
    }
    if (-not $baseline.ContainsKey('IisRequiredKBs')) { $baseline.IisRequiredKBs = @{} }
    return $baseline
}

function Get-RemoteServerState {
    <#
    .SYNOPSIS
        Uzak sunucuda çalışacak toplama bloğu. Yalnızca okuma yapar, hiçbir şeyi değiştirmez.
    #>
    $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

    $domainRole = (Get-CimInstance -ClassName Win32_ComputerSystem).DomainRole
    $os         = Get-CimInstance -ClassName Win32_OperatingSystem

    # IIS: W3SVC servisi varsa IIS kurulu kabul edilir (rol modülüne bağımlı olmamak için)
    $iis = [bool](Get-Service -Name W3SVC -ErrorAction SilentlyContinue)

    $netRelease = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release

    $pending = @(
        Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
        Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    ) -contains $true

    [pscustomobject]@{
        Caption       = $os.Caption
        CurrentBuild  = [string]$cv.CurrentBuild
        UBR           = [int]$cv.UBR
        IsDC          = ($domainRole -ge 4)
        IisInstalled  = $iis
        NetRelease    = $netRelease
        HotFixIds     = @(Get-HotFix -ErrorAction SilentlyContinue | ForEach-Object HotFixID)
        LastBoot      = $os.LastBootUpTime
        PendingReboot = $pending
    }
}

function Get-PatchStatus {
    <#
    .SYNOPSIS
        Toplanan sunucu durumunu baseline ile karşılaştırır. Saf fonksiyon: ağ erişimi yok, test edilebilir.
    .OUTPUTS
        Durum: UYUMLU | EKSIK | YENIDEN_BASLAT | BASELINE_YOK
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)] [hashtable] $Baseline
    )

    $notes  = [System.Collections.Generic.List[string]]::new()
    $status = 'UYUMLU'
    $build  = [string]$State.CurrentBuild
    $rule   = $Baseline.Builds[$build]

    if (-not $rule) {
        $status = 'BASELINE_YOK'
        $notes.Add("Bu build için baseline tanımlı değil ($build).")
    }
    else {
        $minUbr = $rule.MinimumUBR
        $kbs    = @($rule.RequiredKBs | Where-Object { $_ })

        $ubrOk = $null -ne $minUbr -and [int]$State.UBR -ge [int]$minUbr
        $kbOk  = $kbs.Count -gt 0 -and @($kbs | Where-Object { $State.HotFixIds -contains $_ }).Count -gt 0

        if ($null -eq $minUbr -and $kbs.Count -eq 0) {
            $status = 'BASELINE_YOK'
            $notes.Add("Baseline'da $build için ne MinimumUBR ne de KB girilmiş.")
        }
        elseif (-not ($ubrOk -or $kbOk)) {
            $status = 'EKSIK'
            $expected = @()
            if ($null -ne $minUbr) { $expected += "UBR >= $minUbr" }
            if ($kbs.Count)        { $expected += ($kbs -join ' / ') }
            $notes.Add("Aylık güncelleme yok (mevcut UBR $($State.UBR); beklenen: $($expected -join ' veya ')).")
        }

        # IIS çalışan sunucular için ek KB (ör. plan dışı IIS güncellemesi)
        $iisKbs = @($Baseline.IisRequiredKBs[$build] | Where-Object { $_ })
        if ($State.IisInstalled -and $iisKbs.Count) {
            $hasIis = @($iisKbs | Where-Object { $State.HotFixIds -contains $_ }).Count -gt 0
            $iisUbrOk = $null -ne $rule.IisMinimumUBR -and [int]$State.UBR -ge [int]$rule.IisMinimumUBR
            if (-not ($hasIis -or $iisUbrOk)) {
                $status = 'EKSIK'
                $notes.Add("IIS kurulu ama IIS güncellemesi yok ($($iisKbs -join ' / ')).")
            }
        }
    }

    # Kurulu ama yeniden başlatılmamış güncelleme koruma sağlamaz
    if ($State.PendingReboot -and $status -eq 'UYUMLU') {
        $status = 'YENIDEN_BASLAT'
        $notes.Add('Güncelleme kurulmuş, yeniden başlatma bekleniyor.')
    }
    elseif ($State.PendingReboot) {
        $notes.Add('Ayrıca yeniden başlatma bekleniyor.')
    }

    $osName = $script:ServerBuildNames[$build]
    if (-not $osName) { $osName = $State.Caption }

    [pscustomobject]@{
        Sunucu          = $State.ComputerName
        Isletim_Sistemi = $osName
        Build           = "$build.$($State.UBR)"
        DC              = [bool]$State.IsDC
        IIS             = [bool]$State.IisInstalled
        Yeniden_Baslat  = [bool]$State.PendingReboot
        Son_Acilis      = $State.LastBoot
        Durum           = $status
        Aciklama        = ($notes -join ' ')
    }
}

function Get-StatusPriority {
    # Raporda önce sorunlu sunucular, içlerinde de DC'ler üstte olsun
    param([string] $Status, [bool] $IsDC)
    $order = @{ 'ERISILEMEDI' = 0; 'EKSIK' = 1; 'YENIDEN_BASLAT' = 2; 'BASELINE_YOK' = 3; 'UYUMLU' = 4 }
    return ($order[$Status] * 10) + ($(if ($IsDC) { 0 } else { 1 }))
}
