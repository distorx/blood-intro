# Builds the intro and installs it for the current user, with Start menu and desktop shortcuts.
# Run: powershell -ExecutionPolicy Bypass -File scripts\install.ps1      (add -Uninstall to remove it)
param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'Programs\BloodIntro'
$links = @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop')) | ForEach-Object { Join-Path $_ 'Blood Intro.lnk' }
if ($Uninstall) {
    foreach ($f in $links + (Join-Path $dir 'blood-intro.exe')) { if (Test-Path $f) { Remove-Item $f } }
    if ((Test-Path $dir) -and -not (Get-ChildItem $dir)) { Remove-Item $dir }
    'Blood Intro removed.'
    return
}
Set-Location (Split-Path $PSScriptRoot)
blood build blood_intro.main --release -o blood-intro.exe
if ($LASTEXITCODE -ne 0) { throw 'The build failed.' }
# Blood makes console programs. Mark this copy as a window program, so no console opens with it.
$bytes = [IO.File]::ReadAllBytes((Resolve-Path 'blood-intro.exe'))
$bytes[[BitConverter]::ToInt32($bytes, 60) + 24 + 68] = 2
New-Item -ItemType Directory -Force $dir | Out-Null
$exe = Join-Path $dir 'blood-intro.exe'
[IO.File]::WriteAllBytes($exe, $bytes)
$shell = New-Object -ComObject WScript.Shell
foreach ($f in $links) {
    $s = $shell.CreateShortcut($f)
    $s.TargetPath = $exe
    $s.WorkingDirectory = $dir
    $s.Description = 'Blood: a 3D game opening'
    $s.Save()
}
"Installed: $exe"
# Draw one hidden picture, so the shaders are compiled now and the first real start is quick.
$shot = Join-Path $env:TEMP 'shot10.bmp'
$env:INTRO_SHOT = '10'
Start-Process $exe -WorkingDirectory $env:TEMP -Wait
Remove-Item Env:INTRO_SHOT
if (Test-Path $shot) { Remove-Item $shot }
