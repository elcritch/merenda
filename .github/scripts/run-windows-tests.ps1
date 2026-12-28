# Run one test program built by build-windows-tests.sh on a Windows runner.
param(
  [Parameter(Mandatory)] [string] $Name,
  [int] $TimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'

# The programs embed source paths from their build under Wine, Z:\tmp\m. Map the
# same path to this checkout so tests find their fixtures.
if (-not (Test-Path 'Z:\tmp\m')) {
  $root = Join-Path $env:RUNNER_TEMP 'wine-root'
  New-Item -ItemType Directory -Force -Path "$root\tmp" | Out-Null
  New-Item -ItemType Junction -Path "$root\tmp\m" -Target $env:GITHUB_WORKSPACE | Out-Null
  subst Z: $root
  if ($LASTEXITCODE -ne 0) { throw 'Could not map drive Z:' }
}

# Leave MinGW off PATH, so a missing static runtime fails here.
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
$program = "Z:\tmp\m\build\windows-tests\$Name.exe"
$process = Start-Process -FilePath $program -WorkingDirectory 'Z:\tmp\m' -NoNewWindow -PassThru
# Keep the handle open. Without it, ExitCode is empty after the process exits.
$null = $process.Handle
if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
  taskkill /T /F /PID $process.Id | Out-Null
  Write-Host "::error::$Name did not finish within $TimeoutSeconds seconds."
  exit 1
}
Write-Host "$Name exit code: $($process.ExitCode)"
exit $process.ExitCode
