/* ============================================================
   22_restock_from_prediction.sql —— 第 17 周 预测驱动的补货闭环
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   作用：用第 16 周的「最新有效预测」替换第 12 周的人工模拟补货量，完成
         「预测 → 建议 → 补货 → 库存变化 → 反馈」闭环，并可追溯。

   结构：
     ① restock_orders 增加 prediction_run_id 列（关联预测运行，幂等 ALTER）
     ② 新表 restock_feedback（预测运行/商品/建议量/实际量/库存变化/状态/时间）
     ③ 存储过程 usp_restock_from_prediction（选最新有效预测→建补货单→加库存→写反馈）

   业务口径：
     - 「最新有效预测」= status='成功' 且 predict_date 未过期（>= 今天）的最新 run_id；
       不使用运行失败、预测日期过期或数据不完整的结果。
     - 从 prediction_result 读取商品预测销量与建议补货量（不再人工填模拟值），
       保留 prediction_run_id 以便追溯。
     - 事务成功提交；发生错误整体回滚；失败反馈在回滚后的独立操作写入（可持久化）。

   执行前提：已执行 01 → 12 → 02 → 20_sales_dataset.sql → 21_prediction_schema.sql
             （并已运行 week16/train_predict.py 产生 prediction_run/prediction_result，
               或用本文件末尾的「演示种子数据」）
   ============================================================ */

USE CampusCoffee;
GO
SET XACT_ABORT ON;
GO

/* ---------- 1. restock_orders 增加 prediction_run_id（幂等） ---------- */
IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.restock_orders') AND name = N'prediction_run_id')
    ALTER TABLE dbo.restock_orders ADD prediction_run_id INT NULL;
GO

