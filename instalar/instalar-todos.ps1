# MONITOR FROTA - instalador pelo Wi-Fi (hotspot do notebook)
# Mostra os celulares encontrados, voce escolhe e ele faz tudo: instala, permissoes, Device Owner.
$ErrorActionPreference = 'Continue'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $dir
$PKG = 'com.frota.monitor'
$ADMIN = "$PKG/.AdminReceiver"
$APK_URL = 'https://raw.githubusercontent.com/gestao-integrada/gestao-integrada.github.io/claude/project-thread-upunnr/instalar/monitor-frota.apk?t=' + (Get-Random)

# ---------- adb e APK
$adb = Join-Path $dir 'platform-tools\adb.exe'
if (-not (Test-Path $adb)) {
  Write-Host 'Baixando adb (so na primeira vez)...'
  Invoke-WebRequest 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip' -OutFile "$dir\pt.zip"
  Expand-Archive "$dir\pt.zip" -DestinationPath $dir -Force; Remove-Item "$dir\pt.zip"
}
$env:ADB_MDNS_OPENSCREEN = '1'
& $adb kill-server 2>$null | Out-Null; & $adb start-server 2>$null | Out-Null
$apk = Join-Path $dir 'monitor-frota.apk'
Write-Host 'Baixando a versao mais recente do Monitor...'
Invoke-WebRequest $APK_URL -OutFile $apk

# Apps que vao junto (pasta monitor-frota/app/apps no GitHub)
$extra = @()
try {
  $lj = Invoke-RestMethod ('https://raw.githubusercontent.com/zael20/painel-mes-tfleet-bdv/main/monitor-frota/app/latest.json?t=' + (Get-Random))
  New-Item -ItemType Directory -Force "$dir\apps" | Out-Null
  foreach ($a in $lj.apps) {
    $f = "$dir\apps\$($a.pkg)-$($a.versionCode).apk"
    if (-not (Test-Path $f)) { Write-Host "Baixando $($a.name)..."; Invoke-WebRequest $a.url -OutFile $f }
    $extra += [pscustomobject]@{name=$a.name; pkg=$a.pkg; file=$f; opt=[bool]$a.optional}
  }
} catch { Write-Host 'Nao consegui ler a lista de apps extras (segue so o Monitor).' -ForegroundColor Yellow }

