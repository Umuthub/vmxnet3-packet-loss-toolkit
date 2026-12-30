<#
  Collect-ExchNetVMware.ps1
  VMXNET3 kullanan VM'ler icin vCenter tarafinda ag verisi toplar. Sadece okuma yapar.

  Cikti (CSV):
    01_vnic_tools.csv            vNIC tipi, MAC, port group, Tools surumu, HW version
    02_vnic_dropped_raw.csv      vNIC basina droppedRx / droppedTx, 20 sn aralikli
    02_vnic_dropped_summary.csv  ayni verinin VM ve vNIC bazinda ozeti
    03_switch_mtu.csv            vSS / VDS MTU degerleri
    03_portgroup_teaming.csv     VM'lerin port group'larinin teaming politikasi

  Kullanim:
    Connect-VIServer vcenter.domain.local
    .\Collect-ExchNetVMware.ps1 -VMName 'EXC01'                 # once tek VM ile deneyin
    .\Collect-ExchNetVMware.ps1 -VMName 'EXC*' -Cluster 'PROD'

  Fiziksel uplink sayaclari icin Exc-Uplink.ps1 kullanilir.
#>
param(
    [Parameter(Mandatory)][string[]]$VMName,   # VM adi, birden fazla ad ya da joker (EXC*)
    [string]$Cluster = '',                     # bos = bagli tum vCenter'larda ara
    [int]$RealtimeSamples = 180,               # 180 x 20 sn = son 1 saat (realtime verinin tamami)
    [string]$OutDir = ".\exch-net-vmware-$(Get-Date -f yyyyMMdd-HHmm)"
)

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

# VM'leri bul; cluster verilmisse yalnizca o cluster'da ara
if ($Cluster) {
    $cl  = Get-Cluster -Name $Cluster -ErrorAction Stop
    $vms = Get-VM -Location $cl -Name $VMName -ErrorAction SilentlyContinue
} else {
    $vms = Get-VM -Name $VMName -ErrorAction SilentlyContinue
}
if (-not $vms) { throw "'$($VMName -join ',')' ile eslesen VM bulunamadi." }

# Listede olup bulunamayan VM'leri uyar (ornegin baska bir vCenter'da olabilir)
$missing = $VMName | Where-Object { $n = $_; -not ($vms | Where-Object { $_.Name -like $n }) }
if ($missing) { Write-Warning "Bulunamayan VM(ler): $($missing -join ', ') - ilgili vCenter'a bagli misiniz?" }

$hosts = $vms | Get-VMHost | Sort-Object Name -Unique
Write-Host "VM: $($vms.Count) ($($vms.Name -join ', '))  Host: $($hosts.Count)  Cikti: $OutDir"

# --- 1. vNIC tipi ve Tools ---------------------------------------------------
# DeviceKey (4000, 4001...) performans verisindeki Instance alaniyla eslesir;
# 2. bolumde drop sayaclarini dogru adapter'a baglamak icin kullanilir.
$vnics = foreach ($vm in $vms) {
    foreach ($nic in Get-NetworkAdapter -VM $vm) {
        [pscustomobject]@{
            VM            = $vm.Name
            Host          = $vm.VMHost.Name
            Adapter       = $nic.Name
            DeviceKey     = $nic.ExtensionData.Key
            Type          = $nic.Type
            PortGroup     = $nic.NetworkName
            MAC           = $nic.MacAddress
            Connected     = $nic.ConnectionState.Connected
            ToolsVersion  = $vm.Guest.ToolsVersion
            ToolsStatus   = $vm.ExtensionData.Guest.ToolsVersionStatus2
            ToolsRunning  = $vm.ExtensionData.Guest.ToolsRunningStatus
            HWVersion     = $vm.HardwareVersion
            NumCpu        = $vm.NumCpu
        }
    }
}
$vnics | Export-Csv "$OutDir\01_vnic_tools.csv" -NoTypeInformation -Encoding UTF8

# VMXNET3 olmayan vNIC'leri ve birden fazla Tools surumunu ekrana yaz
$vnics | Where-Object Type -ne 'Vmxnet3' | ForEach-Object {
    Write-Warning "VMXNET3 olmayan vNIC: $($_.VM) / $($_.Adapter) = $($_.Type)"
}
$tv = $vnics | Select-Object -ExpandProperty ToolsVersion -Unique
if ($tv.Count -gt 1) { Write-Warning "Farkli Tools surumleri: $($tv -join ', ')" }

