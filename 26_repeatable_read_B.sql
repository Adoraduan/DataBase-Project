/* ============================================================
   26_repeatable_read_B.sql —— 第 13 周 实验 3：不可重复读与可重复读（会话 B＝写方）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   会话 B 扮演「补货入库事务」，通过 usp_restock_in_txn 给 P(SKU1) 增加 5 件：
     B1  第一轮：入库 RS13-RR1（A 用 READ COMMITTED，未持锁 → B 立即完成）
     B2  第二轮：入库 RS13-RR2（A 用 REPEATABLE READ，持共享锁 → B 等待到 A 提交）
   会话 A 的脚本是 25_repeatable_read_A.sql。

   执行方式：按步骤单独执行；B2 会显示「正在执行」，等待期间可用 29_lock_monitor.sql 记录锁信息。

   预期：第一轮 B 立即提交，P 10→15；第二轮 B 阻塞，A 提交后才把 P 改为 15。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_B_spid, SUSER_SNAME() AS login_name;
GO

/* ============================================================
   第一轮：READ COMMITTED 下不阻塞
   ============================================================ */

/* ---------- 步骤 B1（A1 之后执行）：入库 +5 ---------- */
DECLARE @ro_id INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no = N'RS13-RR1');

EXEC dbo.usp_restock_in_txn @restock_order_id = @ro_id, @operator_employee_id = 2;

SELECT sku_id, quantity AS qty_after_B FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;   -- 15
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_order_id = @ro_id;
SELECT @@TRANCOUNT AS trancount_B1;   -- 预期 0

PRINT N'[B1 完成] 第一轮未阻塞，P 已改为 15。回 A 窗口执行 A2 观察不可重复读。';
GO

/* ============================================================
   第二轮：REPEATABLE READ 下被阻塞（先重跑 20，A 执行 A3 之后）
   ============================================================ */

/* ---------- 步骤 B2（A3 之后执行）：入库 +5，会被 A 的共享锁挡住 ---------- */
-- 预期：本批次挂起等待；A4（COMMIT）之后才继续，P 10→15
DECLARE @ro_id INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no = N'RS13-RR2');

EXEC dbo.usp_restock_in_txn @restock_order_id = @ro_id, @operator_employee_id = 2;

SELECT sku_id, quantity AS qty_after_B FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;   -- 15
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_order_id = @ro_id;
SELECT @@TRANCOUNT AS trancount_B2;   -- 预期 0
GO

/* ============================================================
   结果核对
   ============================================================ */
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders
WHERE restock_no IN (N'RS13-RR1', N'RS13-RR2') ORDER BY restock_no;

-- 库存审计：两轮 B 各产生 1 条 UPDATE（10→15），A 只读不产生记录
SELECT audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type, created_at
FROM dbo.inventory_audit WHERE sku_id = 1 AND store_id = 1 ORDER BY audit_id;
GO
