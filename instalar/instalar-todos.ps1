# Instala/atualiza o Monitor Frota em todos os celulares conectados por depuracao Wi-Fi.
# Uso:  instalar-todos.bat            (acha e instala)
#       instalar-todos.bat -Parear    (pareia um celular novo com codigo antes)
param([switch]$Parear)
$ErrorActionPreference = 'Continue'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $dir
$PKG = 'com.frota.monitor'
$APK_URL = 'https://zael20.github.io/painel-mes-tfleet-bdv/app/monitor-frota.apk'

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
if (-not (Test-Path $apk)) { Write-Host 'Baixando APK...'; Invoke-WebRequest $APK_URL -OutFile $apk }
Write-Host ("APK: {0} ({1:N0} KB)" -f $apk, ((Get-Item $apk).Length/1KB))

# 3) Parear celular novo (Android 11+: Depuracao sem fio > Parear com codigo)
if ($Parear) {
  do {
    $hp = Read-Host 'IP:porta de PAREAMENTO mostrado no celular (Enter p/ sair)'
    if ($hp) { $code = Read-Host 'Codigo de 6 digitos'; & $adb pair $hp $code
      $cp = Read-Host 'Agora o IP:porta da tela Depuracao sem fio (Endereco IP e porta)'; if ($cp) { & $adb connect $cp } }
  } while ($hp)
}

# 4) Achar celulares: mDNS (depuracao sem fio) + porta 5555 na rede do hotspot
Write-Host 'Procurando celulares...'
& $adb mdns services | Select-String '_adb-tls-connect' | ForEach-Object {
  $hp = ($_.Line -split '\s+') | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+:\d+$' } | Select-Object -First 1
  if ($hp) { & $adb connect $hp | Out-Null }
}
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
  $a = (& $adb -s $s shell dpm set-active-admin "$PKG/.AdminReceiver" 2>&1) -join ' '
  $r.Admin = if ($a -match 'Success|already') {'OK'} else {"ERRO: $a"}
  $r.Versao = ((& $adb -s $s shell dumpsys package $PKG) | Select-String 'versionName=' | Select-Object -First 1).Line.Trim()
  & $adb -s $s shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 2>$null | Out-Null
  $res += [pscustomobject]$r
}
Write-Host "`n===== RESUMO =====" -ForegroundColor Cyan
$res | Format-Table -AutoSize
$res | Export-Csv "$dir\resumo-$(Get-Date -f yyyyMMdd-HHmm).csv" -NoTypeInformation -Encoding UTF8
