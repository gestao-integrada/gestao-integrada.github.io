# Instala/atualiza o Monitor Frota em todos os celulares conectados por depuracao Wi-Fi.
param([switch]$Parear)
$ErrorActionPreference = 'Continue'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $dir
$PKG = 'com.frota.monitor'
$APK_URL = 'https://raw.githubusercontent.com/gestao-integrada/gestao-integrada.github.io/claude/project-thread-upunnr/instalar/monitor-frota.apk?t=' + (Get-Random)

# 1) adb (baixa platform-tools se nao achar)
$adb = (Get-Command adb -ErrorAction SilentlyContinue).Source
if (-not $adb) { $adb = Join-Path $dir 'platform-tools\adb.exe' }
if (-not (Test-Path $adb)) {
  Write-Host 'Baixando adb (platform-tools)...'
  Invoke-WebRequest 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip' -OutFile "$dir\pt.zip"
  Expand-Archive "$dir\pt.zip" -DestinationPath $dir -Force; Remove-Item "$dir\pt.zip"
  $adb = Join-Path $dir 'platform-tools\adb.exe'
}
& $adb start-server | Out-Null

# 2) APK (usa monitor-frota.apk da pasta, senao baixa o mais recente)
$apk = Join-Path $dir 'monitor-frota.apk'
Write-Host 'Baixando APK mais recente (0.8.0)...'; Invoke-WebRequest $APK_URL -OutFile $apk
Write-Host ("APK: {0} ({1:N0} KB)" -f $apk, ((Get-Item $apk).Length/1KB))

# 3) Parear celulares (so precisa do codigo de 6 numeros; o resto o script acha)
$env:ADB_MDNS_OPENSCREEN = '1'
& $adb kill-server | Out-Null; & $adb start-server | Out-Null
function Find-Mdns($tipo) {
  & $adb mdns services | Select-String $tipo | ForEach-Object {
    ($_.Line -split '\s+') | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+:\d+$' } } | Select-Object -Unique
}
while ($true) {
  Write-Host ''
  Write-Host 'CELULAR NOVO: Depuracao sem fio > Parear dispositivo com codigo de pareamento.' -ForegroundColor Yellow
  $code = Read-Host 'Digite SO o codigo de 6 numeros (ou so Enter para instalar)'
  if (-not $code) { break }
  $code = $code.Trim(); $ok = $false
  for ($i=0; $i -lt 15 -and -not $ok; $i++) {
    foreach ($hp in (Find-Mdns '_adb-tls-pairing')) {
      $o = (& $adb pair $hp $code 2>&1) -join ' '; Write-Host $o
      if ($o -match 'Successfully') { $ok = $true; break }
    }
    if (-not $ok) { Start-Sleep 2 }
  }
  if ($ok) { Write-Host 'PAREADO!' -ForegroundColor Green } else { Write-Host 'Nao achei o celular. Deixe a janelinha do codigo aberta e tente de novo.' -ForegroundColor Red }
}

# 4) Conectar: mDNS (depuracao sem fio) + porta 5555 na rede do hotspot
Write-Host 'Procurando celulares...'
for ($i=0; $i -lt 5; $i++) { foreach ($hp in (Find-Mdns '_adb-tls-connect')) { & $adb connect $hp | Out-Null }; Start-Sleep 1 }
$nets = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Where-Object { $_.IPAddress -like '192.168.137.*' }   # rede padrao do hotspot do Windows
foreach ($n in $nets) {
  $base = $n.IPAddress -replace '\.\d+$',''
  $jobs = 2..254 | ForEach-Object {
    $ip = "$base.$_"; $c = New-Object Net.Sockets.TcpClient
    @{ip=$ip; c=$c; t=$c.ConnectAsync($ip,5555)}
  }
  Start-Sleep -Milliseconds 800
  foreach ($j in $jobs) { if ($j.t.Status -eq 'RanToCompletion' -and $j.c.Connected) { & $adb connect "$($j.ip):5555" | Out-Null }; $j.c.Close() }
}
Start-Sleep 2
$devs = & $adb devices | Select-Object -Skip 1 | Where-Object { $_ -match '\tdevice$' } | ForEach-Object { ($_ -split "`t")[0] }
$naut = & $adb devices | Where-Object { $_ -match 'unauthorized' }
if ($naut) { Write-Host "ATENCAO: aceite 'Permitir depuracao' na tela destes: $naut" -ForegroundColor Yellow }
if (-not $devs) { Write-Host 'Nenhum celular encontrado.' -ForegroundColor Red; exit 1 }
Write-Host "Encontrados: $($devs.Count)"

# 5) Instalar + permissoes em cada um
$perms = 'ACCESS_FINE_LOCATION','ACCESS_COARSE_LOCATION','ACCESS_BACKGROUND_LOCATION','POST_NOTIFICATIONS','BLUETOOTH_CONNECT'
$res = @()
foreach ($s in $devs) {
  $r = [ordered]@{Serial=$s; Modelo=''; Instalar=''; Permissoes=''; Admin=''; Versao=''}
  $r.Modelo = (& $adb -s $s shell getprop ro.product.model).Trim()
  Write-Host "`n== $s ($($r.Modelo)) =="
  $out = (& $adb -s $s install -r -g $apk 2>&1) -join ' '
  $r.Instalar = if ($out -match 'Success') {'OK'} else {"ERRO: $out"}
  $fail = @()
  foreach ($p in $perms) { $o = & $adb -s $s shell pm grant $PKG "android.permission.$p" 2>&1; if ($o) { $fail += $p } }
  & $adb -s $s shell appops set $PKG REQUEST_INSTALL_PACKAGES allow | Out-Null
  & $adb -s $s shell appops set $PKG GET_USAGE_STATS allow | Out-Null
  & $adb -s $s shell appops set $PKG ACCESS_BACKGROUND_LOCATION allow 2>$null | Out-Null
  & $adb -s $s shell appops set $PKG RUN_ANY_IN_BACKGROUND allow | Out-Null
  & $adb -s $s shell cmd deviceidle whitelist "+$PKG" | Out-Null
  $r.Permissoes = if ($fail) {"falhou: $($fail -join ',')"} else {'OK'}
  $do = (& $adb -s $s shell dpm set-device-owner "$PKG/.AdminReceiver" 2>&1) -join ' '
  Write-Host "Device Owner: $do"
  if ($do -match 'Success|already') { $r.Admin = 'DEVICE OWNER' } else {
    $a = (& $adb -s $s shell dpm set-active-admin "$PKG/.AdminReceiver" 2>&1) -join ' '
    $r.Admin = if ($a -match 'Success|already') {"so admin (DO falhou: $do)"} else {"ERRO: $a"} }
  $r.Versao = ((& $adb -s $s shell dumpsys package $PKG) | Select-String 'versionName=|versionCode=' | Select-Object -First 1).Line.Trim()
  & $adb -s $s shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 2>$null | Out-Null
  $res += [pscustomobject]$r
}
Write-Host "`n===== RESUMO =====" -ForegroundColor Cyan
$res | Format-Table -AutoSize
$res | Export-Csv "$dir\resumo-$(Get-Date -f yyyyMMdd-HHmm).csv" -NoTypeInformation -Encoding UTF8
