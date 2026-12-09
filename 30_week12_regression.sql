/* ============================================================
   30_week12_regression.sql —— 第 13 周 改进后的第 12 周事务回归
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   背景：第 13 周把两项事务的库存更新统一改成「按 sku_id 升序逐项执行」
        （18 扣减、19 加库存）。本文件在单会话里把第 12 周的关键用例重跑一遍，
        确认改动没有改变业务结果，并核对加锁/更新顺序。

   执行前提：先跑 20_concurrency_init.sql（P=10、Q=8 与测试订单就位）。

   用例：
     R1  订单完成事务正常提交（订单 3：门店 2，SKU2×1）
     R2  重复完成 → 拒绝，不再扣减
     R3  失败回滚 → 库存、订单状态、取餐码全部回滚
     R4  补货入库正常提交（多明细，验证按 sku_id 升序更新）
     R5  重复入库 → 拒绝，库存不再增加
     R6  补货中途失败 → 库存与单据状态回滚
     R7  订单含 P+Q 时扣减顺序为 SKU1 → SKU2（审计记录顺序）
   ============================================================ */

USE CampusCoffee;
GO
SET XACT_ABORT ON;
GO

/* ---------- 0. 准备：复位订单 3，创建本文件专用的补货单 ---------- */
UPDATE dbo.order_items SET discount_rate = 0, discount_amount = 0 WHERE order_id = 3;
UPDATE dbo.orders SET total_amount = 18, discount_amount = 0, status = N'待取餐', completed_at = NULL WHERE order_id = 3;
UPDATE dbo.pickup_codes SET status = N'待取餐', verified_at = NULL, verify_employee_id = NULL WHERE order_id = 3;
DELETE FROM dbo.operation_logs WHERE object_type = N'order' AND object_id = 3;
-- 门店 2 的 SKU2 库存复位到基线 8（R1/R3 会扣减与回滚，重复执行本文件时结果保持一致）
UPDATE dbo.inventory SET quantity = 8 WHERE sku_id = 2 AND store_id = 2;

DELETE FROM dbo.restock_items
WHERE restock_order_id IN (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no LIKE N'RS13-REG%');
DELETE FROM dbo.restock_orders WHERE restock_no LIKE N'RS13-REG%';

DECLARE @ro1 INT, @ro2 INT;

-- R4 用：SKU3×5 + SKU1×2（按 sku_id 升序应为 SKU1 先、SKU3 后）
INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-REG1', 1, 2, N'待入库');
SET @ro1 = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro1, 3, 5), (@ro1, 1, 2);

-- R6 用
INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-REG2', 1, 2, N'待入库');
SET @ro2 = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro2, 3, 5);

SELECT sku_id, quantity AS before_qty FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2, 3) ORDER BY sku_id;
SELECT sku_id, quantity AS before_qty FROM dbo.inventory WHERE store_id = 2 AND sku_id = 2;
GO

/* ---------- R1 订单完成事务：正常提交，SKU2/门店2 8 → 7 ---------- */
EXEC dbo.usp_order_complete_txn @order_id = 3, @operator_employee_id = 2;

SELECT order_id, status, completed_at FROM dbo.orders WHERE order_id = 3;
SELECT order_id, status, verified_at FROM dbo.pickup_codes WHERE order_id = 3;
SELECT sku_id, store_id, quantity AS after_qty FROM dbo.inventory WHERE store_id = 2 AND sku_id = 2;
GO

/* ---------- R2 重复完成：拒绝，库存不再减少 ---------- */
BEGIN TRY
    EXEC dbo.usp_order_complete_txn @order_id = 3, @operator_employee_id = 2;
END TRY
BEGIN CATCH
    PRINT N'[预期错误·重复完成] ' + ERROR_MESSAGE();
END CATCH

SELECT sku_id, store_id, quantity AS still_7 FROM dbo.inventory WHERE store_id = 2 AND sku_id = 2;
GO

