# `analysis_area` 响应语义说明

## 概述

`analysis_area` 是 `mcp-stargazing` 中复杂度最高的 MCP 工具。它搜索指定地理区域内的观星候选地点，并支持分页获取结果。本文档明确其分页、缓存和 `resource_id` 的语义约定，作为 agent 集成和测试的基线。

## 数据源不可用

地点查询出现网络故障时返回 `NETWORK_ERROR`，数据不完整时返回 `EXTERNAL_API_ERROR`。调用方应检查结构化业务状态，并在数据源恢复后重试原请求。成功的空结果仍可缓存。需要配套使用能向上传递 GIS 异常的 SPF 版本，已发布的 SPF 0.9.7 仍可能把上游故障转为空列表。

## 请求参数

### 搜索参数（影响计算结果）

| 参数 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `south` | float | — | 南边界纬度 |
| `west` | float | — | 西边界经度 |
| `north` | float | — | 北边界纬度 |
| `east` | float | — | 东边界经度 |
| `max_locations` | int | 30 | 候选地点最大数量（分页前） |
| `min_height_diff` | float | 100.0 | 最小高程差 |
| `road_radius_km` | float | 10.0 | 道路搜索半径 |
| `network_type` | str | `"drive"` | 道路网络类型 |
| `avoid_popular_spots` | bool | `false` | 是否在排序中惩罚启发式热门地点 |
| `prefer_quiet_at_night` | bool | `false` | 是否在排序中偏好夜间更安静的地点 |
| `popularity_radius_km` | float | `3.0` | 热门度偏好的作用半径 |
| `db_config_path` | str | None | 数据库配置路径 |

### 分页参数（不影响计算结果）

| 参数 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `page` | int | 1 | 页码（1-based） |
| `page_size` | int | 10 | 每页结果数 |

## 响应结构

```json
{
  "data": {
    "items": [
      {
        "name": "...",
        "lat": 40.0,
        "lon": 116.0,
        "score": 85.5,
        "bortle_class": 3,
        "...": "..."
      }
    ],
    "total": 25,
    "page": 1,
    "page_size": 10,
    "total_pages": 3,
    "resource_id": "a1b2c3d4..."
  },
  "_meta": {
    "version": "1.0.0",
    "status": "success"
  }
}
```

| 字段 | 类型 | 说明 |
|------|------|------|
| `items` | list | 当前页的地点列表 |
| `total` | int | 本次搜索找到的总地点数 |
| `page` | int | 当前页码（1-based） |
| `page_size` | int | 每页结果数 |
| `total_pages` | int | 总页数 = `ceil(total / page_size)` |
| `resource_id` | str | 非分页搜索参数的稳定标识符 |

## `resource_id` 语义

### 定义

`resource_id` 是**非分页搜索参数**的 MD5 哈希。生成时使用的参数为：

```
south, west, north, east, max_locations, min_height_diff,
road_radius_km, network_type, avoid_popular_spots,
prefer_quiet_at_night, popularity_radius_km, db_config_path
```

**分页参数 `page` 和 `page_size` 不参与 `resource_id` 的计算**。

### 用途

`resource_id` 的作用是让 agent 能够：

1. **跨多次分页请求定位同一结果集**：同一组搜索参数 + 不同 `page` → 相同的 `resource_id`
2. **关联上层工具的输出**：例如 `get_best_stargazing_plan` 的 `query.analysis_resource_id` 引用此值，agent 可以据此回查底层搜索结果

### 稳定性

- 同一组搜索参数在同一进程中产生相同的 `resource_id`
- 相同序列化搜索参数跨进程、跨启动仍产生相同标识；进程内缓存内容不持久化，相同标识不代表重启后仍有结果
- 参数顺序不影响 `resource_id`（内部排序后序列化）

### 边界情况

后台区域任务复用此查询标识，`task_id` 另外标识一次执行；同步 `analysis_area` 的响应
保持兼容。任务保留与结果缓存独立，不能从任务成功状态推断缓存仍有效。缓存每次发布
另有内部 revision，任务取结果校验 `result_revision`；被同查询的后续发布替换也视为原结果
不可再读取。revision 不改变 `resource_id` 或既有 `AnalysisAreaResult` 的字段。
详见 [任务生命周期](task-lifecycle.md)。

