param(
  [int]$Threads = 50,
  [int]$RampSeconds = 10,
  [int]$DurationSeconds = 30,
  [string]$HostName = "host.docker.internal",
  [int]$Port = 8080
)

$ErrorActionPreference = "Stop"
$root = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$resultDir = Join-Path $root "results\jmeter\read-api"
$reportDir = Join-Path $resultDir "html"
New-Item -ItemType Directory -Force -Path $resultDir | Out-Null
Remove-Item -Recurse -Force $reportDir -ErrorAction SilentlyContinue
Remove-Item -Force (Join-Path $resultDir "results.jtl") -ErrorAction SilentlyContinue

docker run --rm `
  -v "${root}:/workspace" `
  justb4/jmeter:5.5 `
  -n -t /workspace/scripts/performance/jmeter/velocitymall-read-api.jmx `
  -l /workspace/results/jmeter/read-api/results.jtl `
  -e -o /workspace/results/jmeter/read-api/html `
  "-Jhost=$HostName" "-Jport=$Port" "-Jthreads=$Threads" `
  "-Jramp=$RampSeconds" "-Jduration=$DurationSeconds"

Write-Host "JTL: $resultDir\results.jtl"
Write-Host "HTML: $reportDir\index.html"
