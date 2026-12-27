/* ============================================================
   32_stock_race_B.sql —— 第 13 周 实验 5：库存竞争（会话 B）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   场景：P(SKU1) 库存 10，两个会话分别完成一张 P×6 的订单。本文件是会话 B，
        直接调用业务过程 usp_order_complete_txn 完成订单 CC13-P6B。
     B1  在 A1 已扣 6 件（未提交）时调用过程 → 在库存行上等待
     B2  结果核对：B 订单仍「待取餐」、库存 4、审计记录

   执行方式：A 窗口执行完 31_stock_race_A.sql 的 A1 之后执行 B1；
            B1 挂起期间可在观察窗口跑 29_lock_monitor.sql 记录等待。

   预期：A 提交后 B1 返回错误「库存不足：商品规格 1（门店 1）需求 6，当前 4」，
        B 的事务整体回滚——订单/取餐码状态不变，库存仍 4。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_B_spid, SUSER_SNAME() AS login_name;
SELECT order_id, order_no, status, total_amount FROM dbo.orders WHERE order_no = N'CC13-P6B';
GO

/* ---------- 步骤 B1（单独执行；A1 之后）：完成 P×6 订单 ---------- */
DECLARE @order_id INT = (SELECT order_id FROM dbo.orders WHERE order_no = N'CC13-P6B');

BEGIN TRY
    EXEC dbo.usp_order_complete_txn @order_id = @order_id, @operator_employee_id = 2;
    PRINT N'[异常] 期望库存不足被拒绝，但过程执行成功了，请检查 A1 是否已扣减库存。';
END TRY
BEGIN CATCH
    PRINT N'[预期错误·库存不足] ' + ERROR_MESSAGE();
END CATCH

SELECT @@TRANCOUNT AS trancount_B1;   -- 预期 0
GO

/* ---------- 步骤 B2：结果核对 ---------- */
-- 库存：应为 4（A 扣 6 件），不会变成负数
SELECT sku_id, quantity AS final_qty FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;

-- 两张订单：A 单已完成，B 单仍是「待取餐」（未被标为完成）
SELECT order_id, order_no, status, completed_at FROM dbo.orders
WHERE order_no IN (N'CC13-P6A', N'CC13-P6B') ORDER BY order_no;

-- 取餐码：A 单已核销，B 单待取餐
SELECT o.order_no, pc.status AS pickup_status, pc.verified_at
FROM dbo.orders o LEFT JOIN dbo.pickup_codes pc ON pc.order_id = o.order_id
WHERE o.order_no IN (N'CC13-P6A', N'CC13-P6B') ORDER BY o.order_no;

-- 库存审计：只应有一条 P 的扣减（-6），B 的失败不留下库存变化
SELECT audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type, created_at
FROM dbo.inventory_audit WHERE sku_id = 1 AND store_id = 1 ORDER BY audit_id;

-- 操作日志：只应有 A 单的完成记录
SELECT log_id, object_id, [action], detail, created_at
FROM dbo.operation_logs WHERE object_type = N'order' ORDER BY log_id;
GO
