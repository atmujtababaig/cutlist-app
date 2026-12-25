# Runs on GitHub's Windows machines (install/release.yml), with Cutlist-Setup.exe and
# cutlist-app.zip beside it: installs and updates the way people do, before anybody gets it.
param([string]$Scenario)
$ErrorActionPreference = 'Continue'; $ProgressPreference = 'SilentlyContinue'
$fails = 0
function Check($name, $ok) { if ($ok) { "PASS  $name" } else { "FAIL  $name"; $script:fails++ } }
$old = 'https://github.com/' + $env:GITHUB_REPOSITORY + '/releases/download'
$url = 'http://localhost:3300'
$link = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Cutlist.lnk'
New-Item -ItemType Directory -Force seen | Out-Null
$env:CUTLIST_STALL_MS = '4000'

function Ver { ((Get-Content "$d\.cutlist-install" -Raw).Trim() -split ' ')[0] }
function Srv { Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -match '--port 3300' } }
function Up { try { (Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 10).StatusCode -eq 200 } catch { $false } }
function Ask($path = '', $method = 'GET') { try { Invoke-RestMethod "$url/__studio/update$path" -Method $method -TimeoutSec 20 } catch { $null } }
function Until($seconds, [scriptblock]$ok) { $end = (Get-Date).AddSeconds($seconds); while ((Get-Date) -lt $end) { if (& $ok) { return $true }; Start-Sleep -Milliseconds 400 }; $false }
function See($name) {
	try {
		Add-Type -AssemblyName System.Windows.Forms, System.Drawing
		$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $p = New-Object System.Drawing.Bitmap $b.Width, $b.Height
		[System.Drawing.Graphics]::FromImage($p).CopyFromScreen(0, 0, 0, 0, $p.Size); $p.Save("$PWD\seen\$name.png")
	} catch { "no picture: $_" }
}
function Launch { $p = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$d\Cutlist.ps1`"" -PassThru; if (-not $p.WaitForExit(200000)) { 'the launcher did not end'; $p.Kill() } }
# a double-click, and Enter on its Install button; nobody to answer anything else
function Setup {
	$t = Get-Date
	$p = Start-Process "$PWD\Cutlist-Setup.exe" -PassThru; $null = $p.Handle
	$keys = New-Object -ComObject WScript.Shell
	Check 'the Install page is there' (Until 40 { $keys.AppActivate('Setup - Cutlist') }); See 'install-page'
	$keys.SendKeys('{ENTER}')
	$p.WaitForExit(6000) | Out-Null; See 'setup'
	if (-not $p.WaitForExit(240000)) { See 'stuck'; Check 'Setup ends by itself' $false; Stop-Process -Name 'Cutlist-Setup*' -Force; return }
	"Setup took $([int]((Get-Date) - $t).TotalSeconds) s"
	Check 'Setup ends by itself' $true
	Check 'Cutlist opens by itself' (Until 60 { Up })
	if (Test-Path "$d\install.log") { Get-Content "$d\install.log" | Where-Object { $_ -match '^==|could not|error' } }
}
function Complete {
	Check 'the new version' ((Ver) -eq $version)
	Check 'one server' (@(Srv).Count -eq 1)
	Check 'the icon opens this one' ((New-Object -ComObject WScript.Shell).CreateShortcut($link).Arguments -eq "`"$d\Cutlist.vbs`"")
	Check 'ffmpeg runs' ((& "$d\runtime\bin\ffmpeg.exe" -version | Select-Object -First 1) -match 'ffmpeg version')
	Check 'ffprobe runs' ((& "$d\runtime\bin\ffprobe.exe" -version | Select-Object -First 1) -match 'ffprobe version')
	Check 'yt-dlp runs' ((& "$d\runtime\bin\yt-dlp.exe" --version) -match '^20\d\d')
	Check 'captions can load' ((& "$d\runtime\py312\python.exe" -c "import faster_whisper; print('loaded')") -eq 'loaded')
	Check 'nothing was downloaded' (-not (Select-String "$d\install.log" -Pattern 'Downloading|Installing' -Quiet))
}

