/* ============================================================
   21_prediction_schema.sql —— 第 16 周 预测结果表（v3.0）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   作用：为第 16 周「简单线性回归预测」建立落库结构：
     - prediction_run    每次预测任务的运行情况（时间/预测日期/数据范围/模型/状态）
     - prediction_result 每商品的预测销量、取整销量、当前库存、安全库存、建议补货量

   设计说明：
     - prediction_run 是「每次预测任务运行情况」的表，再次运行时新增一行，
       不覆盖旧记录（运行与数据版本可追溯）。
     - prediction_result 通过 run_id 关联某次运行，预测、建议可回溯到 run。

   幂等：本脚本可重复执行（IF NOT EXISTS 建表）。

   执行前提：已执行 01 → 12_week10_12_schema.sql → 02 → 20_sales_dataset.sql
   ============================================================ */

USE CampusCoffee;
GO
SET XACT_ABORT ON;
GO

/* ---------- 1. prediction_run 预测运行记录 ---------- */
IF OBJECT_ID(N'dbo.prediction_run', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.prediction_run (
        run_id          INT IDENTITY(1,1) NOT NULL,
        run_time        DATETIME         NOT NULL CONSTRAINT DF_prediction_run_time DEFAULT GETDATE(),
        predict_date    DATE             NOT NULL,          -- 预测的「次日」日期
        train_start_date DATE            NOT NULL,          -- 训练数据范围（起）
        train_end_date   DATE            NOT NULL,          -- 训练数据范围（止）
        model_name      NVARCHAR(50)     NOT NULL,          -- 如 LinearRegression(OLS)
        status          NVARCHAR(20)     NOT NULL CONSTRAINT DF_prediction_run_status DEFAULT N'成功',
        error_message   NVARCHAR(500)    NULL,
        note            NVARCHAR(500)    NULL,

        CONSTRAINT PK_prediction_run PRIMARY KEY (run_id),
        CONSTRAINT CK_prediction_run_status CHECK (status IN (N'成功', N'失败'))
    );
END
GO

/* ---------- 2. prediction_result 每商品预测结果与补货建议 ---------- */
IF OBJECT_ID(N'dbo.prediction_result', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.prediction_result (
        result_id                   INT IDENTITY(1,1) NOT NULL,
        run_id                      INT              NOT NULL,
        product_id                  INT              NOT NULL,
        predicted_quantity          DECIMAL(10,2)    NOT NULL,   -- 原始预测（可为小数）
        predicted_quantity_rounded  INT              NOT NULL,   -- 向上取整（用于补货）
        current_stock               INT              NOT NULL,   -- 当前库存（商品级）
        safety_stock                INT              NOT NULL,   -- 安全库存
        suggested_restock_quantity  INT              NOT NULL,   -- 建议补货量（≥0）
        created_at                  DATETIME         NOT NULL CONSTRAINT DF_prediction_result_created_at DEFAULT GETDATE(),

        CONSTRAINT PK_prediction_result PRIMARY KEY (result_id),
        CONSTRAINT FK_prediction_result_run      FOREIGN KEY (run_id)     REFERENCES dbo.prediction_run(run_id),
        CONSTRAINT FK_prediction_result_products FOREIGN KEY (product_id) REFERENCES dbo.products(product_id),
        CONSTRAINT CK_prediction_result_rounded  CHECK (predicted_quantity_rounded >= 0),
        CONSTRAINT CK_prediction_result_suggest  CHECK (suggested_restock_quantity >= 0)
    );
END
GO

PRINT N'[完成] 第 16 周预测结构已就绪（prediction_run / prediction_result）。';
GO
