/* ============================================================
   28_deadlock_B.sql —— 第 13 周 实验 4：死锁与改进（会话 B＝补货事务）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   场景一（反向访问，构造死锁）：
     B1  开始补货事务，先给 Q(SKU2) 加 3 件，不提交
     B2  继续给 P(SKU1) 加 2 件（A 持有 P）→ 等待；与 A2 形成循环等待 → 一方收到 1205
     B3  存活方把补货单置「已入库」并提交
   场景二（改进：统一按 sku_id 升序）：
     B4  按 P(1) → Q(2) 顺序加库存 → 只会等待 A，不再死锁

   执行方式：按步骤单独执行；场景二开始前重跑 20_concurrency_init.sql。
   死锁发生后：收到 1205 的窗口不再提交（事务已回滚）；另一窗口继续收尾。
   说明：补货单 RS13-DL 的明细是 Q×3 + P×2，与这里「先 Q 后 P」的顺序对应。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_B_spid, SUSER_SNAME() AS login_name;
GO

/* ============================================================
   场景一：B 先 Q 后 P
   ============================================================ */

/* ---------- 步骤 B1（单独执行）：开始补货事务，先给 Q 加 3 件 ---------- */
BEGIN TRANSACTION;

UPDATE dbo.inventory SET quantity = quantity + 3
WHERE sku_id = 2 AND store_id = 1;                          -- Q 8 → 11（未提交）

SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;
SELECT @@TRANCOUNT AS trancount_B1;                         -- 预期 1

PRINT N'[B1 完成] B 已持有 Q 的锁。回 A 窗口执行 A2（请求 Q），再回来执行 B2。';
GO

/* ---------- 步骤 B2（A2 挂起之后执行）：请求 P，触发死锁 ---------- */
-- 预期：本批次挂起；约数秒后其中一方收到 1205（事务被选为死锁牺牲者）
UPDATE dbo.inventory SET quantity = quantity + 2
WHERE sku_id = 1 AND store_id = 1;                          -- P +2（A 持有 P，未提交）

SELECT @@TRANCOUNT AS trancount_after_B2;                   -- 存活方为 1；牺牲方为 0

PRINT N'[B2 返回] 若 trancount 为 0，说明 B 是牺牲者（事务已回滚）；为 1 则 B 存活，继续 B3。';
GO

/* ---------- 步骤 B3（B2 存活时执行）：补货单置已入库并提交 ---------- */
-- 若 B 是牺牲者，本段不要执行（事务已回滚，跳过并核对状态即可）
UPDATE dbo.restock_orders
SET status = N'已入库', in_stock_at = GETDATE()
WHERE restock_no = N'RS13-DL';

COMMIT TRANSACTION;
SELECT @@TRANCOUNT AS trancount_after_commit;               -- 预期 0
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_no = N'RS13-DL';
GO

/* ---------- 步骤 B3b（B 是牺牲者时执行）：确认事务已回滚 ---------- */
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
SELECT @@TRANCOUNT AS trancount_check;                      -- 预期 0
SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;
SELECT restock_no, status FROM dbo.restock_orders WHERE restock_no = N'RS13-DL';
GO

/* ============================================================
   场景二：改进（统一按 sku_id 升序）—— 先重跑 20，A 执行 A4 之后
   ============================================================ */

/* ---------- 步骤 B4（A4 之后执行）：按 P → Q 顺序加库存，只会等待 ---------- */
-- 预期：先挂起等待 A 释放 P；A5 提交后本批次继续，加 Q 3 件并提交
BEGIN TRANSACTION;

UPDATE dbo.inventory SET quantity = quantity + 2
WHERE sku_id = 1 AND store_id = 1;                          -- P +2：等待 A

UPDATE dbo.inventory SET quantity = quantity + 3
WHERE sku_id = 2 AND store_id = 1;                          -- Q +3

UPDATE dbo.restock_orders
SET status = N'已入库', in_stock_at = GETDATE()
WHERE restock_no = N'RS13-DL';

COMMIT TRANSACTION;

SELECT @@TRANCOUNT AS trancount_after_commit;               -- 预期 0
SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_no = N'RS13-DL';
PRINT N'[B4 完成] 改进后只有普通等待，没有 1205。';
GO

/* ============================================================
   结果核对
   ============================================================ */
SELECT audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type, created_at
FROM dbo.inventory_audit WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY audit_id;
GO
