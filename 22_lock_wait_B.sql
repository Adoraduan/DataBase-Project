/* ============================================================
   22_lock_wait_B.sql —— 第 13 周 实验 1：同一库存上的写入等待（会话 B）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   会话 B 扮演「补货入库事务」（19_restock_transaction.sql 的过程 usp_restock_in_txn）：
     B1  第一轮：对 P(SKU1) 入库 +5（补货单 RS13-LW1）
     B2  第二轮：对 P(SKU1) 入库 +5（补货单 RS13-LW2，需先重跑 20 复位）
   会话 A 的脚本是 21_lock_wait_A.sql。

   执行方式：
     1. A 窗口执行完 A1（P 已扣 2 件、未提交）之后，再来执行这里；
     2. B1 会长时间显示「正在执行」——它阻塞在过程的「增加库存」一步，属预期等待，
        不要取消、也不要关窗口；等待期间在观察窗口执行 29_lock_monitor.sql 记录锁信息；
     3. A 提交（A2）或回滚（A4）后，B1 自动继续并提交，输出「入库完成」。

   预期：P 最终 13（A 提交）或 15（A 回滚）；补货单 RS13-LW1 / RS13-LW2 均为「已入库」。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_B_spid, SUSER_SNAME() AS login_name;
GO

/* ============================================================
   第一轮：提交分支
   ============================================================ */

/* ---------- 步骤 B1（单独执行；A1 之后才执行）：入库 +5，会被 A 阻塞 ---------- */
-- 预期：本批次挂起等待，直到 A2（COMMIT）或 A4（ROLLBACK）释放库存行
DECLARE @ro_id INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no = N'RS13-LW1');

EXEC dbo.usp_restock_in_txn @restock_order_id = @ro_id, @operator_employee_id = 2;

-- 阻塞解除后才执行到这里：提交分支下 P = 8 + 5 = 13
SELECT sku_id, quantity AS qty_after_B FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT restock_order_id, restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_order_id = @ro_id;
SELECT @@TRANCOUNT AS trancount_B1;   -- 预期 0
GO

/* ============================================================
   第二轮：回滚分支（先重跑 20_concurrency_init.sql，A 执行 A3 之后）
   ============================================================ */

/* ---------- 步骤 B2（单独执行；A3 之后才执行）：入库 +5，会被 A 阻塞 ---------- */
DECLARE @ro_id INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no = N'RS13-LW2');

EXEC dbo.usp_restock_in_txn @restock_order_id = @ro_id, @operator_employee_id = 2;

-- 阻塞解除后才执行到这里：回滚分支下 A 的 -2 已撤销，P = 10 + 5 = 15
SELECT sku_id, quantity AS qty_after_B FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT restock_order_id, restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_order_id = @ro_id;
SELECT @@TRANCOUNT AS trancount_B2;   -- 预期 0
GO

/* ============================================================
   结果核对（两轮都做完后）
   ============================================================ */
-- 订单与补货状态对照：订单 CC13-LW-P2 只有在提交分支才为「已完成」
SELECT o.order_no, o.status, o.completed_at, p.status AS pickup_status
FROM dbo.orders o
LEFT JOIN dbo.pickup_codes p ON p.order_id = o.order_id
WHERE o.order_no = N'CC13-LW-P2';

-- 补货单：两轮各一张，均应为「已入库」
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders
WHERE restock_no IN (N'RS13-LW1', N'RS13-LW2') ORDER BY restock_no;

-- 库存审计：P 的变化记录（A 的扣减与 B 的增加，按 audit_id 顺序）
SELECT audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type, created_at
FROM dbo.inventory_audit
WHERE sku_id = 1 AND store_id = 1
ORDER BY audit_id;
GO