/* ---------- 2. 补货反馈表 ---------- */
IF OBJECT_ID(N'dbo.restock_feedback', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.restock_feedback (
        feedback_id         INT IDENTITY(1,1) NOT NULL,
        prediction_run_id   INT              NOT NULL,
        product_id          INT              NOT NULL,
        suggested_quantity  INT              NOT NULL,   -- 建议补货量
        actual_quantity     INT              NOT NULL,   -- 实际补货量
        stock_before        INT              NULL,       -- 补货前库存
        stock_after         INT              NULL,       -- 补货后库存
        status              NVARCHAR(20)     NOT NULL,   -- 成功 / 失败
        message             NVARCHAR(500)    NULL,       -- 差异原因 / 错误信息
        created_at          DATETIME         NOT NULL CONSTRAINT DF_restock_feedback_created_at DEFAULT GETDATE(),

        CONSTRAINT PK_restock_feedback PRIMARY KEY (feedback_id),
        CONSTRAINT FK_restock_feedback_run      FOREIGN KEY (prediction_run_id) REFERENCES dbo.prediction_run(run_id),
        CONSTRAINT FK_restock_feedback_products FOREIGN KEY (product_id)        REFERENCES dbo.products(product_id),
        CONSTRAINT CK_restock_feedback_status   CHECK (status IN (N'成功', N'失败'))
    );
END
GO

/* ---------- 3. 预测驱动补货事务 ---------- */
GO
CREATE OR ALTER PROCEDURE dbo.usp_restock_from_prediction
    @prediction_run_id   INT = NULL,   -- NULL 时自动选「最新有效」预测
    @store_id            INT,
    @operator_employee_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- ① 确定最新有效预测：成功、预测日期未过期、最新
    IF @prediction_run_id IS NULL
        SELECT TOP (1) @prediction_run_id = run_id
        FROM dbo.prediction_run
        WHERE status = N'成功' AND predict_date >= CAST(GETDATE() AS DATE)
        ORDER BY run_id DESC;

    IF @prediction_run_id IS NULL
        THROW 50100, N'没有可用的有效预测运行（需 status=成功 且 predict_date 未过期）', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.prediction_run WHERE run_id = @prediction_run_id AND status = N'成功')
        THROW 50101, N'预测运行不存在或状态不是成功', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.stores WHERE store_id = @store_id)
        THROW 50102, N'门店不存在', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.employees WHERE employee_id = @operator_employee_id)
        THROW 50103, N'操作员工不存在', 1;
    IF EXISTS (SELECT 1 FROM dbo.restock_orders WHERE prediction_run_id = @prediction_run_id AND status = N'已入库')
        THROW 50104, N'该预测运行已执行过补货入库，不能重复', 1;

    -- ② 读取建议补货量 > 0 的商品（映射到该商品主 SKU = MIN(sku_id)，口径与第 15/16 周一致）
    SELECT pr.product_id,
           pr.suggested_restock_quantity AS suggested,
           ps.sku_id,
           ISNULL(i.quantity, 0)         AS stock_before
    INTO #plan
    FROM dbo.prediction_result pr
    JOIN (SELECT product_id, MIN(sku_id) AS sku_id FROM dbo.skus GROUP BY product_id) ps
         ON ps.product_id = pr.product_id
    LEFT JOIN dbo.inventory i ON i.sku_id = ps.sku_id AND i.store_id = @store_id
    WHERE pr.run_id = @prediction_run_id
      AND pr.suggested_restock_quantity > 0;

    IF NOT EXISTS (SELECT 1 FROM #plan)
        THROW 50105, N'该预测运行没有需要补货的商品（建议量均为 0）', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- ③ 建补货单（表头）
        DECLARE @ro_id INT;
        INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status, prediction_run_id)
        VALUES (N'P' + CAST(@prediction_run_id AS varchar(20)) + N'-' + CAST(@store_id AS varchar(10)),
                @store_id, @operator_employee_id, N'待入库', @prediction_run_id);
        SET @ro_id = SCOPE_IDENTITY();

        -- ④ 补货明细
        INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity)
        SELECT @ro_id, sku_id, suggested FROM #plan;

        -- ⑤ 更新库存（已有行加量；缺行则插入新行）
        UPDATE i SET i.quantity = i.quantity + p.suggested
        FROM dbo.inventory i
        JOIN #plan p ON i.sku_id = p.sku_id AND i.store_id = @store_id;

        INSERT INTO dbo.inventory (sku_id, store_id, quantity)
        SELECT p.sku_id, @store_id, p.suggested
        FROM #plan p
        WHERE NOT EXISTS (SELECT 1 FROM dbo.inventory i WHERE i.sku_id = p.sku_id AND i.store_id = @store_id);

        -- ⑥ 写补货反馈（建议量/实际量/库存变化/状态）
        INSERT INTO dbo.restock_feedback
            (prediction_run_id, product_id, suggested_quantity, actual_quantity,
             stock_before, stock_after, status, message)
        SELECT @prediction_run_id, p.product_id, p.suggested, p.suggested,
               p.stock_before, p.stock_before + p.suggested,
               N'成功', N'全额执行建议补货量'
        FROM #plan p;

        -- ⑦ 补货单置为已入库
        UPDATE dbo.restock_orders SET status = N'已入库', in_stock_at = GETDATE()
        WHERE restock_order_id = @ro_id;

        COMMIT TRANSACTION;
        PRINT N'[提交] 预测驱动补货完成：prediction_run=' + CAST(@prediction_run_id AS varchar(20))
              + N'，补货单 ' + CAST(@ro_id AS varchar(20));
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        -- 回滚后，在独立操作里记录失败反馈（不随事务回滚，可持久化）
        DECLARE @msg NVARCHAR(500) = ERROR_MESSAGE();
        INSERT INTO dbo.restock_feedback
            (prediction_run_id, product_id, suggested_quantity, actual_quantity,
             stock_before, stock_after, status, message)
        SELECT @prediction_run_id, product_id, suggested_restock_quantity, 0,
               NULL, NULL, N'失败', @msg
        FROM dbo.prediction_result
        WHERE run_id = @prediction_run_id AND suggested_restock_quantity > 0;
        THROW;
    END CATCH
END
GO

/* ============================================================
   演示与测试
   ============================================================ */

/* ---------- 演示种子数据（可选）：无 Python 时也能演示闭环 ----------
   与 week16 在基线库存下的一次真实运行一致（建议量 43/42/35）。
   若已运行 train_predict.py，可跳过本段。 */
