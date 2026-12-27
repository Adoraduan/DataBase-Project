/* ============================================================
   27_deadlock_A.sql —— 第 13 周 实验 4：死锁与改进（会话 A＝订单事务）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   场景一（反向访问，构造死锁）：
     A1  开始订单事务，先扣 P(SKU1) 1 件，不提交
     B1  会话 B 开始补货事务，先给 Q(SKU2) 加 3 件，不提交
     A2  继续请求 Q（B 持有）→ 等待
     B2  会话 B 继续请求 P（A 持有）→ 形成循环等待 → 一方收到 1205
     A3  存活方提交/回滚收尾
   场景二（改进：两项业务对库存行统一按 sku_id 升序）：
     A4  按 P(1) → Q(2) 顺序扣减并保持事务打开
     B3  会话 B 同样按 P → Q 顺序加库存 → 只出现普通等待，不再循环

   执行方式：按步骤单独执行；场景二开始前重跑 20_concurrency_init.sql。
   死锁发生后：
     - 收到 1205 的窗口：事务已被 SQL Server 回滚，用 SELECT @@TRANCOUNT 确认 0，不再提交；
     - 另一个窗口：等待解除后继续执行它自己的收尾步骤。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_A_spid, SUSER_SNAME() AS login_name;
-- 记录当前死锁检测相关状态（会话优先级相同，谁被选为牺牲者由 SQL Server 判断）
SELECT session_id, deadlock_priority FROM sys.dm_exec_sessions WHERE session_id = @@SPID;
GO

/* ============================================================
   场景一：A 先 P 后 Q，B 先 Q 后 P → 循环等待
   ============================================================ */

/* ---------- 步骤 A1（单独执行）：开始订单事务，先扣 P 1 件 ---------- */
BEGIN TRANSACTION;

UPDATE dbo.inventory SET quantity = quantity - 1
WHERE sku_id = 1 AND store_id = 1 AND quantity >= 1;      -- P 10 → 9（未提交）

IF @@ROWCOUNT = 0 THROW 50071, N'库存不足：P 不足 1 件', 1;

SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;
SELECT @@TRANCOUNT AS trancount_A1;                        -- 预期 1

PRINT N'[A1 完成] A 已持有 P 的锁。到 B 窗口执行 B1（先给 Q 加 3 件），再回来执行 A2。';
GO

/* ---------- 步骤 A2（B1 之后执行）：请求 Q，与 B 形成循环等待 ---------- */
-- 预期：本批次先挂起；B 执行 B2 请求 P 之后形成死锁，
--       约数秒后其中一方收到「事务被选为死锁牺牲者」错误 1205。
UPDATE dbo.inventory SET quantity = quantity - 1
WHERE sku_id = 2 AND store_id = 1 AND quantity >= 1;

SELECT @@TRANCOUNT AS trancount_after_A2;                  -- 存活方为 1；牺牲方为 0

PRINT N'[A2 返回] 若上面 trancount 为 0，说明 A 是死锁牺牲者（事务已回滚）；为 1 则 A 存活，继续 A3。';
GO

/* ---------- 步骤 A3（A2 存活时执行）：订单事务收尾 ---------- */
-- 若 A 是牺牲者，本段不要执行（事务已回滚，跳过并核对状态即可）
DECLARE @order_id INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-DL');

UPDATE dbo.orders SET status = N'已完成', completed_at = GETDATE() WHERE order_id = @order_id;
UPDATE dbo.pickup_codes SET status = N'已核销', verify_employee_id = 2, verified_at = GETDATE() WHERE order_id = @order_id;
INSERT INTO dbo.operation_logs (operator_id, [action], object_type, object_id, detail)
SELECT e.user_id, N'完成订单', N'order', @order_id, N'第13周并发实验：死锁场景一（A 存活）'
FROM dbo.employees e WHERE e.employee_id = 2;

COMMIT TRANSACTION;
SELECT @@TRANCOUNT AS trancount_after_commit;              -- 预期 0
GO

/* ---------- 步骤 A3b（A 是牺牲者时执行）：清理可能残留的事务 ---------- */
-- 1205 已回滚事务，这里只是确认；若 @@TRANCOUNT 仍不为 0 才回滚
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
SELECT @@TRANCOUNT AS trancount_check;                     -- 预期 0
SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;
SELECT order_id, order_no, status FROM dbo.orders WHERE order_no = N'CC13-DL';
GO

/* ============================================================
   场景二：改进（统一按 sku_id 升序）—— 先重跑 20_concurrency_init.sql
   ============================================================ */

/* ---------- 步骤 A4（单独执行）：按 P → Q 顺序扣减，保持事务打开 ---------- */
BEGIN TRANSACTION;

-- 1) 先扣 P(1)，再扣 Q(2)：与补货事务的加锁顺序一致
UPDATE dbo.inventory SET quantity = quantity - 1
WHERE sku_id = 1 AND store_id = 1 AND quantity >= 1;      -- P 10 → 9
IF @@ROWCOUNT = 0 THROW 50071, N'库存不足：P 不足 1 件', 1;

UPDATE dbo.inventory SET quantity = quantity - 1
WHERE sku_id = 2 AND store_id = 1 AND quantity >= 1;      -- Q 8 → 7
IF @@ROWCOUNT = 0 THROW 50071, N'库存不足：Q 不足 1 件', 1;

SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;
SELECT @@TRANCOUNT AS trancount_A4;                        -- 预期 1

PRINT N'[A4 完成] A 已按 P→Q 持锁。到 B 窗口执行 B3；B 会等待而不是死锁。';
GO

/* ---------- 步骤 A5（B4 阻塞之后执行）：提交 ---------- */
DECLARE @order_id INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-DL');

UPDATE dbo.orders SET status = N'已完成', completed_at = GETDATE() WHERE order_id = @order_id;
UPDATE dbo.pickup_codes SET status = N'已核销', verify_employee_id = 2, verified_at = GETDATE() WHERE order_id = @order_id;
INSERT INTO dbo.operation_logs (operator_id, [action], object_type, object_id, detail)
SELECT e.user_id, N'完成订单', N'order', @order_id, N'第13周并发实验：死锁场景二（改进后）'
FROM dbo.employees e WHERE e.employee_id = 2;

COMMIT TRANSACTION;
SELECT @@TRANCOUNT AS trancount_after_commit;              -- 预期 0

-- 改进后的结果核对：订单已完成、库存 P=9、Q=7（B 提交后再各 +2 / +3）
SELECT order_id, order_no, status FROM dbo.orders WHERE order_id = @order_id;
SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;
GO

/* ============================================================
   结果核对（两个场景都做完后）
   ============================================================ */
-- 库存审计：按 audit_id 顺序能看到两个场景各自的加锁/更新顺序
SELECT audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type, created_at
FROM dbo.inventory_audit WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY audit_id;

-- 补货单状态（场景一若 B 是牺牲者，RS13-DL 仍是「待入库」）
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_no = N'RS13-DL';
GO