function Sh($s, $cmd) { ((& $adb -s $s shell $cmd 2>&1) -join "`n").Trim() }
function Find-Mdns($tipo) {
  & $adb mdns services 2>$null | Select-String $tipo | ForEach-Object {
    ($_.Line -split '\s+') | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+:\d+$' } } | Select-Object -Unique
}
function Connect-All {
  for ($i=0; $i -lt 3; $i++) { foreach ($hp in (Find-Mdns '_adb-tls-connect')) { & $adb connect $hp 2>$null | Out-Null }; Start-Sleep 1 }
  Start-Sleep 1
  $list = @()
  foreach ($l in (& $adb devices | Select-Object -Skip 1)) {
    if ($l -match '^(\S+)\s+device$') { $list += $Matches[1] }
  }
  # o mesmo celular pode aparecer 2x (mdns + ip); fica 1 por numero de serie
  $seen = @{}; $out = @()
  foreach ($s in $list) { $sn = Sh $s 'getprop ro.serialno'; if (-not $seen[$sn]) { $seen[$sn] = 1; $out += $s } }
  return $out
}
function Pair-New {
  Write-Host ''
  Write-Host 'No celular: Opcoes do desenvolvedor > Depuracao sem fio > Parear dispositivo com codigo de pareamento' -ForegroundColor Yellow
  $code = (Read-Host 'Digite SO o codigo de 6 numeros').Trim()
  if (-not $code) { return }
  for ($i=0; $i -lt 15; $i++) {
    foreach ($hp in (Find-Mdns '_adb-tls-pairing')) {
      $o = (& $adb pair $hp $code 2>&1) -join ' '
      if ($o -match 'Successfully') { Write-Host 'PAREADO!' -ForegroundColor Green; Start-Sleep 2; return }
    }
    Start-Sleep 2
  }
  Write-Host 'Nao achei o celular. Deixe a janelinha do codigo aberta e tente de novo.' -ForegroundColor Red
}

function Is-Owner($s) { (Sh $s 'dumpsys device_policy') -match "(?s)Device Owner.{0,300}$([regex]::Escape($PKG))" }
function Setup-Phone($s) {
  $r = [ordered]@{Celular=''; Instalar=''; Apps=''; Permissoes=''; Contas=''; DeviceOwner=''; Versao=''}
  $r.Celular = (Sh $s 'getprop ro.product.model') + ' Android ' + (Sh $s 'getprop ro.build.version.release') + ' ' + ($s -replace ':.*','' -replace '^adb-','')
  Write-Host "`n===== $($r.Celular) =====" -ForegroundColor Cyan

  Write-Host '1/4 Instalando...'
  $o = (& $adb -s $s install -r -g $apk 2>&1) -join ' '
  $r.Instalar = if ($o -match 'Success') {'OK'} else {"ERRO: $o"}

  $r.Apps = ''
  foreach ($a in $extra) {
    if ($a.opt -and (Sh $s "pm path $($a.pkg)")) { $r.Apps += "$($a.name) ja tinha (opcional); "; continue }
    Write-Host "   + $($a.name)"
    $o = (& $adb -s $s install -r -g $a.file 2>&1) -join ' '
    $r.Apps += $(if ($o -match 'Success') {"$($a.name) OK; "} else {"$($a.name) ERRO; "})
  }
  Write-Host '2/4 Permissoes...'
  $fail = @()
  $sdk = [int](Sh $s 'getprop ro.build.version.sdk')
  $plist = @('ACCESS_FINE_LOCATION','ACCESS_COARSE_LOCATION')
  if ($sdk -ge 29) { $plist += 'ACCESS_BACKGROUND_LOCATION' }
  if ($sdk -ge 31) { $plist += 'BLUETOOTH_CONNECT' }
  if ($sdk -ge 33) { $plist += 'POST_NOTIFICATIONS' }
  foreach ($p in $plist) {
    if (Sh $s "pm grant $PKG android.permission.$p") { $fail += $p } }
  foreach ($op in 'REQUEST_INSTALL_PACKAGES','GET_USAGE_STATS','RUN_ANY_IN_BACKGROUND','RUN_IN_BACKGROUND') { Sh $s "appops set $PKG $op allow" 2>$null | Out-Null }
  Sh $s "dumpsys deviceidle whitelist +$PKG" | Out-Null
  $r.Permissoes = if ($fail) {"falhou: $($fail -join ',')"} else {'OK'}

  Write-Host '3/4 Contas...'
  $already = Is-Owner $s
  if (-not $already) {
    for ($t=0; $t -lt 3; $t++) {
      if ((Sh $s 'dumpsys account') -match 'type=com.google.android.apps.tachyon') { Write-Host '   limpando conta escondida do Google Meet'; Sh $s 'pm clear com.google.android.apps.tachyon' | Out-Null; Start-Sleep 2 }
      $acc = Sh $s 'dumpsys account' | Select-String 'Account \{name=([^,]+), type=([^}]+)\}' -AllMatches |
        ForEach-Object { $_.Matches } | ForEach-Object { "$($_.Groups[2].Value): $($_.Groups[1].Value)" } | Select-Object -Unique
      if (-not $acc) { break }
      Write-Host "Contas no celular:`n  $($acc -join "`n  ")" -ForegroundColor Yellow
      Sh $s 'am start -a android.settings.SYNC_SETTINGS' | Out-Null
      Read-Host 'Abri a tela de Contas no celular. Toque em cada conta > Remover conta. Depois aperte Enter aqui'
    }
    $r.Contas = if ($acc) {"ainda tem: $($acc -join '; ')"} else {'nenhuma'}
  } else { $r.Contas = '-' }

  Write-Host '4/4 Device Owner...'
  if ($already) { $r.DeviceOwner = 'OK (ja era)' } else {
    $do = Sh $s "dpm set-device-owner $ADMIN"
    if ($do -match 'Success') { $r.DeviceOwner = 'OK' } else {
      Sh $s "dpm set-active-admin $ADMIN" | Out-Null
      $r.DeviceOwner = "NAO: $($do -replace '\s+',' ')" }
  }
  $v = Sh $s "dumpsys package $PKG" | Select-String 'versionName=(\S+)' | Select-Object -First 1
  if ($v) { $r.Versao = $v.Matches[0].Groups[1].Value }
  Sh $s "monkey -p $PKG -c android.intent.category.LAUNCHER 1" | Out-Null
  return [pscustomobject]$r
}

# ---------- menu
while ($true) {
  Write-Host "`nProcurando celulares no Wi-Fi..."
  $devs = @(Connect-All)
  Write-Host "`n============ CELULARES ENCONTRADOS ============" -ForegroundColor Cyan
  if (-not $devs) { Write-Host '  (nenhum ainda)' }
  for ($i=0; $i -lt $devs.Count; $i++) {
    $m = Sh $devs[$i] 'getprop ro.product.model'
    $v = Sh $devs[$i] "dumpsys package $PKG" | Select-String 'versionName=(\S+)' | Select-Object -First 1
    $ver = if ($v) { 'Monitor ' + $v.Matches[0].Groups[1].Value } else { 'sem Monitor' }
    $own = if (Is-Owner $devs[$i]) {' | Device Owner'} else {''}
    $andv = 'Android ' + (Sh $devs[$i] 'getprop ro.build.version.release')
    $via = if ($devs[$i] -match '[:.]') {'Wi-Fi'} else {'CABO'}
    Write-Host ("  [{0}] {1}  {2}  {3}  {4}  ({5}{6})" -f ($i+1), $m, $andv, $via, ($devs[$i] -replace ':.*',''), $ver, $own)
  }
  $na = & $adb devices | Where-Object { $_ -match 'unauthorized' }
  if ($na) { Write-Host '  ! Tem celular esperando: toque em PERMITIR na tela do celular e aperte Enter aqui.' -ForegroundColor Yellow }
  Write-Host '  Cabo USB: ligue a Depuracao USB no celular. Se nao aparecer, falta o driver USB da marca (Samsung, LG...).' -ForegroundColor DarkGray
  Write-Host ''
  Write-Host '  Numero (ex: 1 ou 1,3) = preparar esses     T = todos'
  Write-Host '  N = parear celular novo     Enter = procurar de novo     S = sair'
  $op = (Read-Host 'Escolha').Trim().ToUpper()
  if ($op -eq 'S') { break }
  if ($op -eq 'N') { Pair-New; continue }
  if (-not $op) { continue }
  $sel = if ($op -eq 'T') { $devs } else { $op -split '[ ,;]+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { $devs[[int]$_ - 1] } | Where-Object { $_ } }
  $res = @(); foreach ($s in $sel) { $res += Setup-Phone $s }
  Write-Host "`n================ RESUMO ================" -ForegroundColor Cyan
  $res | Format-List
  $res | Export-Csv "$dir\resumo-$(Get-Date -f yyyyMMdd-HHmm).csv" -NoTypeInformation -Encoding UTF8 -Append
}
