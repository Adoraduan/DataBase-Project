/* ============================================================
   week13并发 / 06_cleanup.sql —— 并发控制实验清理（第 13 周）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   作用：每个实验结束后，或在整轮实验完成后，恢复会话状态与数据。

   注意：取消查询 ≠ 事务已回滚。每轮结束都应检查 @@TRANCOUNT，
         清理未结束事务、恢复默认隔离级别，再复位数据。
   ============================================================ */

USE CampusCoffee;
GO

-- 1. 结束当前会话所有未完成事务（若实验中途退出导致残留事务）
IF @@TRANCOUNT > 0
BEGIN
    PRINT N'[清理] 检测到未结束事务，回滚。';
    ROLLBACK TRANSACTION;
END
GO

-- 2. 恢复默认隔离级别
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
GO

-- 3. 复位实验数据到基线（P=10、Q=8，订单 3 回到待取餐）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
UPDATE dbo.inventory SET quantity = 8  WHERE sku_id = 2 AND store_id = 2;   -- Q
UPDATE dbo.order_items SET discount_rate = 0, discount_amount = 0 WHERE order_id = 3;
UPDATE dbo.orders SET total_amount = 18, discount_amount = 0, status = N'待取餐', completed_at = NULL WHERE order_id = 3;
UPDATE dbo.pickup_codes SET status = N'待取餐', verified_at = NULL, verify_employee_id = NULL WHERE order_id = 3;
GO

-- 4. 清掉第 10—12 周新增表数据（补货/调整/审计）
DELETE FROM dbo.restock_items;
DELETE FROM dbo.restock_orders;
DELETE FROM dbo.inventory_adjustments;
DELETE FROM dbo.inventory_audit;
GO

-- 5. 最终核对
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
SELECT sku_id, store_id, quantity,
       CASE WHEN sku_id = 1 AND store_id = 2 THEN N'P' WHEN sku_id = 2 AND store_id = 2 THEN N'Q' ELSE N'' END AS tag
FROM dbo.inventory WHERE store_id = 2 AND sku_id IN (1, 2) ORDER BY sku_id;
GO

PRINT N'[完成] 并发实验已清理：事务清零、隔离级别恢复、数据复位（P=10、Q=8）。';
GO