IF NOT EXISTS (SELECT 1 FROM dbo.prediction_run)
BEGIN
    INSERT INTO dbo.prediction_run
        (predict_date, train_start_date, train_end_date, model_name, status, note)
    VALUES (N'2026-12-27', N'2026-09-28', N'2026-12-12', N'LinearRegression(OLS)', N'成功', N'演示种子数据');

    DECLARE @demo_run INT = SCOPE_IDENTITY();
    INSERT INTO dbo.prediction_result
        (run_id, product_id, predicted_quantity, predicted_quantity_rounded, current_stock, safety_stock, suggested_restock_quantity)
    VALUES
        (@demo_run, 1, 40.92, 41, 98, 100, 43),
        (@demo_run, 2, 27.17, 28, 55,  69, 42),
        (@demo_run, 3, 17.66, 18, 20,  37, 35);
    PRINT N'[演示] 已插入预测种子数据（run_id=' + CAST(@demo_run AS varchar(20)) + N'）。';
END
GO

-- 复位演示用补货单（幂等）
DELETE FROM dbo.restock_feedback;
DELETE FROM dbo.restock_items;
DELETE FROM dbo.restock_orders WHERE restock_no LIKE N'P%';
GO

-- 补货前库存（商品主 SKU：sku1/sku3/sku4 在门店 1）
SELECT sku_id, store_id, quantity AS before_qty
FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 3, 4);
GO

-- T1 正常：按最新有效预测补货（门店 1，员工 2）
DECLARE @run INT = (SELECT MAX(run_id) FROM dbo.prediction_run WHERE status = N'成功');
EXEC dbo.usp_restock_from_prediction @prediction_run_id = @run, @store_id = 1, @operator_employee_id = 2;

SELECT restock_order_id, restock_no, store_id, status, prediction_run_id, in_stock_at
FROM dbo.restock_orders WHERE prediction_run_id = @run;
SELECT * FROM dbo.restock_items WHERE restock_order_id =
    (SELECT restock_order_id FROM dbo.restock_orders WHERE prediction_run_id = @run);
-- 补货后库存（sku1 50→93、sku3 40→82、sku4 20→55）
SELECT sku_id, store_id, quantity AS after_qty
FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 3, 4);
-- 反馈记录：预测运行/商品/建议量/实际量/库存变化/状态
SELECT * FROM dbo.restock_feedback ORDER BY feedback_id;
GO

-- T2 重复补货（同一预测运行应被拒绝）
DECLARE @run INT = (SELECT MAX(run_id) FROM dbo.prediction_run WHERE status = N'成功');
BEGIN TRY
    EXEC dbo.usp_restock_from_prediction @prediction_run_id = @run, @store_id = 1, @operator_employee_id = 2;
END TRY
BEGIN CATCH
    PRINT N'[预期错误·重复补货] ' + ERROR_MESSAGE();
END CATCH
GO

-- T3 无有效预测（不存在/失败的 run_id 应被拒绝）
BEGIN TRY
    EXEC dbo.usp_restock_from_prediction @prediction_run_id = 99999, @store_id = 1, @operator_employee_id = 2;
END TRY
BEGIN CATCH
    PRINT N'[预期错误·无效预测] ' + ERROR_MESSAGE();
END CATCH
GO

-- T4 回滚验证：加库存后、提交前出错 → 库存与单据整体回滚（手动演示，同第 12 周 T3）
DECLARE @before_sku1 INT = (SELECT quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1);
BEGIN TRY
    BEGIN TRANSACTION;
        UPDATE dbo.inventory SET quantity = quantity + 100 WHERE sku_id = 1 AND store_id = 1;  -- 已写部分数据
        THROW 50997, N'模拟：更新补货单状态失败', 1;                                          -- 提交前出错
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    PRINT N'[回滚] ' + ERROR_MESSAGE();
END CATCH
-- 验证：sku1 库存回到补货前（50 已被 T1 补到 93，此处再 +100 后回滚，仍为 93）
SELECT sku_id, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO

PRINT N'[完成] 第 17 周预测驱动补货闭环已就绪并完成演示。';
GO
