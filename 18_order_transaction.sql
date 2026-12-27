/* ============================================================
   18_order_transaction.sql —— 订单完成事务（第 13 周修正口径）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   业务口径：
     第 12 周按 v1.0「下单即扣库存」把本事务写成不碰库存。第 13 周并发实验要求
     「订单完成事务内含受保护的库存扣减」，故本事务现在包含扣减：
       校验 → 按 sku_id 升序逐项带条件扣库存 → 置已完成 → 核销取餐码 → 写日志 → 提交。

   适用对象与边界：
     - 库存尚未扣减的订单（本阶段脚本构造的测试订单）走本事务扣减并置完成；
     - Web 应用仍在下单时扣减（app/services/orders.py::create_order），不调用本事务，
       因此**已在 Web 路径扣过库存的订单不能再用本事务完成**，否则会扣两次。

   事务边界：
     一次完成 = 扣库存 → 置已完成 → 核销取餐码 → 写日志，四步要么全部提交、要么全部回滚。
     校验（不存在/已完成/无明细/金额不一致/库存记录缺失）在写数据之前执行。

   排序规则（第 13 周死锁改进）：
     扣减按 sku_id 升序逐项执行；补货入库（19_restock_transaction.sql）用同一顺序，
     两项业务对同一批库存行的加锁顺序一致，反向访问循环不再成立。

   执行前提：已执行 01 → 12_week10_12_schema.sql → 02
   ============================================================ */

USE CampusCoffee;
GO
SET XACT_ABORT ON;
GO

/* ---------- 1. 测试数据准备（幂等复位） ---------- */
-- 复位订单 3 为「待取餐、金额一致、取餐码待核销」（订单 3：门店 2，SKU2×1，18.00）
UPDATE dbo.order_items SET discount_rate = 0, discount_amount = 0 WHERE order_id = 3;
UPDATE dbo.orders SET total_amount = 18, discount_amount = 0, status = N'待取餐', completed_at = NULL WHERE order_id = 3;
UPDATE dbo.pickup_codes SET status = N'待取餐', verified_at = NULL, verify_employee_id = NULL WHERE order_id = 3;
DELETE FROM dbo.operation_logs WHERE object_type = N'order' AND object_id = 3;
-- 库存复位到基线 8（本事务会扣减，重复执行本脚本时结果保持一致）
UPDATE dbo.inventory SET quantity = 8 WHERE sku_id = 2 AND store_id = 2;

-- 初始状态（订单 / 取餐码 / 库存）
SELECT order_id, status, completed_at FROM dbo.orders WHERE order_id = 3;
SELECT pickup_id, order_id, status, verified_at FROM dbo.pickup_codes WHERE order_id = 3;
SELECT sku_id, store_id, quantity AS before_qty FROM dbo.inventory WHERE sku_id = 2 AND store_id = 2;
GO

