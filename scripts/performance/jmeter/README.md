# VelocityMall JMeter read API benchmark

This repeatable local benchmark exercises two public read paths through Gateway:

- category tree -> product service
- SKU search -> search service / Elasticsearch

Run from the repository root:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/performance/jmeter/run-read-api.ps1

## 秒杀并发测试

`velocitymall-seckill.jmx` 使用 `results/jmeter/seckill/users.csv` 中的不同用户 ID，
通过同步定时器同时发起一次秒杀。默认直连 8083，以隔离 Gateway 默认的 Sentinel 5 QPS 限流，
测试 Redis Lua、MQ 发送与业务拒绝；如需测试网关限流，将端口改为 8080。

运行前应创建有效秒杀活动、预热 `velocitymall:seckill:{skuId}:stock`，并确保
MySQL、Redis、Nacos、RocketMQ、Product、Order、Seckill 服务均健康。

```powershell
powershell -ExecutionPolicy Bypass -File scripts/performance/jmeter/run-seckill.ps1 `
  -Threads 200 -RampSeconds 1 -SkuId 2128022525645488130
```

结果分类为 `seckill_success`、`business_reject_soldout_or_duplicate` 和
`system_or_auth_failure`。测试后还必须核对 Redis 库存、购买集合及 MySQL 秒杀订单数。

## 秒杀并发阶梯测试

```powershell
$env:LOAD_TEST_USERS = '1800'
$env:LOAD_TEST_USER_PREFIX = 'jm1210_'
$env:LOAD_TEST_OUTPUT = 'jmeter_users_ladder.json'
python scripts/performance/generate_users.py
& ./scripts/performance/jmeter/run-seckill-ladder.ps1 -Concurrency @(100,200,500,1000) -UserPrefix 'jm1210_'
```

阶梯脚本对每档设置50%库存、1秒爬升、同步定时器一次性放量、每线程一次请求；用户在各档之间不重复。
结果目录中每档各有JTL原始数据和JMeter HTML报告，`summary.csv`记录平均值、P95/P99、吞吐量、
HTTP/系统错误率、Redis预扣及90秒内MQ订单落库核验。秒杀成功与“售罄/重复购买”属于正常业务响应，
不计作系统错误。当前活动应是专用于压测的活动；活动库存和对应Redis库存会在各档间被重置。
```

Defaults: 50 concurrent users, 10-second ramp-up, 30-second duration. Override with `-Threads`, `-RampSeconds`, and `-DurationSeconds`. Keep the machine, service topology, database dataset, JVM options, and warm-up procedure unchanged when comparing runs.
