/* ============================================================
   23_restock_human_review.sql —— 第 17 周 人工审查（补货闭环加一道人工把关）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   作用：在「预测 → 补货」闭环里插入人工审查环节：
         预测只生成「待审核」补货单，不动库存；
         由人工审查后「通过（入库）/ 驳回（不入库）」，并可改量。

   改造点（相对 22_restock_from_prediction.sql 的全自动版本）：
     ① restock_orders 状态扩展：新增 待审核 / 已驳回（原为 待入库/已入库/已取消）
     ② restock_orders 增加审查字段：reviewer_employee_id / reviewed_at / review_note
     ③ restock_items  增加 suggested_quantity：保留预测建议量，
        quantity 作为「人工审查后实际要补的量」（审查时可改 quantity）
     ④ 过程拆分：
        - usp_restock_suggest  预测 → 生成「待审核」补货单（只写单，不碰库存）
        - usp_review_restock   人工审查 → 通过(复用 usp_restock_in_txn 入库)
                                         / 驳回(置已驳回 + 写反馈，库存不动)

   执行前提：已执行 01 → 12 → 02 → 19（含 usp_restock_in_txn）
                     → 20 → 21 → 22（含 restock_feedback 表、prediction_run_id 列）
   ============================================================ */

USE CampusCoffee;
GO
SET XACT_ABORT ON;
GO

/* ---------- 1. restock_orders 状态约束扩展（幂等：直接重建） ---------- */
IF EXISTS (SELECT 1 FROM sys.check_constraints
           WHERE name = N'CK_restock_orders_status'
             AND parent_object_id = OBJECT_ID(N'dbo.restock_orders'))
BEGIN
    ALTER TABLE dbo.restock_orders DROP CONSTRAINT CK_restock_orders_status;
    ALTER TABLE dbo.restock_orders ADD CONSTRAINT CK_restock_orders_status
        CHECK (status IN (N'待审核', N'待入库', N'已入库', N'已驳回', N'已取消'));
END
GO

/* ---------- 2. restock_orders 增加审查字段（幂等） ---------- */
IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.restock_orders') AND name = N'reviewer_employee_id')
    ALTER TABLE dbo.restock_orders ADD reviewer_employee_id INT NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.restock_orders') AND name = N'reviewed_at')
    ALTER TABLE dbo.restock_orders ADD reviewed_at DATETIME NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.restock_orders') AND name = N'review_note')
    ALTER TABLE dbo.restock_orders ADD review_note NVARCHAR(500) NULL;
GO

/* ---------- 3. restock_items 增加建议量列（幂等） ---------- */
IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.restock_items') AND name = N'suggested_quantity')
    ALTER TABLE dbo.restock_items ADD suggested_quantity INT NULL;
GO

/* ---------- 4. 第一步：预测 → 生成「待审核」补货单（不动库存） ---------- */
GO
CREATE OR ALTER PROCEDURE dbo.usp_restock_suggest
    @prediction_run_id     INT = NULL,   -- NULL 时自动选「最新有效」预测
    @store_id              INT,
    @operator_employee_id  INT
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
    -- 同一预测运行已生成过未完结补货单则拒绝（避免重复建议）
    IF EXISTS (SELECT 1 FROM dbo.restock_orders
               WHERE prediction_run_id = @prediction_run_id
                 AND status IN (N'待审核', N'待入库', N'已入库'))
        THROW 50104, N'该预测运行已生成过补货单，不能重复建议', 1;

    -- ② 读取建议补货量 > 0 的商品（主 SKU 口径与 15/16/22 周一致）
    SELECT pr.product_id,
           pr.suggested_restock_quantity AS suggested,
           ps.sku_id
    INTO #plan
    FROM dbo.prediction_result pr
    JOIN (SELECT product_id, MIN(sku_id) AS sku_id FROM dbo.skus GROUP BY product_id) ps
         ON ps.product_id = pr.product_id
    WHERE pr.run_id = @prediction_run_id
      AND pr.suggested_restock_quantity > 0;

    IF NOT EXISTS (SELECT 1 FROM #plan)
        THROW 50105, N'该预测运行没有需要补货的商品（建议量均为 0）', 1;

    -- ③ 只建「待审核」单 + 明细（quantity 先等于建议量，等待人工审查调整）
    DECLARE @ro_id INT;
    INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status, prediction_run_id)
    VALUES (N'P' + CAST(@prediction_run_id AS varchar(20)) + N'-' + CAST(@store_id AS varchar(10)),
            @store_id, @operator_employee_id, N'待审核', @prediction_run_id);
    SET @ro_id = SCOPE_IDENTITY();

    INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity, suggested_quantity)
    SELECT @ro_id, sku_id, suggested, suggested FROM #plan;

    PRINT N'[建议] 已生成待审核补货单 ' + CAST(@ro_id AS varchar(20)) + N'，等待人工审查。';
END
GO

