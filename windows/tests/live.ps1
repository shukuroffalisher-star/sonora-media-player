# Настоящая программа в настоящей Windows: ставим, нажимаем, снимаем экран.
param($Setup, $Drive, $Media, $Out)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
New-Item -ItemType Directory -Force $Out | Out-Null
$env:SONORA_HOME = "$Out\home"; $env:SONORA_STATS = '1'
$fail = 0
function Bad($t) { Write-Host "НЕ ТАК: $t"; $script:fail++ }
function D { & $Drive @args; if ($LASTEXITCODE) { Bad "drive $args" } }
function State { Get-Content "$env:SONORA_HOME\state.json" -Raw -Encoding UTF8 | ConvertFrom-Json }
function Alive($t) { if (-not (Get-Process sonora -ErrorAction SilentlyContinue)) { Bad "программы нет после: $t" } }
Write-Host (Get-CimInstance Win32_OperatingSystem).Caption
Start-Process $Setup '/S' -Wait
$exe = "$env:LOCALAPPDATA\Programs\Sonora\sonora.exe"
if (-not (Test-Path $exe)) { Bad 'не установилось'; exit 1 }
Write-Host (Get-Item $exe).VersionInfo.FileVersion
Start-Process $exe
D wait 2500 size shot "$Out\01-empty.png"
Alive 'пустой запуск'
Start-Process $exe "`"$Media\тема.m4a`""
D wait 2500 shot "$Out\02-music.png"
Alive 'музыка'
Start-Process $exe "`"$Media\h264.mp4`""
D wait 3500 shot "$Out\03-video.png"
Alive 'видео'
D stage-key 0x46 wait 2500 shot "$Out\04-full.png" stage-key 0x1B wait 800 stage-size
D key 0x31 ctrl wait 500 key 0x32 ctrl wait 500 shot "$Out\05-eq.png"
D key 0xBC ctrl wait 600 shot "$Out\06-settings.png"
D click 300 236 wait 500 shot "$Out\07-future.png"
D key 0x70 wait 400 shot "$Out\08-tips.png"
D key 0x35 ctrl wait 9000 shot "$Out\09-ambient.png"
D key 0x31 ctrl key 0x34 ctrl wait 2500 shot "$Out\10-visual.png"
D stage-click 200 100 wait 900 shot "$Out\11-visual2.png" stage-click 200 100 wait 900 stage-click 200 100 wait 900 shot "$Out\12-visual4.png"
D key 0x34 ctrl wait 300
Alive 'виды и визуализации'
$s = State
if ($s.playlist.Count -ne 2) { Bad "в списке $($s.playlist.Count)" }
if ($s.settings.kind -ne 1) { Bad "вид $($s.settings.kind)" }
if ($s.settings.visual -ne 3) { Bad "картинка $($s.settings.visual)" }
# случайные нажатия, без верхней строки с крестиком
$r = New-Object Random 7
for ($i = 0; $i -lt 12; $i++) {
  $a = @()
  for ($k = 0; $k -lt 10; $k++) { $a += 'click', $r.Next(20, 430), $r.Next(40, 200) }
  $a += 'key', @('0x4E', '0x50', '0x20', '0x27', '0x25', '0x56', '0xDD', '0xDB', '0x4D', '0x1B')[$r.Next(10)], 'key', '0x1B'
  & $Drive @a | Out-Null
}
D shot "$Out\13-random.png"
Alive 'случайные нажатия'
if (Test-Path "$env:SONORA_HOME\stats.txt") { Get-Content "$env:SONORA_HOME\stats.txt" -Tail 3 }
$p = Get-Process sonora -ErrorAction SilentlyContinue
if ($p) { Write-Host "Память $([int]($p.PrivateMemorySize64/1MB)) МБ" }
D key 0x1B close wait 2500
if (Get-Process sonora -ErrorAction SilentlyContinue) { Bad 'не закрылась' ; Stop-Process -Name sonora }
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='Application Error'} -MaxEvents 3 -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'sonora' } | ForEach-Object { Bad $_.Message }
# YouTube, если есть WebView2
Remove-Item "$env:SONORA_HOME\state.json" -ErrorAction SilentlyContinue
Start-Process $exe 'https://www.youtube.com/watch?v=aqz-KE-bpKQ'
D wait 12000 shot "$Out\14-youtube.png" size
Alive 'YouTube'
Stop-Process -Name sonora -ErrorAction SilentlyContinue
Start-Sleep 1
Start-Process "$env:LOCALAPPDATA\Programs\Sonora\uninstall.exe" '/S' -Wait
Start-Sleep 3
if (Test-Path $exe) { Bad 'не удалилась' }
Write-Host "Живая проверка: ошибок $fail"
exit $fail
