<#
  Exc-Uplink.ps1
  ESXi fiziksel uplink (vmnic) drop / error sayaclarini iki olcumle karsilastirir.
  Sadece okuma yapar.

  Neden iki olcum: esxcli sayaclari host acilisindan beri kumulatiftir.
  Aradaki fark, olcum suresince gercekten drop olup olmadigini gosterir.

  Cikti (CSV):
    uplink_t0.csv     ilk olcum
    uplink_t1.csv     ikinci olcum
    uplink_delta.csv  iki olcum arasindaki fark (her sayac icin)

  Kullanim:
    Connect-VIServer vcenter.domain.local
    .\Exc-Uplink.ps1 -VMHost 'esxi01','esxi02' -VDSwitch 'DVS-PROD'        # 10 dk arayla
    .\Exc-Uplink.ps1 -VMHost 'esxi01' -Minutes 2                            # kisa deneme

  -VDSwitch verilirse o VDS'e bagli vmnic'ler OnVDS = True olarak isaretlenir;
  boylece incelenen port group'un hangi uplink'lerden gectigi gorulur.
#>
param(
    [Parameter(Mandatory)][string[]]$VMHost,    # incelenecek ESXi host'lari
    [string]$VDSwitch = '',                     # istege bagli: VM'lerin bagli oldugu VDS
    [int]$Minutes = 10,                         # iki olcum arasindaki sure
    [string]$OutDir = ".\exch-uplink-$(Get-Date -f yyyyMMdd-HHmm)"
)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$hosts = Get-VMHost -Name $VMHost
$vds   = if ($VDSwitch) { Get-VDSwitch -Name $VDSwitch -ErrorAction SilentlyContinue }

# Bu alanlar sayac degil; fark hesabinin disinda tutulur
$fixed = 'Time','Host','NIC','OnVDS','Link','Speed','MTU'

# Tum host'larin tum vmnic'leri icin anlik sayaclari okur
function Get-Snap {
    foreach ($h in $hosts) {
        $esx = Get-EsxCli -VMHost $h -V2
        $vdsNics = @()
        if ($vds) { $vdsNics = @((Get-VMHostNetworkAdapter -VMHost $h -Physical -DistributedSwitch $vds -ErrorAction SilentlyContinue).Name) }
        foreach ($n in $esx.network.nic.list.Invoke()) {
            # stats.get bir dizi dondurur; [0] olmadan sayaclar yerine dizi
            # ozellikleri (Count, Length...) okunur ve CSV bos gelir.
            $s = @($esx.network.nic.stats.get.Invoke(@{nicname = $n.Name}))[0]
            $o = [ordered]@{
                Time = (Get-Date).ToString('s'); Host = $h.Name; NIC = $n.Name
                OnVDS = ($vdsNics -contains $n.Name); Link = $n.LinkStatus; Speed = $n.Speed; MTU = $n.MTU
            }
            foreach ($p in $s.PSObject.Properties) { if ($p.Name -ne 'NICName') { $o[$p.Name] = $p.Value } }
            [pscustomobject]$o
        }
    }
}

Write-Host "Ilk olcum..."
$a = @(Get-Snap)
$a | Export-Csv "$OutDir\uplink_t0.csv" -NoTypeInformation -Encoding UTF8
Write-Host "$Minutes dk bekleniyor..."
Start-Sleep -Seconds ($Minutes * 60)
$b = @(Get-Snap)
$b | Export-Csv "$OutDir\uplink_t1.csv" -NoTypeInformation -Encoding UTF8

# Her host / vmnic icin her sayacin iki olcum arasindaki farki
$keys = $b[0].PSObject.Properties.Name | Where-Object { $_ -notin $fixed }
$delta = foreach ($r in $b) {
    $p = $a | Where-Object { $_.Host -eq $r.Host -and $_.NIC -eq $r.NIC }
    $o = [ordered]@{ Host = $r.Host; NIC = $r.NIC; OnVDS = $r.OnVDS; Minutes = $Minutes }
    foreach ($k in $keys) {
        [int64]$x = 0; [int64]$y = 0
        if ([int64]::TryParse("$($r.$k)", [ref]$x) -and [int64]::TryParse("$($p.$k)", [ref]$y)) { $o[$k] = $x - $y }
    }
    [pscustomobject]$o
}
$delta | Export-Csv "$OutDir\uplink_delta.csv" -NoTypeInformation -Encoding UTF8

# Adinda drop, error ya da miss gecen sayaclardan artan varsa ekrana yaz
$errKeys = $keys | Where-Object { $_ -match 'drop|error|miss' }
$bad = $delta | Where-Object { $d = $_; $errKeys | Where-Object { $d.$_ -gt 0 } }
if ($bad) {
    Write-Warning "Olcum suresince drop/error artan uplink'ler:"
    $bad | Format-Table Host, NIC, OnVDS, ($errKeys | Where-Object { ($bad.$_ | Measure-Object -Sum).Sum -gt 0 }) -AutoSize
} else {
    Write-Host "Olcum suresince hicbir uplink'te drop/error artisi yok."
}
Write-Host "Tamamlandi: $OutDir"
