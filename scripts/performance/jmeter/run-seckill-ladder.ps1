param(
  [long]$SkuId = 2128022525645488130,
  [int[]]$Concurrency = @(100, 200, 500, 1000),
  [double]$StockRatio = 0.5,
  [string]$UserPrefix = "jm1209_",
  [string]$HostName = "host.docker.internal",
  [int]$Port = 8083
)

$ErrorActionPreference = "Stop"
$root = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$runId = Get-Date -Format "yyyyMMdd-HHmmss"
$resultRoot = Join-Path $root "results\jmeter\seckill-ladder\$runId"
New-Item -ItemType Directory -Force -Path $resultRoot | Out-Null

function Invoke-MySqlScalar([string]$Sql) {
  $raw = docker exec mysql-container-velocity mysql -uroot -proot -D velocity_mall -N -B -e $Sql
  if ($LASTEXITCODE -ne 0) { throw "MySQL query failed: $Sql" }
  return (($raw | Select-Object -Last 1).ToString().Trim())
}

function Invoke-Redis([string[]]$Arguments) {
  $raw = docker exec redis-container-velocity redis-cli @Arguments
  if ($LASTEXITCODE -ne 0) { throw "Redis command failed: $Arguments" }
  return (($raw | Select-Object -Last 1).ToString().Trim())
}

$maxUsers = ($Concurrency | Measure-Object -Sum).Sum
$userRows = docker exec mysql-container-velocity mysql -uroot -proot -D velocity_mall -N -B -e "SELECT username,id FROM ums_user WHERE username LIKE '${UserPrefix}%' ORDER BY CAST(SUBSTRING(username,$($UserPrefix.Length + 1)) AS UNSIGNED) LIMIT $maxUsers"
if ($LASTEXITCODE -ne 0) { throw "Failed to query JMeter user IDs." }
if ($userRows.Count -lt $maxUsers) { throw "Need $maxUsers users with prefix '$UserPrefix'; found $($userRows.Count)." }

$skuRow = docker exec mysql-container-velocity mysql -uroot -proot -D velocity_mall -N -B -e "SELECT spu_id,price FROM pms_sku WHERE id=$SkuId AND is_deleted=0"
if ($LASTEXITCODE -ne 0 -or -not $skuRow) { throw "SKU $SkuId was not found in MySQL." }
$skuColumns = $skuRow -split "`t"
$spuId = $skuColumns[0]
$skuPrice = $skuColumns[1]
$activityId = 900000000000000001
$activityCount = Invoke-MySqlScalar "SELECT COUNT(*) FROM sms_seckill_activity WHERE id=$activityId AND sku_id=$SkuId"
if ([int]$activityCount -eq 0) { throw "Expected the dedicated JMeter activity $activityId for SKU $SkuId." }

$summary = [System.Collections.Generic.List[object]]::new()
$userOffset = 0

