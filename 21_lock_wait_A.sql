/* ============================================================
   21_lock_wait_A.sql —— 第 13 周 实验 1：同一库存上的写入等待（会话 A）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   会话 A 扮演「订单完成事务」（18_order_transaction.sql 的过程体）：
     A1  开始事务，扣减 P(SKU1) 的 2 件，暂不提交   ← 停在这里
     A2  提交分支：置订单已完成 + 核销取餐码 + 写日志，然后 COMMIT
     A3  回滚分支（第二轮）：重新扣减 P 的 2 件，暂不提交
     A4  回滚分支：ROLLBACK
   会话 B 的脚本是 22_lock_wait_B.sql。

   执行方式：
     1. 先在 A、B、观察三个窗口各跑一次 20_concurrency_init.sql，记下 @@SPID；
     2. 本文件**按步骤单独执行**（选中该批次再执行），不要整段 F5——
        A1 执行完必须停下，等 B 被阻塞后再决定 A2 或 A4；
     3. 订单事务只针对测试订单 CC13-LW-P2（P×2，30.00）。

   预期（第一轮·提交分支）：B 在「入库增加库存」上等待 → A 提交 → B 继续 → P = 10 - 2 + 5 = 13
   预期（第二轮·回滚分支）：B 在「入库增加库存」上等待 → A 回滚 → B 继续 → P = 10 + 5 = 15
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

-- 会话标识：三个窗口的 session_id 必须互不相同
SELECT @@SPID AS session_A_spid, SUSER_SNAME() AS login_name;
GO

/* ============================================================
   第一轮：提交分支
   ============================================================ */

/* ---------- 步骤 A1（单独执行）：开始订单事务，扣 P 2 件，不提交 ---------- */
BEGIN TRANSACTION;

DECLARE @order_id INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-LW-P2');

UPDATE dbo.inventory
SET quantity = quantity - 2
WHERE sku_id = 1 AND store_id = 1 AND quantity >= 2;

IF @@ROWCOUNT = 0
    THROW 50071, N'库存不足：P 不足 2 件', 1;

-- 本会话能读到 8（未提交）；其他会话此时读到的仍是 10（除脏读实验外）
SELECT sku_id, store_id, quantity AS qty_seen_by_A
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;

SELECT @@TRANCOUNT AS trancount_A1;   -- 预期 1

PRINT N'[A1 完成] P 已从 10 扣到 8，事务未提交。现在到 B 窗口执行 B1，B 应进入等待。';
GO

/* ---------- 步骤 A2（提交分支，等 B 阻塞之后再执行）：完成订单并提交 ---------- */
DECLARE @order_id INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-LW-P2');

-- 写②：置已完成（触发 trg_orders_complete_check 复核明细/金额）
UPDATE dbo.orders SET status = N'已完成', completed_at = GETDATE() WHERE order_id = @order_id;

-- 写③：核销取餐码
UPDATE dbo.pickup_codes
SET status = N'已核销', verify_employee_id = 2, verified_at = GETDATE()
WHERE order_id = @order_id;

-- 写④：操作日志
INSERT INTO dbo.operation_logs (operator_id, [action], object_type, object_id, detail)
SELECT e.user_id, N'完成订单', N'order', @order_id, N'第13周并发实验：写等待·提交分支'
FROM dbo.employees e WHERE e.employee_id = 2;

COMMIT TRANSACTION;

SELECT @@TRANCOUNT AS trancount_after_commit;   -- 预期 0

-- A 侧结果：订单已完成、取餐码已核销；库存通常仍是 8（B 刚被放行、可能还没提交），
-- 以 B 窗口的查询为准，B 提交后为 13
SELECT order_id, order_no, status, completed_at FROM dbo.orders WHERE order_id = @order_id;
SELECT order_id, status, verify_employee_id, verified_at FROM dbo.pickup_codes WHERE order_id = @order_id;
SELECT sku_id, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;

PRINT N'[A2 提交] 锁已释放，B 应立即完成入库；回到 B 窗口查看其输出。';
GO

/* ============================================================
   第二轮：回滚分支（先重跑 20_concurrency_init.sql 复位，再执行 A3 / A4）
   ============================================================ */

/* ---------- 步骤 A3（单独执行）：重新扣 P 2 件，不提交 ---------- */
BEGIN TRANSACTION;

UPDATE dbo.inventory
SET quantity = quantity - 2
WHERE sku_id = 1 AND store_id = 1 AND quantity >= 2;

IF @@ROWCOUNT = 0
    THROW 50071, N'库存不足：P 不足 2 件', 1;

SELECT sku_id, quantity AS qty_seen_by_A FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT @@TRANCOUNT AS trancount_A3;   -- 预期 1

PRINT N'[A3 完成] P=8 未提交。到 B 窗口执行 B2，B 应再次进入等待。';
GO

/* ---------- 步骤 A4（回滚分支，等 B 阻塞之后再执行）：回滚整个订单事务 ---------- */
ROLLBACK TRANSACTION;

SELECT @@TRANCOUNT AS trancount_after_rollback;   -- 预期 0

-- A 侧结果：P 回到 10；测试订单仍是「待取餐」（订单状态与扣减一起回滚）
SELECT sku_id, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT order_id, order_no, status, completed_at FROM dbo.orders WHERE order_no = N'CC13-LW-P2';

PRINT N'[A4 回滚] 锁已释放，B 应立即完成入库；P 最终应为 15。';
GO