/* ---------- R3 失败回滚：扣减后置完成，再模拟失败 ---------- */
UPDATE dbo.orders SET total_amount = 18, status = N'待取餐', completed_at = NULL WHERE order_id = 3;
UPDATE dbo.pickup_codes SET status = N'待取餐', verified_at = NULL, verify_employee_id = NULL WHERE order_id = 3;

BEGIN TRY
    BEGIN TRANSACTION;
        UPDATE dbo.inventory SET quantity = quantity - 1
        WHERE sku_id = 2 AND store_id = 2 AND quantity >= 1;
        UPDATE dbo.orders SET status = N'已完成', completed_at = GETDATE() WHERE order_id = 3;
        UPDATE dbo.pickup_codes SET status = N'已核销', verified_at = GETDATE(), verify_employee_id = 2 WHERE order_id = 3;
        THROW 50999, N'模拟：写操作日志失败', 1;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    PRINT N'[回滚] ' + ERROR_MESSAGE();
END CATCH

SELECT sku_id, quantity AS restored FROM dbo.inventory WHERE store_id = 2 AND sku_id = 2;
SELECT order_id, status FROM dbo.orders WHERE order_id = 3;
SELECT order_id, status FROM dbo.pickup_codes WHERE order_id = 3;
GO

/* ---------- R4 补货入库：多明细，按 sku_id 升序更新 ---------- */
DECLARE @ro1 INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no = N'RS13-REG1');
EXEC dbo.usp_restock_in_txn @restock_order_id = @ro1, @operator_employee_id = 2;

-- 预期：SKU1 10→12、SKU3 40→45
SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 3) ORDER BY sku_id;
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_order_id = @ro1;

-- 审计顺序：本次两张明细的 UPDATE 记录应按 SKU1 → SKU3 出现
SELECT TOP 4 audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type
FROM dbo.inventory_audit
WHERE store_id = 1 AND sku_id IN (1, 3)
ORDER BY audit_id DESC;
GO

/* ---------- R5 重复入库：拒绝，库存不再增加 ---------- */
DECLARE @ro1 INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no = N'RS13-REG1');
BEGIN TRY
    EXEC dbo.usp_restock_in_txn @restock_order_id = @ro1, @operator_employee_id = 2;
END TRY
BEGIN CATCH
    PRINT N'[预期错误·重复入库] ' + ERROR_MESSAGE();
END CATCH

SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 3) ORDER BY sku_id;
GO

/* ---------- R6 补货中途失败：加库存后、改状态前出错 ---------- */
DECLARE @ro2 INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no = N'RS13-REG2');

SELECT sku_id, quantity AS before_rollback FROM dbo.inventory WHERE store_id = 1 AND sku_id = 3;

BEGIN TRY
    BEGIN TRANSACTION;
        UPDATE dbo.inventory SET quantity = quantity + 5 WHERE sku_id = 3 AND store_id = 1;
        THROW 50998, N'模拟：更新补货单状态失败', 1;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    PRINT N'[回滚] ' + ERROR_MESSAGE();
END CATCH

SELECT sku_id, quantity AS after_rollback FROM dbo.inventory WHERE store_id = 1 AND sku_id = 3;
SELECT restock_no, status FROM dbo.restock_orders WHERE restock_order_id = @ro2;
GO

/* ---------- R7 订单含 P+Q：扣减顺序为 SKU1 → SKU2 ---------- */
-- 测试订单 CC13-DL：P(SKU1)×1 + Q(SKU2)×1，库存未预扣
DECLARE @dl INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-DL');

DELETE FROM dbo.inventory_audit WHERE store_id = 1 AND sku_id IN (1, 2);

EXEC dbo.usp_order_complete_txn @order_id = @dl, @operator_employee_id = 2;

SELECT order_id, order_no, status FROM dbo.orders WHERE order_id = @dl;
SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;

-- 预期：audit 顺序为 SKU1(-1) → SKU2(-1)，即按 sku_id 升序扣减
SELECT audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type
FROM dbo.inventory_audit
WHERE store_id = 1 AND sku_id IN (1, 2)
ORDER BY audit_id;
GO

/* ---------- 收尾：事务计数 ---------- */
SELECT @@TRANCOUNT AS trancount;   -- 预期 0
GO