foreach ($threads in $Concurrency) {
  if ($threads -gt $userRows.Count) { throw "Not enough unique users for $threads threads." }
  $stock = [Math]::Max(1, [int][Math]::Floor($threads * $StockRatio))
  $tierDir = Join-Path $resultRoot "concurrency-$threads"
  $htmlDir = Join-Path $tierDir "html"
  New-Item -ItemType Directory -Force -Path $tierDir | Out-Null
  $csvPath = Join-Path $tierDir "users.csv"
  $selectedRows = @($userRows | Select-Object -Skip $userOffset -First $threads)
  if ($selectedRows.Count -ne $threads) { throw "Not enough disjoint users for tier $threads; offset=$userOffset." }
  $userOffset += $threads
  $csvLines = foreach ($line in $selectedRows) {
    $columns = $line -split "`t"
    "$($columns[0]),$($columns[1])"
  }
  Set-Content -LiteralPath $csvPath -Value $csvLines -Encoding utf8

  $null = Invoke-MySqlScalar "UPDATE sms_seckill_activity SET seckill_stock=$stock, status=1, start_time=DATE_SUB(NOW(), INTERVAL 1 HOUR), end_time=DATE_ADD(NOW(), INTERVAL 1 DAY), update_time=NOW() WHERE id=$activityId AND sku_id=$SkuId; SELECT ROW_COUNT();"
  $null = Invoke-Redis @("SET", "velocitymall:seckill:{${SkuId}}:stock", "$stock")
  $null = Invoke-Redis @("DEL", "velocitymall:seckill:{${SkuId}}:bought", "velocitymall:seckill:{${SkuId}}:qps", "velocitymall:seckill:{${SkuId}}:latency", "velocitymall:seckill:{${SkuId}}:mq-sent")
  $userNames = ($selectedRows | ForEach-Object { "'$(($_ -split "`t")[0])'" }) -join ","
  $baselineOrders = [int](Invoke-MySqlScalar "SELECT COUNT(*) FROM oms_order o JOIN ums_user u ON u.id=o.user_id WHERE o.order_type=1 AND u.username IN ($userNames)")

  $jtlPath = Join-Path $tierDir "results.jtl"
  $jtlContainerPath = "/workspace/results/jmeter/seckill-ladder/$runId/concurrency-$threads/results.jtl"
  $htmlContainerPath = "/workspace/results/jmeter/seckill-ladder/$runId/concurrency-$threads/html"
  $csvContainerPath = "/workspace/results/jmeter/seckill-ladder/$runId/concurrency-$threads/users.csv"
  $volume = "${root}:/workspace"
  Write-Host "Running tier: users=$threads, stock=$stock, synchronized one-shot burst, ramp=1s"
  docker run --rm -v $volume justb4/jmeter:5.5 `
    -n -t /workspace/scripts/performance/jmeter/velocitymall-seckill.jmx `
    -l $jtlContainerPath -e -o $htmlContainerPath `
    "-Jhost=$HostName" "-Jport=$Port" "-JskuId=$SkuId" "-Jthreads=$threads" "-Jramp=1" "-JusersFile=$csvContainerPath"
  if ($LASTEXITCODE -ne 0) { throw "JMeter failed at concurrency $threads. See $tierDir." }

  $samples = @(Import-Csv -LiteralPath $jtlPath)
  if ($samples.Count -ne $threads) { throw "Expected $threads JMeter samples, got $($samples.Count)." }
  $elapsed = @($samples | ForEach-Object { [double]$_.elapsed } | Sort-Object)
  $timestamps = @($samples | ForEach-Object { [double]$_.timeStamp })
  $windowStart = ($timestamps | Measure-Object -Minimum).Minimum
  $windowEnd = (($samples | ForEach-Object { [double]$_.timeStamp + [double]$_.elapsed }) | Measure-Object -Maximum).Maximum
  $durationSeconds = [Math]::Max(0.001, ($windowEnd - $windowStart) / 1000.0)
  $successes = @($samples | Where-Object { $_.label -eq "seckill_success" -and $_.success -eq "true" }).Count
  $businessRejects = @($samples | Where-Object { $_.label -eq "business_reject_soldout_or_duplicate" -and $_.success -eq "true" }).Count
  $errors = $samples.Count - $successes - $businessRejects
  $redisStock = [int](Invoke-Redis @("GET", "velocitymall:seckill:{${SkuId}}:stock"))
  $redisBought = [int](Invoke-Redis @("SCARD", "velocitymall:seckill:{${SkuId}}:bought"))
  $mqSent = [int](Invoke-Redis @("GET", "velocitymall:seckill:{${SkuId}}:mq-sent"))

  if ($redisStock -ne ($stock - $successes) -or $redisBought -ne $successes -or $mqSent -ne $successes) {
    throw "Redis invariant failed at ${threads}: stock=$redisStock, bought=$redisBought, mqSent=$mqSent, expected stock=$($stock-$successes), successes=$successes."
  }

  $expectedOrders = $baselineOrders + $successes
  $deadline = (Get-Date).AddSeconds(90)
  $actualOrders = $initialOrders
  do {
    Start-Sleep -Seconds 2
    $actualOrders = [int](Invoke-MySqlScalar "SELECT COUNT(*) FROM oms_order o JOIN ums_user u ON u.id=o.user_id WHERE o.order_type=1 AND u.username IN ($userNames)")
  } while ($actualOrders -lt $expectedOrders -and (Get-Date) -lt $deadline)
  $mqOrderMatch = $actualOrders -eq $expectedOrders

  $summary.Add([pscustomobject]@{
    concurrency = $threads
    stock = $stock
    arrival = "synchronized one-shot burst; 1s ramp"
    durationSeconds = [Math]::Round($durationSeconds, 3)
    requests = $samples.Count
    throughputReqPerSec = [Math]::Round($samples.Count / $durationSeconds, 2)
    avgMs = [Math]::Round(($elapsed | Measure-Object -Average).Average, 2)
    p95Ms = $elapsed[[Math]::Min($elapsed.Count - 1, [Math]::Ceiling($elapsed.Count * 0.95) - 1)]
    p99Ms = $elapsed[[Math]::Min($elapsed.Count - 1, [Math]::Ceiling($elapsed.Count * 0.99) - 1)]
    systemErrorCount = $errors
    systemErrorRatePct = [Math]::Round(100.0 * $errors / $samples.Count, 2)
    successfulPredebits = $successes
    soldOutBusinessRejects = $businessRejects
    redisStockAfter = $redisStock
    redisBoughtUsers = $redisBought
    mqSent = $mqSent
    persistedOrders = $actualOrders - $baselineOrders
    mqOrdersMatchedWithin90s = $mqOrderMatch
    pendingOrderCountAfter90s = [Math]::Max(0, $successes - ($actualOrders - $baselineOrders))
  })

  $summary | Export-Csv -LiteralPath (Join-Path $resultRoot "summary.csv") -NoTypeInformation -Encoding utf8
  Write-Host "Tier finished: concurrency=$threads, predebits=$successes, orders persisted=$($actualOrders-$baselineOrders)/$successes within 90s, errors=$errors, throughput=$([Math]::Round($samples.Count/$durationSeconds,2)) req/s"
}

Write-Host "Ladder complete. Summary: $(Join-Path $resultRoot 'summary.csv')"
Write-Host "JMeter HTML reports are in $resultRoot\concurrency-*\html\index.html"
