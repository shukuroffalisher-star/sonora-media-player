# Настоящая программа в настоящей Windows: ставим, нажимаем, снимаем экран.
param($Setup, $Drive, $Media, $Out)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
New-Item -ItemType Directory -Force $Out | Out-Null
$env:SONORA_HOME = "$Out\home"; $env:SONORA_STATS = '1'
function Home($dir, $json) { New-Item -ItemType Directory -Force $dir | Out-Null; [IO.File]::WriteAllText("$dir\state.json", $json) }
Home $env:SONORA_HOME '{"settings":{"language":"ru"}}'
# сцены раздаёт эта же машина
$shop = Start-Process python -ArgumentList '-m', 'http.server', '8097', '--bind', '127.0.0.1', '--directory', "`"$Media\scenes`"" -PassThru -WindowStyle Hidden
$env:SONORA_SCENES = 'http://127.0.0.1:8097'
$fail = 0
function Bad($t) { Write-Host "НЕ ТАК: $t"; $script:fail++ }
function D { Stop-Process -Name wsl -Force -ErrorAction SilentlyContinue; & $Drive @args; if ($LASTEXITCODE) { Bad "drive $args" } }
function State { Get-Content "$env:SONORA_HOME\state.json" -Raw -Encoding UTF8 | ConvertFrom-Json }
function Stats($n = 1) { Get-Content "$env:SONORA_HOME\stats.txt" -Tail $n -Encoding UTF8 }
function Alive($t) { if (-not (Get-Process sonora -ErrorAction SilentlyContinue)) { Bad "программы нет после: $t" } }
Write-Host (Get-CimInstance Win32_OperatingSystem).Caption
# чужие окна не мешают
(New-Object -ComObject Shell.Application).MinimizeAll()
Stop-Process -Name StartMenuExperienceHost -Force -ErrorAction SilentlyContinue # открытое меню «Пуск» перехватывает щелчки
Start-Process $Setup '/S' -Wait
$exe = "$env:LOCALAPPDATA\Programs\Sonora\sonora.exe"
if (-not (Test-Path $exe)) { Bad 'не установилось'; exit 1 }
if ((Get-ChildItem "$(Split-Path $exe)\Sounds\*.m4a" -ErrorAction SilentlyContinue).Count -ne 10) { Bad 'записи звуков не установились' }
D dismiss 'System Properties' dismiss 'Get Started' wait 700 dismiss 'Performance Options'
Start-Process $exe
D wait 2000 size shot "$Out\01-empty.png"
Start-Process $exe "`"$Media\тема.m4a`""
D dismiss 'Get Started' wait 1500 click 230 14 wait 200 key 0x35 ctrl wait 6000 shot "$Out\02-ambient.png"
Alive 'музыка'
# первая сцена: скачивается, включается, поверх неё приветствие
D click 100 345 wait 5000 shot "$Out\03-greeting.png" stage-key 0x0D wait 1500 shot "$Out\03-scene.png"
Write-Host "Сцена: $(Stats)"
if (-not (Get-ChildItem "$env:SONORA_HOME\Ambient\*.mp4" -ErrorAction SilentlyContinue)) { Bad 'сцена не скачалась' }
if ((State).settings.scene -ne 'first') { Bad "сцена $((State).settings.scene)" }
# фотоальбом
D click 105 218 wait 400 click 100 345 wait 5000 shot "$Out\03-album.png"
if ((State).settings.scene -ne 'ph') { Bad "альбом $((State).settings.scene)" }
if ((Get-ChildItem "$env:SONORA_HOME\Ambient\p4.jpg" -ErrorAction SilentlyContinue).Length -lt 1000) { Bad 'альбом не скачался' }
D stage-right 200 100 wait 500 shot "$Out\03-album-menu.png" stage-key 0x1B
# фоновые звуки
D key 0x36 ctrl wait 400 click 60 218 wait 1000 drag 240 292 330 292 wait 1900 shot "$Out\03-calm.png"
if (-not ((State).calm.volume -gt 0.4)) { Bad "громкость звуков $((State).calm.volume)" }
D wheel 200 320 -20 wait 500 shot "$Out\03-calm-end.png" key 0x35 ctrl wait 300
Alive 'фоновые звуки'
D key 0x34 ctrl wait 1200 shot "$Out\04-visual1.png"
foreach ($i in 2..6) { D stage-click 200 100 wait 1900 shot "$Out\04-visual$i.png" }
$s = State
if ($s.settings.visual -ne 5) { Bad "картинка $($s.settings.visual)" }
D key 0x34 ctrl key 0xBC ctrl wait 400
# виды и темы
D click 274 219 wait 1900 shot "$Out\05-future.png"
D click 230 311 wait 1900 shot "$Out\06-future-light.png"
if ((State).settings.kind -ne 1) { Bad "вид $((State).settings.kind)" }
D click 200 281 wait 1900 shot "$Out\07-minimal-light.png"
D click 150 195 wait 1900 shot "$Out\08-minimal-dark.png"
D click 150 139 wait 1900 shot "$Out\09-back.png"
$s = State
if ($s.settings.kind -ne 0 -or $s.settings.mode -ne 0) { Bad "вид $($s.settings.kind), тема $($s.settings.mode)" }
# спектр: щелчки его не прячут, убирает меню, возвращает «…»
D click 325 55 wait 300 click 325 55 wait 300 click 325 55 wait 300 click 325 55 wait 1900
if ((State).settings.spectrum -ne 1) { Bad "спектр после четырёх щелчков: $((State).settings.spectrum)" }
D right 325 55 wait 500 shot "$Out\20-spectrum-menu.png" key 0x26 key 0x0D wait 1900 shot "$Out\21-spectrum-off.png"
if ((State).settings.spectrum -ne 3) { Bad "спектр не убрался: $((State).settings.spectrum)" }
D click 25 154 wait 500 shot "$Out\22-spectrum-back.png" key 0x26 key 0x26 key 0x26 key 0x26 key 0x26 key 0x26 key 0x0D wait 1900
if ((State).settings.spectrum -ne 0) { Bad "спектр не вернулся: $((State).settings.spectrum)" }
D key 0x31 ctrl
Start-Process $exe "`"$Media\h264.mp4`""
D wait 3500 shot "$Out\10-video.png"
Write-Host "Видео: $(Stats)"
D stage-twice 200 100 wait 3500 shot "$Out\11-full.png"
Write-Host "Весь экран: $(Stats)"
D stage-key 0x1B wait 500 stage-size stage-right 200 100 wait 500 shot "$Out\12-menu.png" stage-key 0x1B
D click 25 154 wait 400 shot "$Out\13-more.png" key 0x1B wait 200
if ((State).playlist.Count -ne 2) { Bad "в списке $((State).playlist.Count)" }
# удалить и вернуть
D click 150 246 key 0x2E wait 2200
if ((State).playlist.Count -ne 1) { Bad 'не удалилось' }
D key 0x5A ctrl wait 2200
if ((State).playlist.Count -ne 2) { Bad 'не вернулось' }
Alive 'виды'
# случайные нажатия, без верхней строки с крестиком
$r = New-Object Random 7
for ($i = 0; $i -lt 10; $i++) {
  $a = @()
  for ($k = 0; $k -lt 10; $k++) { $a += 'click', $r.Next(20, 430), $r.Next(40, 200) }
  $a += 'key', @('0x4E', '0x50', '0x20', '0x27', '0x25', '0x56', '0xDD', '0xDB', '0x4D', '0x1B')[$r.Next(10)], 'key', '0x1B'
  & $Drive @a | Out-Null
}
D shot "$Out\14-random.png"
Alive 'случайные нажатия'
$p = Get-Process sonora -ErrorAction SilentlyContinue
if ($p) { Write-Host "Память $([int]($p.PrivateMemorySize64/1MB)) МБ" }
D key 0x1B close wait 2000
if (Get-Process sonora -ErrorAction SilentlyContinue) { Bad 'не закрылась' ; Stop-Process -Name sonora }
# первый запуск и другие языки: окна влезают, переводы на месте
foreach ($c in 'en', 'de', 'ar', 'ja', 'hi') {
  $env:SONORA_HOME = "$Out\lang-$c"
  if ($c -eq 'en') { Remove-Item -Recurse $env:SONORA_HOME -ErrorAction SilentlyContinue } else { Home $env:SONORA_HOME "{`"settings`":{`"language`":`"$c`"},`"window`":{`"panel`":0}}" }
  Start-Process $exe
  if ($c -eq 'en') { D wait 2500 shot "$Out\30-$c-welcome.png" }
  D wait 1500 key 0x35 ctrl wait 2500 shot "$Out\30-$c-ambient.png" key 0x36 ctrl wait 500 shot "$Out\30-$c-calm.png" key 0xBC ctrl wait 500 wheel 200 300 -5 wait 300 shot "$Out\30-$c-settings.png"
  Alive "язык $c"
  D close wait 1500
}
Stop-Process $shop.Id -ErrorAction SilentlyContinue
Home "$Out\home32" '{"settings":{"language":"ru"}}'
# 32-битная программа отдельно: установщик здесь ставит 64-битную
$x86 = Join-Path (Split-Path (Split-Path $Drive)) 'win-i686\sonora.exe'
$env:SONORA_HOME = "$Out\home32"
Start-Process $x86 "`"$Media\hevc.mkv`""
D wait 3500 shot "$Out\18-x86.png"
Write-Host "32 бита: $(Stats)"
Alive '32 бита'
D close wait 2000
if (Get-Process sonora -ErrorAction SilentlyContinue) { Bad '32 бита: не закрылась' ; Stop-Process -Name sonora }
$env:SONORA_HOME = "$Out\home"
# для сравнения: та же страница YouTube в обычном Edge
$page = "$Out\page"; New-Item -ItemType Directory -Force $page | Out-Null
'<meta name=referrer content=strict-origin-when-cross-origin><body style="margin:0"><iframe width=800 height=450 allow=autoplay src="https://www.youtube.com/embed/aqz-KE-bpKQ?autoplay=1&mute=1"></iframe>' | Set-Content "$page\yt.html"
$web = Start-Process python -ArgumentList '-m', 'http.server', '8098', '--bind', '127.0.0.1', '--directory', "`"$page`"" -PassThru -WindowStyle Hidden
Start-Sleep 1
$edge = Start-Process 'msedge' "--headless=new --user-data-dir=`"$Out\edge`" --window-size=820,560 --timeout=12000 --virtual-time-budget=12000 --screenshot=`"$Out\19-edge.png`" http://127.0.0.1:8098/yt.html" -PassThru
$edge.WaitForExit(30000) | Out-Null
Stop-Process $web.Id -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force "$Out\edge" -ErrorAction SilentlyContinue
# сайты, если есть WebView2
foreach ($u in 'https://www.youtube.com/watch?v=aqz-KE-bpKQ', 'https://www.youtube.com/watch?v=jNQXAC9IVRw', 'https://vimeo.com/76979871') {
  Remove-Item "$env:SONORA_HOME\*.json", "$env:SONORA_HOME\stats.txt" -ErrorAction SilentlyContinue
  Home $env:SONORA_HOME '{"settings":{"language":"ru"}}'
  Start-Process $exe $u
  $n = $u -replace '\W', ''
  D wait 9000 shot "$Out\15-$n.png"
  Write-Host "$u $(Stats)"
  Get-Content "$env:SONORA_HOME\stats.txt" -Encoding UTF8 | Where-Object { $_ -match 'YouTube|код|компонент|открыл' } | Select-Object -First 1
  Alive $u
  D close wait 1500
}
# обновление: сервер на этой же машине предлагает версию 9.9.9
$dir = "$Out\update"; New-Item -ItemType Directory -Force $dir | Out-Null
Copy-Item $Setup "$dir\setup.exe"
@{ version = '9.9.9'; url = 'http://127.0.0.1:8099/setup.exe'; sha256 = (Get-FileHash $Setup).Hash.ToLower(); size = (Get-Item $Setup).Length; notes = '' } | ConvertTo-Json | Set-Content "$dir\latest.json"
$srv = Start-Process python -ArgumentList '-m', 'http.server', '8099', '--bind', '127.0.0.1', '--directory', "`"$dir`"" -PassThru -WindowStyle Hidden
Start-Sleep 2
Remove-Item "$env:SONORA_HOME\*.json" -ErrorAction SilentlyContinue
Home $env:SONORA_HOME '{"settings":{"language":"ru"}}'
$env:SONORA_RELEASES = 'http://127.0.0.1:8099/latest.json'
$old = (Start-Process $exe -PassThru).Id
D wait 2000 click 230 14 wait 300 key 0xBC ctrl wait 300 wheel 200 300 -20 wait 500 shot "$Out\16-update.png" click 180 377 wait 14000 shot "$Out\17-updated.png"
$new = (Get-Process sonora -ErrorAction SilentlyContinue).Id
if (-not $new -or $new -eq $old) { Bad "обновление: было $old, стало $new" } else { Write-Host 'Обновление: установилось и запустилось' }
Stop-Process -Name sonora -ErrorAction SilentlyContinue
Stop-Process $srv.Id -ErrorAction SilentlyContinue
Remove-Item -Recurse $dir -ErrorAction SilentlyContinue
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='Application Error'} -MaxEvents 5 -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'sonora' } | ForEach-Object { Bad $_.Message }
Start-Process "$env:LOCALAPPDATA\Programs\Sonora\uninstall.exe" '/S' -Wait
Start-Sleep 3
if (Test-Path (Split-Path $exe)) { Bad 'не удалилась' }
Write-Host "Живая проверка: ошибок $fail"
exit $fail
