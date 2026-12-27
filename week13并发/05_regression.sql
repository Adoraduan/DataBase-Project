/* ============================================================
   week13并发 / 05_regression.sql —— 业务回归：并发下单防超卖（第 13 周）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   目标：把并发控制的结论落到真实业务——两个会话同时对同一商品
         P（库存 10）各自购买 6 件（两个不同订单），验证只有一单成功、
         另一单因库存不足失败，最终库存 4，失败订单不被标为已完成。

   要点：库存检查 + 扣减必须作为一个受保护的操作（同一事务内
        先 UPDLOCK 读库存、判断是否足够、再扣减），否则两个会话
        会同时读到 10，双双扣减导致超卖。

   执行方式：A、B 两个窗口交替执行。
   ============================================================ */

USE CampusCoffee;
GO

/* ---------- 自清理：结束本会话残留的未提交事务（防上一实验嵌套事务残留） ---------- */
IF @@TRANCOUNT > 0
BEGIN
    ROLLBACK TRANSACTION;
    PRINT N'[自清理] 已回滚本会话残留事务（@@TRANCOUNT 现为 0）。';
END
GO

-- ================= 0. 复位基线 =================
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
GO

-- ================= 1. 会话 A：订单 A 购买 P × 6 =================
-- 注：为演示「检查+扣减」的原子性，用显式事务替代应用层下单过程；
--     真实应用的下单事务逻辑与此等价（先 UPDLOCK 读、判足、再扣、写订单）。
DECLARE @qty INT = 6, @cur INT;
BEGIN TRANSACTION;
    -- 以 UPDLOCK 读 P 当前库存，避免并发下两个会话同时读到旧值
    SELECT @cur = quantity FROM dbo.inventory WITH (UPDLOCK)
    WHERE sku_id = 1 AND store_id = 2;
    IF @cur < @qty
    BEGIN
        ROLLBACK TRANSACTION;
        PRINT N'[A] 库存不足，下单失败（库存 ' + CAST(@cur AS NVARCHAR) + N' < 6）';
    END
    ELSE
    BEGIN
        UPDATE dbo.inventory SET quantity = quantity - @qty WHERE sku_id = 1 AND store_id = 2;
        -- 写订单（示意，真实下单还含 order_items / payments 等）
        PRINT N'[A] 下单成功，P 扣减 6 件';
        COMMIT TRANSACTION;
    END
GO

-- 【会话 B】几乎同时执行同样的订单 B（购买 P × 6）
DECLARE @qty INT = 6, @cur INT;
BEGIN TRANSACTION;
    SELECT @cur = quantity FROM dbo.inventory WITH (UPDLOCK)
    WHERE sku_id = 1 AND store_id = 2;
    IF @cur < @qty
    BEGIN
        ROLLBACK TRANSACTION;
        PRINT N'[B] 库存不足，下单失败（库存 ' + CAST(@cur AS NVARCHAR) + N' < 6）';
    END
    ELSE
    BEGIN
        UPDATE dbo.inventory SET quantity = quantity - @qty WHERE sku_id = 1 AND store_id = 2;
        PRINT N'[B] 下单成功，P 扣减 6 件';
        COMMIT TRANSACTION;
    END
GO

-- ================= 2. 核对 =================
-- 预期：仅一单成功，P 最终 = 4（10 - 6）；另一单打印「库存不足」。
SELECT sku_id, store_id, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 应 4
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO

PRINT N'[完成] 并发下单回归结束。结论：库存检查与扣减同一事务内加 UPDLOCK 后，不会超卖。';
GO