/* ---------- 5. 第二步：人工审查（通过 → 入库 / 驳回 → 不入库） ---------- */
GO
CREATE OR ALTER PROCEDURE dbo.usp_review_restock
    @restock_order_id     INT,
    @reviewer_employee_id INT,
    @decision             NVARCHAR(10),   -- N'通过' / N'驳回'
    @review_note          NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @decision NOT IN (N'通过', N'驳回')
        THROW 50200, N'审查决定只能是「通过」或「驳回」', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.restock_orders WHERE restock_order_id = @restock_order_id)
        THROW 50201, N'补货单不存在', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.employees WHERE employee_id = @reviewer_employee_id)
        THROW 50202, N'审查人不存在', 1;

    DECLARE @status NVARCHAR(20);
    SELECT @status = status FROM dbo.restock_orders WITH (UPDLOCK)
    WHERE restock_order_id = @restock_order_id;
    IF @status <> N'待审核'
        THROW 50203, N'只有「待审核」补货单可以审查', 1;

    -- 记录审查人与意见（两种结果都先记上）
    UPDATE dbo.restock_orders
       SET reviewer_employee_id = @reviewer_employee_id,
           reviewed_at          = GETDATE(),
           review_note          = @review_note
     WHERE restock_order_id = @restock_order_id;

    -- 驳回：只置状态 + 写反馈，库存不动
    IF @decision = N'驳回'
    BEGIN
        UPDATE dbo.restock_orders SET status = N'已驳回'
        WHERE restock_order_id = @restock_order_id;

        DECLARE @run_rej INT =
            (SELECT prediction_run_id FROM dbo.restock_orders WHERE restock_order_id = @restock_order_id);
        IF @run_rej IS NOT NULL
            INSERT INTO dbo.restock_feedback
                (prediction_run_id, product_id, suggested_quantity, actual_quantity,
                 stock_before, stock_after, status, message)
            SELECT @run_rej, p.product_id, ri.quantity, 0,
                   NULL, NULL, N'失败', ISNULL(@review_note, N'人工驳回')
            FROM dbo.restock_items ri
            JOIN dbo.skus     s  ON s.sku_id   = ri.sku_id
            JOIN dbo.products p  ON p.product_id = s.product_id
            WHERE ri.restock_order_id = @restock_order_id;

        PRINT N'[驳回] 补货单 ' + CAST(@restock_order_id AS varchar(20)) + N' 已驳回，库存未变动。';
        RETURN;
    END

    -- 通过：置为「待入库」，交由已有入库事务加库存（复用第 12 周 usp_restock_in_txn）
    UPDATE dbo.restock_orders SET status = N'待入库'
    WHERE restock_order_id = @restock_order_id;

    EXEC dbo.usp_restock_in_txn @restock_order_id = @restock_order_id;

    PRINT N'[通过] 补货单 ' + CAST(@restock_order_id AS varchar(20)) + N' 已通过并入库。';
END
GO

/* ============================================================
   演示与测试
   ============================================================ */

/* ---------- 复位演示数据（幂等） ---------- */
DELETE FROM dbo.restock_feedback;
DELETE FROM dbo.restock_items;
DELETE FROM dbo.restock_orders WHERE restock_no LIKE N'P%';
GO

/* ---------- 演示种子数据（无 Python 时也能演示，同 22 周口径） ---------- */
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
END
GO

DECLARE @run INT = (SELECT MAX(run_id) FROM dbo.prediction_run WHERE status = N'成功');

-- ===== T1 生成建议（待审核，库存不变） =====
EXEC dbo.usp_restock_suggest @prediction_run_id = @run, @store_id = 1, @operator_employee_id = 2;

-- 审查前：单据是「待审核」，库存还没动
SELECT restock_order_id, restock_no, status, prediction_run_id,
       reviewer_employee_id, reviewed_at, review_note
FROM dbo.restock_orders WHERE prediction_run_id = @run;
SELECT ri.restock_item_id, ri.sku_id, ri.suggested_quantity AS [建议量], ri.quantity AS [实际量]
FROM dbo.restock_items ri
WHERE ri.restock_order_id =
    (SELECT restock_order_id FROM dbo.restock_orders WHERE prediction_run_id = @run);
SELECT sku_id, store_id, quantity AS [审查前库存]
FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 3, 4);
GO

-- ===== T2 人工改量后通过（例：SKU1 建议 43 → 人工减为 38） =====
DECLARE @run INT = (SELECT MAX(run_id) FROM dbo.prediction_run WHERE status = N'成功');
DECLARE @ro  INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE prediction_run_id = @run);

UPDATE dbo.restock_items SET quantity = 38
WHERE restock_order_id = @ro AND sku_id = 1;   -- 人工把 SKU1 的补货量下调到 38

EXEC dbo.usp_review_restock @restock_order_id = @ro, @reviewer_employee_id = 3,
                            @decision = N'通过', @review_note = N'SKU1 按销量下调 5 件';

SELECT restock_order_id, status, reviewer_employee_id, reviewed_at, review_note, in_stock_at
FROM dbo.restock_orders WHERE restock_order_id = @ro;
SELECT sku_id, store_id, quantity AS [入库后库存]
FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 3, 4);
GO

-- ===== T3 驳回（库存不动） =====
DELETE FROM dbo.restock_feedback;
DELETE FROM dbo.restock_items;
DELETE FROM dbo.restock_orders WHERE restock_no LIKE N'P%';

DECLARE @run INT = (SELECT MAX(run_id) FROM dbo.prediction_run WHERE status = N'成功');
EXEC dbo.usp_restock_suggest @prediction_run_id = @run, @store_id = 1, @operator_employee_id = 2;

DECLARE @ro INT = (SELECT restock_order_id FROM dbo.restock_orders WHERE prediction_run_id = @run);
EXEC dbo.usp_review_restock @restock_order_id = @ro, @reviewer_employee_id = 3,
                            @decision = N'驳回', @review_note = N'本周促销结束，暂不补货';

SELECT restock_order_id, status, reviewer_employee_id, review_note
FROM dbo.restock_orders WHERE restock_order_id = @ro;
SELECT * FROM dbo.restock_feedback ORDER BY feedback_id;
GO

PRINT N'[完成] 人工审查闭环已就绪并完成演示。';
GO
