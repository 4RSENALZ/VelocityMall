param(
  [int]$Threads = 200,
  [int]$RampSeconds = 1,
  [string]$SkuId = "2128022525645488130",
  [string]$HostName = "host.docker.internal",
  [int]$Port = 8083
)

$ErrorActionPreference = "Stop"
$root = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$resultDir = Join-Path $root "results\jmeter\seckill"
$reportDir = Join-Path $resultDir "html"
New-Item -ItemType Directory -Force -Path $resultDir | Out-Null

if (-not (Test-Path (Join-Path $resultDir "users.csv"))) {
  throw "Missing $resultDir\users.csv. It must contain username,userId and one unique user per thread."
}

Remove-Item -Recurse -Force $reportDir -ErrorAction SilentlyContinue
Remove-Item -Force (Join-Path $resultDir "results.jtl") -ErrorAction SilentlyContinue

docker run --rm `
  -v "${root}:/workspace" `
  justb4/jmeter:5.5 `
  -n -t /workspace/scripts/performance/jmeter/velocitymall-seckill.jmx `
  -l /workspace/results/jmeter/seckill/results.jtl `
  -e -o /workspace/results/jmeter/seckill/html `
  "-Jhost=$HostName" "-Jport=$Port" "-JskuId=$SkuId" `
  "-Jthreads=$Threads" "-Jramp=$RampSeconds"

Write-Host "JTL:  $resultDir\results.jtl"
Write-Host "HTML: $reportDir\index.html"
