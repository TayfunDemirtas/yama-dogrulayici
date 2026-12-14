#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Çalıştırmak için:  Invoke-Pester .\tests

BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\PatchAudit.Functions.ps1')

    $script:Baseline = @{
        Name           = 'test'
        Builds         = @{
            '14393' = @{ MinimumUBR = 9782; RequiredKBs = @('KB5134786') }
            '20348' = @{ MinimumUBR = $null; RequiredKBs = @('KB0000001') }
            '17763' = @{ MinimumUBR = $null; RequiredKBs = @() }
        }
        IisRequiredKBs = @{ '20348' = @('KB5143584') }
    }

    function New-State {
        param($Build = '14393', $Ubr = 9782, $Kbs = @(), $Iis = $false, $Pending = $false, $DC = $false)
        [pscustomobject]@{
            ComputerName = 'SRV01'; Caption = 'Test'; CurrentBuild = $Build; UBR = $Ubr
            IsDC = $DC; IisInstalled = $Iis; HotFixIds = $Kbs; LastBoot = (Get-Date); PendingReboot = $Pending
        }
    }
}

Describe 'Get-PatchStatus' {
    It 'UBR yeterliyse UYUMLU' {
        (Get-PatchStatus -State (New-State -Ubr 9800) -Baseline $Baseline).Durum | Should -Be 'UYUMLU'
    }
    It 'UBR düşük ama KB kuruluysa UYUMLU' {
        (Get-PatchStatus -State (New-State -Ubr 9000 -Kbs 'KB5134786') -Baseline $Baseline).Durum | Should -Be 'UYUMLU'
    }
    It 'UBR düşük ve KB yoksa EKSIK' {
        (Get-PatchStatus -State (New-State -Ubr 9000) -Baseline $Baseline).Durum | Should -Be 'EKSIK'
    }
    It 'Güncel ama yeniden başlatma bekliyorsa YENIDEN_BASLAT' {
        (Get-PatchStatus -State (New-State -Pending $true) -Baseline $Baseline).Durum | Should -Be 'YENIDEN_BASLAT'
    }
    It 'Hem eksik hem yeniden başlatma bekliyorsa EKSIK kalır' {
        $r = Get-PatchStatus -State (New-State -Ubr 1 -Pending $true) -Baseline $Baseline
        $r.Durum    | Should -Be 'EKSIK'
        $r.Aciklama | Should -Match 'yeniden başlatma'
    }
    It 'IIS kurulu, aylık KB var ama IIS KB yoksa EKSIK' {
        $s = New-State -Build '20348' -Kbs 'KB0000001' -Iis $true
        (Get-PatchStatus -State $s -Baseline $Baseline).Durum | Should -Be 'EKSIK'
    }
    It 'IIS kurulu değilse IIS KB aranmaz' {
        $s = New-State -Build '20348' -Kbs 'KB0000001'
        (Get-PatchStatus -State $s -Baseline $Baseline).Durum | Should -Be 'UYUMLU'
    }
    It 'Tanımsız build BASELINE_YOK' {
        (Get-PatchStatus -State (New-State -Build '99999') -Baseline $Baseline).Durum | Should -Be 'BASELINE_YOK'
    }
    It 'Boş baseline kuralı BASELINE_YOK' {
        (Get-PatchStatus -State (New-State -Build '17763') -Baseline $Baseline).Durum | Should -Be 'BASELINE_YOK'
    }
}

Describe 'Get-StatusPriority' {
    It 'Eksik DC, eksik üye sunucudan önce gelir' {
        (Get-StatusPriority -Status 'EKSIK' -IsDC $true) | Should -BeLessThan (Get-StatusPriority -Status 'EKSIK' -IsDC $false)
    }
}