/* ---------- 2. 订单完成事务（含扣库存） ---------- */
GO
CREATE OR ALTER PROCEDURE dbo.usp_order_complete_txn
    @order_id             INT,
    @operator_employee_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- 校验① 订单存在，并锁住本行（UPDLOCK），避免与本事务后续写冲突
        IF NOT EXISTS (SELECT 1 FROM dbo.orders WHERE order_id = @order_id)
            THROW 50040, N'订单不存在', 1;

        DECLARE @status   NVARCHAR(20),
                @store_id INT;
        SELECT @status = status, @store_id = store_id
        FROM dbo.orders WITH (UPDLOCK)
        WHERE order_id = @order_id;

        -- 校验② 状态（已完成/非待取餐 拒绝）
        IF @status = N'已完成' THROW 50041, N'订单已完成，不能重复完成', 1;
        IF @status <> N'待取餐' THROW 50042, N'只有「待取餐」订单可以完成', 1;

        -- 校验③ 有明细
        IF NOT EXISTS (SELECT 1 FROM dbo.order_items WHERE order_id = @order_id)
            THROW 50043, N'订单没有明细，不能完成', 1;

        -- 校验④ 金额核算
        IF (SELECT total_amount FROM dbo.orders WHERE order_id = @order_id)
           <> (SELECT ISNULL(SUM(actual_amount), 0) FROM dbo.order_items WHERE order_id = @order_id)
            THROW 50044, N'订单金额与明细成交金额不一致', 1;

        -- 校验⑤ 商品规格有效
        IF EXISTS (
            SELECT 1 FROM dbo.order_items oi
            WHERE oi.order_id = @order_id
              AND oi.sku_id IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM dbo.skus k WHERE k.sku_id = oi.sku_id)
        )
            THROW 50045, N'订单含无效商品规格', 1;

        -- 校验⑥ 每个扣减对象在该门店都有库存行（缺行与「库存不足」分开报，便于定位）
        IF EXISTS (
            SELECT 1 FROM dbo.order_items oi
            WHERE oi.order_id = @order_id
              AND oi.sku_id IS NOT NULL
              AND NOT EXISTS (
                  SELECT 1 FROM dbo.inventory i
                  WHERE i.sku_id = oi.sku_id AND i.store_id = @store_id
              )
        )
            THROW 50072, N'订单商品在该门店没有库存记录，不能完成', 1;

        -- 写① 扣库存：先按 sku_id 升序汇总需求量，再逐项带条件扣减
        --    带 quantity >= @qty 条件：并发下库存被先行扣减时本项影响 0 行，直接拒绝
        DECLARE @need TABLE (seq INT NOT NULL, sku_id INT NOT NULL, qty INT NOT NULL);
        INSERT INTO @need (seq, sku_id, qty)
        SELECT ROW_NUMBER() OVER (ORDER BY oi.sku_id), oi.sku_id, SUM(oi.quantity)
        FROM dbo.order_items oi
        WHERE oi.order_id = @order_id AND oi.sku_id IS NOT NULL
        GROUP BY oi.sku_id;

        DECLARE @seq INT = 1,
                @max_seq INT = (SELECT ISNULL(MAX(seq), 0) FROM @need),
                @sku INT, @qty INT, @msg NVARCHAR(200);

        WHILE @seq <= @max_seq
        BEGIN
            SELECT @sku = sku_id, @qty = qty FROM @need WHERE seq = @seq;

            UPDATE dbo.inventory
            SET quantity = quantity - @qty
            WHERE sku_id = @sku AND store_id = @store_id AND quantity >= @qty;

            IF @@ROWCOUNT = 0
            BEGIN
                SET @msg = N'库存不足：商品规格 ' + CAST(@sku AS NVARCHAR(10))
                         + N'（门店 ' + CAST(@store_id AS NVARCHAR(10)) + N'）需求 '
                         + CAST(@qty AS NVARCHAR(10)) + N'，当前 '
                         + CAST(ISNULL((SELECT quantity FROM dbo.inventory
                                        WHERE sku_id = @sku AND store_id = @store_id), 0) AS NVARCHAR(10));
                THROW 50071, @msg, 1;
            END

            SET @seq += 1;
        END

        -- 写② 置为已完成（触发 trg_orders_complete_check 复核明细/金额/规格）
        UPDATE dbo.orders SET status = N'已完成', completed_at = GETDATE()
        WHERE order_id = @order_id;

        -- 写③ 核销取餐码
        UPDATE dbo.pickup_codes
        SET status = N'已核销', verify_employee_id = @operator_employee_id, verified_at = GETDATE()
        WHERE order_id = @order_id;

        -- 写④ 操作日志
        INSERT INTO dbo.operation_logs (operator_id, [action], object_type, object_id, detail)
        SELECT e.user_id, N'完成订单', N'order', @order_id, N'订单完成事务：' + o.order_no
        FROM dbo.orders o
        JOIN dbo.employees e ON e.employee_id = @operator_employee_id
        WHERE o.order_id = @order_id;

        COMMIT TRANSACTION;
        PRINT N'[提交] 订单 ' + CAST(@order_id AS NVARCHAR) + N' 完成事务已提交（库存已按明细扣减）。';
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------- 3. 测试用例 ---------- */