function UpdateButton {
	'--- the Update button'
	$s = Ask; Check 'it knows its version' ($s.installed -and $s.version -eq $version)
	[IO.File]::WriteAllText("$d\.cutlist-releases", 'http://localhost:9000')
	& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\app\install\stop.ps1"; Launch
	Check 'it sees the newer version' ((Ask '?now=1').newest -eq $next)
	[IO.File]::WriteAllText("$PWD\which", 'stall')
	Ask '' 'POST' | Out-Null
	Check 'internet stops: it says so' (Until 25 { (Ask).phase -eq 'error' }); (Ask).error
	[IO.File]::WriteAllText("$PWD\which", 'ok')
	Ask '' 'POST' | Out-Null
	Check 'downloaded' (Until 60 { (Ask).phase -eq 'ready' })
	[IO.File]::WriteAllText("$PWD\studio-fake-worker.js", 'setInterval(() => {}, 1000)')
	$worker = Start-Process node -ArgumentList 'studio-fake-worker.js' -PassThru -WindowStyle Hidden
	$was = @(Srv)[0].ProcessId
	Ask '/apply' 'POST' | Out-Null
	Check 'an export is not cut off: it says so' (Until 60 { (Ask).error -match 'busy' }); (Ask).error
	Check 'and Cutlist keeps running' (@(Srv)[0].ProcessId -eq $was -and (Ver) -eq $version)
	$worker.Kill()
	Ask '' 'POST' | Out-Null; $null = Until 60 { (Ask).phase -eq 'ready' }
	$t = Get-Date; Ask '/apply' 'POST' | Out-Null
	Check 'updated and back by itself' (Until 120 { (Ask).version -eq $next }); "took $([int]((Get-Date) - $t).TotalSeconds) s"
	Check 'one server, a new one' (@(Srv).Count -eq 1 -and @(Srv)[0].ProcessId -ne $was)
	Check 'project list kept' ((Get-Content "$d\app\projects.local.json" -Raw) -match 'keep')
	if ($fails) { Get-Content "$d\install.log" }
}

