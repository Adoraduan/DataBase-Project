/* ============================================================
   31_stock_race_A.sql —— 第 13 周 实验 5：库存竞争（会话 A）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   场景：P(SKU1) 库存 10，两个会话分别完成一张 P×6 的订单（CC13-P6A / CC13-P6B）。
        本文件是会话 A，执行与 usp_order_complete_txn 相同的步骤，逐句展开，
        以便在提交前停住，让 B 撞上同一库存行。
     A1  开始事务，扣 P 的 6 件（10 → 4），不提交   ← 停在这里
     A2  置订单已完成 + 核销取餐码 + 写日志，提交

   执行方式：先重跑 20_concurrency_init.sql；A1 执行后到 B 窗口执行 32_stock_race_B.sql。

   预期：A 成功（库存 4、订单 CC13-P6A 已完成）；
        B 的完成事务在库存行上等待，A 提交后因库存只剩 4 不足 6 件被拒绝，
        B 的订单保持「待取餐」（未被标为完成），库存不会变成负数。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_A_spid, SUSER_SNAME() AS login_name;
SELECT order_id, order_no, status, total_amount FROM dbo.orders WHERE order_no = N'CC13-P6A';
SELECT sku_id, quantity AS before_qty FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;   -- 预期 10
GO

/* ---------- 步骤 A1（单独执行）：扣 P 6 件，不提交 ---------- */
BEGIN TRANSACTION;

DECLARE @order_id INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-P6A');

-- 与过程体一致：带 quantity >= 6 的条件，影响 0 行即库存不足
UPDATE dbo.inventory
SET quantity = quantity - 6
WHERE sku_id = 1 AND store_id = 1 AND quantity >= 6;

IF @@ROWCOUNT = 0
    THROW 50071, N'库存不足：P 不足 6 件', 1;

SELECT sku_id, quantity AS qty_seen_by_A FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;   -- 4
SELECT @@TRANCOUNT AS trancount_A1;                                                              -- 1

PRINT N'[A1 完成] P 已扣到 4（未提交）。到 B 窗口执行 32_stock_race_B.sql（完成 P×6 订单）。';
GO

/* ---------- 步骤 A2（B 被阻塞之后执行）：完成订单并提交 ---------- */
DECLARE @order_id INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-P6A');

UPDATE dbo.orders SET status = N'已完成', completed_at = GETDATE() WHERE order_id = @order_id;
UPDATE dbo.pickup_codes SET status = N'已核销', verify_employee_id = 2, verified_at = GETDATE() WHERE order_id = @order_id;
INSERT INTO dbo.operation_logs (operator_id, [action], object_type, object_id, detail)
SELECT e.user_id, N'完成订单', N'order', @order_id, N'第13周并发实验：库存竞争 A 单'
FROM dbo.employees e WHERE e.employee_id = 2;

COMMIT TRANSACTION;

SELECT @@TRANCOUNT AS trancount_after_commit;   -- 预期 0
SELECT order_id, order_no, status, completed_at FROM dbo.orders WHERE order_id = @order_id;

PRINT N'[A2 提交] A 单已完成，库存行释放。B 的完成事务应立即返回「库存不足」并回滚。';
GO