-- T1 正常提交：订单 3 完成，SKU2 门店 2 库存 8 → 7
EXEC dbo.usp_order_complete_txn @order_id = 3, @operator_employee_id = 2;
SELECT order_id, status, completed_at FROM dbo.orders WHERE order_id = 3;
SELECT pickup_id, order_id, status, verified_at FROM dbo.pickup_codes WHERE order_id = 3;
SELECT sku_id, store_id, quantity AS after_qty FROM dbo.inventory WHERE sku_id = 2 AND store_id = 2;
SELECT * FROM dbo.operation_logs WHERE object_type = N'order' AND object_id = 3;
-- 库存审计应出现 1 条 UPDATE：SKU2/门店2 8→7，change=-1
SELECT audit_id, sku_id, store_id, quantity_before, quantity_after, change_quantity, operation_type
FROM dbo.inventory_audit WHERE sku_id = 2 AND store_id = 2 ORDER BY audit_id DESC;
GO

-- T2 重复调用（应拒绝，不重复扣减）
BEGIN TRY
    EXEC dbo.usp_order_complete_txn @order_id = 3, @operator_employee_id = 2;
END TRY
BEGIN CATCH
    PRINT N'[预期错误·重复完成] ' + ERROR_MESSAGE();
END CATCH
GO

-- T3 订单不存在（应拒绝）
BEGIN TRY
    EXEC dbo.usp_order_complete_txn @order_id = 999, @operator_employee_id = 2;
END TRY
BEGIN CATCH
    PRINT N'[预期错误·不存在] ' + ERROR_MESSAGE();
END CATCH
GO

-- T4 无明细（应拒绝）：造一个无明细的待取餐订单
INSERT INTO dbo.orders (order_no, user_id, store_id, total_amount, status)
VALUES (N'TXN-NOITEM', 1, 1, 0.00, N'待取餐');
DECLARE @tmp_order INT = SCOPE_IDENTITY();
BEGIN TRY
    EXEC dbo.usp_order_complete_txn @order_id = @tmp_order, @operator_employee_id = 2;
END TRY
BEGIN CATCH
    PRINT N'[预期错误·无明细] ' + ERROR_MESSAGE();
END CATCH
DELETE FROM dbo.orders WHERE order_id = @tmp_order;
GO

-- T5 回滚验证：扣库存 + 置已完成 + 核销之后、提交之前触发错误
-- 复位订单 3 为「待取餐」，库存保持 T1 之后的 7
UPDATE dbo.orders SET total_amount = 18, status = N'待取餐', completed_at = NULL WHERE order_id = 3;
UPDATE dbo.pickup_codes SET status = N'待取餐', verified_at = NULL, verify_employee_id = NULL WHERE order_id = 3;

SELECT sku_id, quantity AS before_rollback FROM dbo.inventory WHERE sku_id = 2 AND store_id = 2;

BEGIN TRY
    BEGIN TRANSACTION;
        -- 写① 扣库存
        UPDATE dbo.inventory SET quantity = quantity - 1
        WHERE sku_id = 2 AND store_id = 2 AND quantity >= 1;
        -- 写② 置已完成
        UPDATE dbo.orders SET status = N'已完成', completed_at = GETDATE() WHERE order_id = 3;
        -- 写③ 核销取餐码
        UPDATE dbo.pickup_codes SET status = N'已核销', verified_at = GETDATE(), verify_employee_id = 2 WHERE order_id = 3;
        -- 模拟后续步骤失败（如写日志出错）
        THROW 50999, N'模拟：写入操作日志失败', 1;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    PRINT N'[回滚] ' + ERROR_MESSAGE();
END CATCH

-- 验证：库存恢复 7、订单仍「待取餐」、取餐码仍「待取餐」
SELECT sku_id, quantity AS after_rollback FROM dbo.inventory WHERE sku_id = 2 AND store_id = 2;
SELECT order_id, status, completed_at FROM dbo.orders WHERE order_id = 3;
SELECT pickup_id, order_id, status, verified_at FROM dbo.pickup_codes WHERE order_id = 3;
GO