- 搜索参数变化（如 `max_locations` 从 30 改为 50）→ 新的 `resource_id` + 新的缓存条目
- 热门度偏好变化（如 `avoid_popular_spots=false → true` 或 `popularity_radius_km=3 → 5`）→ 新的 `resource_id` + 新的缓存条目
- 仅分页参数变化（如 `page=2`）→ 相同 `resource_id`，不触发重新计算

## 分页语义

### 基本规则

- `page` 从 1 开始计数
- `page_size` 最小为 1
- `popularity_radius_km` 必须大于 0
- `page < 1` 或 `page_size < 1` → 返回 `CONFIGURATION_ERROR`
- `popularity_radius_km <= 0` → 返回 `CONFIGURATION_ERROR`
- 请求页超出范围时返回空 `items`，不报错

### 分页与缓存的关系

```
请求 analysis_area(page=1, page_size=10, south=39, west=115, north=41, east=117, ...)
  → resource_id = md5(搜索参数)
  → 缓存未命中 → 执行完整搜索 → 缓存 30 个结果
  → 返回 items[0:10]

请求 analysis_area(page=2, page_size=10, south=39, west=115, north=41, east=117, ...)
  → resource_id = md5(搜索参数)  # 相同
  → 缓存命中 → 直接使用缓存的 30 个结果
  → 返回 items[10:20]
```

## 热门度偏好语义

- 默认情况下，`avoid_popular_spots=false` 且 `prefer_quiet_at_night=false`
  - 仍会返回 popularity 解释字段
  - 但不会改变地点总分或排序
- 当 `avoid_popular_spots=true` 时：
  - 结果排序会对 `static_popularity_risk_score` 施加有限度惩罚
- 当 `prefer_quiet_at_night=true` 时：
  - 结果排序会参考 `night_quiet_likelihood_score` 与 `temporal_popularity_confidence`
- `popularity_radius_km`
  - 在 V1 启发式实现中，它表示热门度偏好的作用半径，并参与 `resource_id` / cache key
  - 它目前不会触发单独的周边 POI 查询；真实的空间采样半径留待后续 provider 化版本

## 缓存语义

### 缓存策略

- 缓存 key = `resource_id`（即搜索参数的 MD5）
- 缓存 value = 完整的地点列表（未分页）
- TTL = 3600 秒（1 小时），使用进程内单调时钟计算自结果发布后的经过时间；系统时间校正不延长或缩短 TTL
- 缓存作用域 = 进程内存（`src/analysis_cache.py:ANALYSIS_CACHE`）

### 缓存失效

- 经过时间达到 TTL（含边界）后，下次读取删除该条目；后续地点请求重新计算
- 命中、翻页和后台任务复用不会续期；重新发布结果会启动新 TTL 并生成新的内部 revision
- 搜索参数变化 → 新的 `resource_id` → 新的缓存条目
- 进程重启 → 缓存清空
- 中央配置：生产缓存观察显式 `STARGAZING_CONFIG` 的路径绑定与文件设备/inode、大小、mtime/ctime 元数据；读取或发布时发现变化会使当前缓存整体失效
- 不主动监听数据库内容、GeoTIFF、下层 GIS 缓存、DB 连接配置或未显式绑定的默认 SPF 配置文件
- 没有定时清扫线程；到期条目在读取时清除，也可能先被容量驱逐

### 配置变化与发布保护

同步计算及后台 worker 在实际计算前捕获缓存的配置代次；发布时在缓存锁内重新观察
配置身份并核对代次。配置改变会清除旧结果，旧代次不能重新发布；不依赖一次 `get`
时的检查。未读过的配置变化也会在发布检查时发现。旧成功任务的结果读取沿用
`TASK_RESULT_EXPIRED`；变化发生在计算中则使用已有 `CONFIGURATION_ERROR`，可稳定后重交。
取消/超时的任务仍先经过注册表终态校验，旧线程不会因配置检查而恢复发布资格。