# what a local "release page" hands out: v2 = this release with a higher number
Expand-Archive cutlist-app.zip x
$version = ((Get-Content x\cutlist\install\VERSION -Raw).Trim() -split ' ')[0]
$next = '9999.01.01.0000'
New-Item -ItemType Directory v2 | Out-Null
[IO.File]::WriteAllText("$PWD\x\cutlist\install\VERSION", "$next test"); [IO.File]::WriteAllText("$PWD\v2\version.txt", "$next test")
[IO.File]::WriteAllText("$PWD\x\cutlist\install\RELEASES", 'http://localhost:9000')
& "$env:SystemRoot\System32\tar.exe" -a -cf v2\cutlist-app.zip -C x cutlist
[IO.File]::WriteAllText("$PWD\serve.js", @'
const http = require('http'), fs = require('fs'), path = require('path');
http.createServer((q, r) => {
	const how = fs.readFileSync('which', 'utf8').trim(), f = path.join('v2', path.basename(q.url));
	if (!fs.existsSync(f)) { r.statusCode = 404; return r.end(); }
	const all = fs.readFileSync(f);
	r.setHeader('content-type', 'application/octet-stream'); r.setHeader('content-length', all.length);
	if (how === 'stall' && f.endsWith('.zip')) return r.write(all.subarray(0, all.length / 2)); // and then nothing
	r.end(all);
}).listen(9000);
'@)
[IO.File]::WriteAllText("$PWD\which", 'ok')
$web = Start-Process node -ArgumentList 'serve.js' -PassThru -WindowStyle Hidden
$keep = '{"keep":{"name":"keep","dir":"C:\\nope","adapter":"standard","plan":"src/plan.json"}}'
"Windows PowerShell $($PSVersionTable.PSVersion), Cutlist $version, scenario $Scenario"

if ($Scenario -eq 'fresh') {
	$d = "$env:LOCALAPPDATA\Programs\Cutlist"
	Setup; Complete; See 'opened'
	'--- Setup a second time, over a Cutlist that is running'
	[IO.File]::WriteAllText("$d\app\projects.local.json", $keep)
	Setup; Complete
	Check 'project list kept' ((Get-Content "$d\app\projects.local.json" -Raw) -match 'keep')
	'--- removing it'
	Start-Process "$d\unins000.exe" -ArgumentList '/VERYSILENT' -Wait
	Check 'removed' (Until 30 { -not (Test-Path "$d\app") -and -not (Test-Path $link) })
}

if ($Scenario -eq 'old') {
	# the other PCs: October's Cutlist in a folder of its own, running, its update stuck at ffmpeg
	$d = 'C:\My Stuff\Cutlist'
	$env:CUTLIST_DEST = $d; $env:CUTLIST_UPDATE = '1'; $env:CUTLIST_RELEASES = "$old/v2026.10.21.1432"
	Invoke-RestMethod "$old/v2026.10.21.1432/install-windows.ps1" | Invoke-Expression
	$env:CUTLIST_DEST = $env:CUTLIST_UPDATE = $env:CUTLIST_RELEASES = $null
	[IO.File]::WriteAllText("$d\app\projects.local.json", $keep)
	Launch; Check 'October Cutlist runs' ((Ver) -eq '2026.10.21.1432' -and (Up))
	New-Item -ItemType Directory -Force "$d\runtime\bin" | Out-Null; [IO.File]::WriteAllText("$d\runtime\bin\ffmpeg.exe", 'half a file')
	Setup; Complete
	Check 'project list kept' ((Get-Content "$d\app\projects.local.json" -Raw) -match 'keep')

	UpdateButton
}

if ($Scenario -eq 'button') {
	# only the Update button, without the Setup: a quick run while working on it
	$d = 'C:\My Stuff\Cutlist'
	Expand-Archive cutlist-app.zip o
	& powershell.exe -NoProfile -ExecutionPolicy Bypass -File o\cutlist\install\windows.ps1 -Dest $d
	[IO.File]::WriteAllText("$d\app\projects.local.json", $keep); Launch
	UpdateButton
}

if ($Scenario -eq 'launcher') {
	# a PC whose launcher still updates by itself (v2026.12.24.2147)
	$d = 'C:\ct\Cutlist'
	Invoke-WebRequest "$old/v2026.12.24.2147/cutlist-app.zip" -OutFile o.zip -UseBasicParsing; Expand-Archive o.zip o
	$env:CUTLIST_DEST = $d; $env:CUTLIST_UPDATE = '1'
	& powershell.exe -NoProfile -ExecutionPolicy Bypass -File o\cutlist\install\windows.ps1
	$env:CUTLIST_DEST = $env:CUTLIST_UPDATE = $null
	Check 'the December version is in' ((Ver) -eq '2026.12.24.2147')
	[IO.File]::WriteAllText("$d\.cutlist-releases", 'http://localhost:9000')
	Launch
	Check 'it updated itself' ((Ver) -eq $next)
	Check 'and opened' (Up)
	Check 'it has the Update button now' ((Ask).installed)
}

if ($Scenario -eq 'folder') {
	# a PC where Cutlist is a copied folder with an icon to its launch.vbs
	$d = "$env:LOCALAPPDATA\Programs\Cutlist"
	New-Item -ItemType Directory C:\studio | Out-Null
	[IO.File]::WriteAllText('C:\studio\launch.vbs', ''); [IO.File]::WriteAllText('C:\studio\projects.local.json', $keep)
	$l = (New-Object -ComObject WScript.Shell).CreateShortcut($link); $l.TargetPath = "$env:SystemRoot\System32\wscript.exe"; $l.Arguments = '"C:\studio\launch.vbs"'; $l.Save()
	Setup; Complete
	Check 'its projects came along' ((Get-Content "$d\app\projects.local.json" -Raw) -match 'keep')
}
$web.Kill()
"failures: $fails"; exit $fails