# --- 2. vNIC droppedRx / droppedTx -----------------------------------------
# Realtime istatistik 20 sn aralikli tutulur ve yaklasik 1 saat geriye gider.
# Instance alani bos olan satir VM toplamidir; vNIC bazinda bakmak icin elenir.
$stats = Get-Stat -Entity $vms -Stat 'net.droppedRx.summation','net.droppedTx.summation' `
         -Realtime -MaxSamples $RealtimeSamples -ErrorAction SilentlyContinue |
         Where-Object { $_.Instance }

# Ham veri: ani patlamalarin zamanini gormek icin her 20 sn'lik ornek
$stats | Select-Object @{n='VM';e={$_.Entity.Name}}, MetricId, Instance, Timestamp, Value |
    Export-Csv "$OutDir\02_vnic_dropped_raw.csv" -NoTypeInformation -Encoding UTF8

# Ozet: her VM / vNIC / metrik icin toplam drop ve tek 20 sn'deki en yuksek deger
$stats | Group-Object { "$($_.Entity.Name)|$($_.MetricId)|$($_.Instance)" } | ForEach-Object {
    $f = $_.Group[0]
    $m = $_.Group | Measure-Object Value -Sum -Maximum
    $nic = $vnics | Where-Object { $_.VM -eq $f.Entity.Name -and "$($_.DeviceKey)" -eq "$($f.Instance)" }
    [pscustomobject]@{
        VM         = $f.Entity.Name
        Adapter    = $nic.Adapter
        PortGroup  = $nic.PortGroup
        Metric     = $f.MetricId
        Total      = $m.Sum
        MaxPer20s  = $m.Maximum
        Samples    = $m.Count
        From       = ($_.Group | Sort-Object Timestamp | Select-Object -First 1).Timestamp
        To         = ($_.Group | Sort-Object Timestamp | Select-Object -Last 1).Timestamp
    }
} | Sort-Object VM, Adapter, Metric |
    Export-Csv "$OutDir\02_vnic_dropped_summary.csv" -NoTypeInformation -Encoding UTF8

# --- 3. Switch / port group MTU ve teaming ---------------------------------
$pgNames = $vnics.PortGroup | Sort-Object -Unique

# VM'lerin bulundugu hostlardaki standart switch'ler ve bagli VDS'ler
$sw = @()
$sw += Get-VirtualSwitch -VMHost $hosts -Standard -ErrorAction SilentlyContinue |
       Select-Object @{n='Kind';e={'vSS'}}, @{n='Host';e={$_.VMHost.Name}}, Name, Mtu, @{n='Uplinks';e={$_.Nic -join ','}}
$sw += Get-VDSwitch -VMHost $hosts -ErrorAction SilentlyContinue | Sort-Object Name -Unique |
       Select-Object @{n='Kind';e={'VDS'}}, @{n='Host';e={''}}, Name, Mtu, @{n='Uplinks';e={$_.NumUplinkPorts}}
$sw | Export-Csv "$OutDir\03_switch_mtu.csv" -NoTypeInformation -Encoding UTF8

# Yalnizca VM'lerin kullandigi port group'larin teaming politikasi.
# Not: PowerCLI 'Failback' icin "obsolete" uyarisi verir ve bu sutunu ters
# gosterir; Failback sutununu dikkate almayin.
$team = @()
$team += Get-VDPortgroup -Name $pgNames -ErrorAction SilentlyContinue | Get-VDUplinkTeamingPolicy |
    Select-Object @{n='PortGroup';e={$_.VDPortgroup.Name}}, @{n='Switch';e={$_.VDPortgroup.VDSwitch.Name}},
        LoadBalancingPolicy, FailoverDetectionPolicy, NotifySwitches, Failback,
        @{n='Active';e={$_.ActiveUplinkPort -join ','}}, @{n='Standby';e={$_.StandbyUplinkPort -join ','}},
        @{n='Unused';e={$_.UnusedUplinkPort -join ','}}
$team += Get-VirtualPortGroup -VMHost $hosts -Standard -Name $pgNames -ErrorAction SilentlyContinue |
    Get-NicTeamingPolicy |
    Select-Object @{n='PortGroup';e={"$($_.VirtualPortGroup.Name) @ $($_.VirtualPortGroup.VMHostId)"}},
        @{n='Switch';e={$_.VirtualPortGroup.VirtualSwitchName}},
        LoadBalancingPolicy, NetworkFailoverDetectionPolicy, NotifySwitches, FailbackEnabled,
        @{n='Active';e={$_.ActiveNic -join ','}}, @{n='Standby';e={$_.StandbyNic -join ','}},
        @{n='Unused';e={$_.UnusedNic -join ','}}
$team | Export-Csv "$OutDir\03_portgroup_teaming.csv" -NoTypeInformation -Encoding UTF8

Write-Host "Tamamlandi: $OutDir"