这些观察只读取文件元数据，不读取或返回配置内容/凭据。观察失败会清除缓存并返回
`CONFIGURATION_ERROR`（`reason=source_identity_unavailable`），不把旧数据默认当成当前结果。
缺失文件的元数据状态仍可识别，实际默认/降级策略继续由公共 SPF loader 负责；不能
把元数据可识别解读为配置有效或地理数据最新。变化会生成新的内部发布身份，而不是
改变查询 `resource_id`。相同路径、未被元数据体现的内容变化仍可能无法检测；这不是
内容哈希或跨进程数据版本协议，也没有文件监听线程。

### 设计约束

- 缓存不跨进程：多个 MCP server 实例各自维护独立缓存
- 无预热机制：首次请求触发完整计算
- 默认最多 128 个条目，容量满时驱逐最近最少使用（LRU）条目；不根据字节数或系统内存压力驱逐
- `resource_id` 是查询标识，不是数据版本或新鲜度证明；内部 revision 保护后台任务读取自己的发布结果。缓存到期或发布被替换时，旧任务返回 `TASK_RESULT_EXPIRED`
- TTL 是计算结果的复用寿命，不是地点或光污染来源的年龄；来源时间未知时仍为未知。各类时间身份见 [数据新鲜度边界](data-freshness.md)

## 验证行为

| 场景 | 响应 |
|------|------|
| `page < 1` | `CONFIGURATION_ERROR`："page must be greater than or equal to 1." |
| `page_size < 1` | `CONFIGURATION_ERROR`："page_size must be greater than or equal to 1." |
| `popularity_radius_km <= 0` | `CONFIGURATION_ERROR`："popularity_radius_km must be greater than 0." |
| 正常请求，无结果 | `items: []`, `total: 0`, `total_pages: 0` |
| 正常请求，有结果 | 标准 success 响应，分页字段完整 |

验证错误使用 `format_error()` 返回结构化 `{error, _meta}` 格式，不抛异常。

## 与其他工具的关联

### `get_best_stargazing_plan`

复合规划工具内部调用 `analyze_area_capability()` 获取候选地点，并将 `resource_id` 写入响应中的 `query.analysis_resource_id`。主入口通过地点 `evidence.resource_id` 暴露同一关联。这使得：

- Agent 可以从规划结果直接定位到底层搜索
- Agent 可以用相同的非分页地点搜索参数翻页复查基础分；规划使用的两个热门度偏好标志固定为 `false`，半径仍为请求值
- 规划请求回显保留用户偏好，但其地点查询关闭 SPF 偏好计权；MCP 在粗排和精排中分别从中性基础分计算一次 `popularity_adjustment`，不叠加两层调整
- 同一地点查询仅改变规划偏好时，复用中性 `resource_id`；半径仍参与缓存键。单独调用 `analysis_area` 时，偏好仍传递给 SPF，启用偏好的查询拥有独立缓存条目
- `resource_id` 标识地点分析结果，不是最终规划结果的缓存键；天气与偏好变化仍可能改变规划排序

### `light_pollution_map`

`light_pollution_map` 与 `analysis_area` 共享同一个下层 bridge（`src/placefinder.py`），但 `light_pollution_map` 不使用 `resource_id` 或分页机制。两者的下层调用路径不同：

- `analysis_area` → `StargazingPlaceFinder.analyze_area()` → 综合分析
- `light_pollution_map` → `get_light_pollution_grid()` → 光污染网格查询

## 测试约束

| 测试文件 | 覆盖 |
|---------|------|
| `tests/test_serialization.py` | 验证 JSON 响应结构、分页字段完整性 |
| `tests/test_mcp_client.py` | 协议层 `tools/call` 验证 |
| `tests/test_integration.py` | 工具注册验证 |
| `tests/test_mcp_tools.py` | 工具级单元测试 |
| `tests/test_placefinder.py` | Bridge 层调用链测试 |
