# IdeasTracker 同步与加密协议 v1

可执行规范：`server/tests/refclient.py`（Python 参考客户端）。Flutter 客户端（`app/lib/core/`）与其逐字节一致，见 `app/test/crypto_test.dart`。

## 1. 密钥体系（端到端加密）

```
password ──Argon2id(salt, m=19456KiB, t=2, p=1, len=32)──► master
master ──HKDF-SHA256(info="ideas-tracker/auth")──► auth_key   → 发送给服务端（服务端再 Argon2 哈希后存储）
master ──HKDF-SHA256(info="ideas-tracker/kek") ──► kek        → 只在本机
DEK   = 随机 32 字节，用于加密所有数据
wrapped_dek = AES-256-GCM(kek, DEK, aad="ideas-tracker/dek")    → 存服务端

recovery_key = 随机 32 字节（注册时或重新生成时以 Base32 显示一次）
  ──HKDF("ideas-tracker/recovery-auth")──► recovery_auth_key  → 服务端存哈希
  ──HKDF("ideas-tracker/recovery-kek") ──► 包装 DEK 的第二份副本
```

- HKDF 的 salt 为空（等价于 32 个零字节）。
- 密文格式：`"v1." + base64(nonce[12] ‖ ciphertext ‖ tag[16])`。
- 字段值：`AES-GCM(DEK, utf8(json(value)), aad = record_id ‖ 0x1F ‖ field)`。AAD 防止服务端把一个字段的密文挪到另一个字段或另一条记录上。
- 附件：原始字节 `nonce ‖ ciphertext ‖ tag`，`aad = "blob:" + blob_id`。
- 修改密码 / 用恢复密钥重置，只需重新包装 DEK，数据本身不用重新加密。
- 服务端能看到的元数据：用户名、记录 ID（随机 UUID）、集合名（`item`、`project`）、字段名、时间戳、密文长度。

## 2. 数据模型

一切都是**记录（record）的字段（field）**。每个字段独立带一个 HLC 时间戳：

```
HLC = "<13 位毫秒>:<5 位计数器>:<16 位十六进制设备 ID>"   # 字符串比较即时间先后
```

冲突规则：**字段级最后写入胜**。HLC 更大的写入胜出，不同字段的并发修改互不干扰、自动合并。

`item` 的字段：`title, body, status, priority, tags, project_id, due_at, remind_at, subtasks, links, attachments, created_at, deleted_at, purged`
`project` 的字段：`name, color, deleted_at`

- 回收站：`deleted_at != null`
- 永久删除：所有字段置空并写入 `purged = true`（墓碑），附件删除

## 3. 版本号与状态哈希

服务端为每个用户维护：
- `version`：单调递增，每次接受一个字段写入就 +1，该字段记录这个版本号；
- `state_hash` = 对所有当前字段的 `SHA-256(record_id ‖ 0x1F ‖ field ‖ 0x1F ‖ hlc)` 取 XOR（与顺序无关，可增量维护）。

客户端按同样的公式维护本地哈希。两端 `(version, hash)` 都相同，即说明数据完全一致。

## 4. 同步流程

```
sync():
  1. 上传排队中的加密附件，执行排队中的附件删除
  2. POST /sync/push { changes: [只含变化的字段] }      # 每批 ≤200 个，同一字段只发最新值
  3. GET  /sync/state → {version, state_hash}
     如果 version == 本地游标、hash == 本地哈希、且没有待上传 → 已是最新，结束
  4. GET  /sync/changes?since=<游标>&limit=500 （分页）
     只返回 version > since 的字段的当前值（天然压缩，中间值不传）
     逐字段做 LWW 合并；本地较旧的待上传项丢弃
  5. 如果没有待上传、但本地哈希 ≠ 服务端哈希 → 从 0 开始全量重拉并核对（自愈）
```

触发时机：应用启动、回到前台、修改后 2 秒防抖、前台每 45 秒轮询一次 `/sync/state`（只是一个很小的请求）。离线时修改照常写入本地队列，联网后自动补传。

服务端对 HLC 比服务器时间超前 1 小时以上的写入以 `clock_skew` 拒绝，防止某台时钟错误的设备永远赢得冲突。

## 5. HTTP API（`/api/v1`）

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/config` | 公开开关：registration_enabled、invite_required、web_enabled |
| POST | `/auth/register` | 注册：invite_code（管理员下发、一次性）、kdf_salt、kdf_params、auth_key、wrapped_dek、recovery_auth_key、wrapped_dek_recovery。注册码错误/已用/过期 → 403 |
| GET | `/auth/prelogin?username=` | 返回 salt 和 KDF 参数（用户不存在时返回确定性的假 salt，防止探测用户名） |
| POST | `/auth/login` | auth_key → access（15 分钟）+ refresh（60 天，轮换）+ wrapped_dek |
| POST | `/auth/refresh` | 刷新令牌轮换；旧令牌被重用时吊销该用户全部令牌 |
| POST | `/auth/logout` | 吊销 refresh token |
| POST | `/auth/change-password` | 旧 auth_key + 新的密钥材料 |
| POST | `/auth/recovery-key` | 重新生成恢复密钥（需登录）：auth_key（证明知道密码）+ 新的 recovery_auth_key、wrapped_dek_recovery；旧恢复密钥立即失效 |
| GET | `/auth/recovery-material` | 获取用恢复密钥包装的 DEK |
| POST | `/auth/recover` | recovery_auth_key + 新的密钥材料 |
| POST | `/auth/delete-account` | 删除账号及全部数据 |
| GET | `/sync/state` | `{version, state_hash}` |
| POST | `/sync/push` | `{changes}` → `{accepted, rejected[], version, state_hash}` |
| GET | `/sync/changes?since=&limit=` | `{changes[], has_more, cursor, version, state_hash}` |
| GET | `/sync/records/{id}/history` | 变更日志（保留 180 天），用于历史版本与回滚 |
| PUT/GET/DELETE | `/blobs/{32 位十六进制}` | 加密附件，单个 ≤50 MB，每用户配额 2 GB |

### 错误

错误响应统一为 `{"detail": "<原因>"}`。被管理员停用的账号在登录、刷新令牌和所有需要登录的接口上返回 `403 account disabled`（登录时只有密码正确才会返回 403，否则仍是 401）。
