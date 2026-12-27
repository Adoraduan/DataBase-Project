/* ============================================================
   20_sales_dataset.sql —— 第 15 周 销量数据集构造
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   作用：
     ① 生成近 90 天（2026-09-28 ~ 2026-12-26）的合成订单/订单明细（含
        工作日/周末/节假日销量差异），存回数据库；
     ② 从订单、订单明细、商品、库存口径聚合出「商品每日销量」数据集
         sales_daily（一商品一天一行，无销售日补 0）；
     ③ 建 sales_calendar 日期特征表（供第 16 周线性回归读取次日特征）；
     ④ 输出质量检查结果。

   口径（与 week15/make_dataset.py、data_description.md 完全一致）：
     - 销量单位 = SUM(order_items.quantity)；计入销量的订单状态 = 已完成/待取餐/制作中/已支付
       （排除 待支付/已取消/退款中/已退款）。
     - 时间窗口：2026-09-28 ~ 2026-12-26，共 90 天（含首尾）。
     - 商品范围：库内 3 个上架商品（拿铁咖啡/美式咖啡/芝士蛋糕）。
     - 训练集 = 前 76 天（09-28 ~ 12-12）；测试集 = 后 14 天（12-13 ~ 12-26）。

   确定性合成公式（整数精确运算，与 make_dataset.py 一致）：
     base[product]：1=30, 2=20, 3=12
     factor(day)  ：国庆节(10-01~10-07)=17/10；否则周末=27/20；否则工作日=1
     h            ：(product_id*31 + day_index*17) % 100，day_index = 距 09-28 的天数
     zero_rule    ：product_id=3 且工作日且 h<20 → 当日销量 0（演示「无销售日补 0」）
     quantity     ：round_half_up(base * factor * (7000+60*h)/10000)
                  = (base*fn*(7000+60*h) + fd*10000/2) / (fd*10000)
                  （(fn,fd) = 工作日(1,1)、周末(27,20)、节假日(17,10)）

   幂等性：先删除本脚本此前生成的合成订单（order_no 前缀 'S'），再重建
           sales_daily / sales_calendar，可反复执行。

   执行前提：已执行 01 → 12_week10_12_schema.sql → 02
   ============================================================ */

USE CampusCoffee;
GO
SET XACT_ABORT ON;
GO

/* ---------- 1. 删除本脚本此前生成的合成订单（幂等） ---------- */
DELETE FROM dbo.order_items
WHERE order_id IN (SELECT order_id FROM dbo.orders WHERE order_no LIKE N'S%');
DELETE FROM dbo.orders WHERE order_no LIKE N'S%';
GO

/* ---------- 2. 建 sales_calendar / sales_daily（幂等重建） ---------- */
IF OBJECT_ID(N'dbo.sales_daily', N'U') IS NOT NULL DROP TABLE dbo.sales_daily;
IF OBJECT_ID(N'dbo.sales_calendar', N'U') IS NOT NULL DROP TABLE dbo.sales_calendar;
GO

CREATE TABLE dbo.sales_calendar (
    sale_date    DATE          NOT NULL CONSTRAINT PK_sales_calendar PRIMARY KEY,
    is_weekend   BIT           NOT NULL,
    is_holiday   BIT           NOT NULL,
    holiday_name NVARCHAR(50)  NULL
);
GO

CREATE TABLE dbo.sales_daily (
    sales_daily_id INT IDENTITY(1,1) NOT NULL,
    product_id     INT              NOT NULL,
    sale_date      DATE             NOT NULL,
    quantity       INT              NOT NULL,
    is_weekend     BIT              NOT NULL,
    is_holiday     BIT              NOT NULL,
    holiday_name   NVARCHAR(50)     NULL,

    CONSTRAINT PK_sales_daily PRIMARY KEY (sales_daily_id),
    CONSTRAINT UQ_sales_daily_product_date UNIQUE (product_id, sale_date),
    CONSTRAINT FK_sales_daily_products FOREIGN KEY (product_id) REFERENCES dbo.products(product_id),
    CONSTRAINT CK_sales_daily_quantity CHECK (quantity >= 0)
);
GO

/* ---------- 3. 生成日历（含数天余量，供第 16 周次日特征使用） ---------- */
;WITH n AS (
    SELECT 0 AS n UNION ALL SELECT n + 1 FROM n WHERE n < 96   -- 0..96
)
INSERT INTO dbo.sales_calendar (sale_date, is_weekend, is_holiday, holiday_name)
SELECT
    d,
    CASE WHEN (DATEDIFF(day, '1899-12-31', d) % 7) IN (0, 6) THEN 1 ELSE 0 END,
    CASE WHEN d BETWEEN '2026-10-01' AND '2026-10-07' THEN 1 ELSE 0 END,
    CASE WHEN d BETWEEN '2026-10-01' AND '2026-10-07' THEN N'国庆节' END
FROM (SELECT DATEADD(day, n, '2026-09-28') AS d FROM n) t
OPTION (MAXRECURSION 200);
GO

/* ---------- 4. 计算 90 天 × 3 商品的每日销量（含 0 的完整组合） ---------- */
;WITH n AS (
    SELECT 0 AS n UNION ALL SELECT n + 1 FROM n WHERE n < 89   -- 0..89
),
cal AS (
    SELECT DATEADD(day, n, '2026-09-28') AS sale_date, n AS day_index FROM n
),
pb AS (
    SELECT * FROM (VALUES (1, 30), (2, 20), (3, 12)) AS v(product_id, base)
)
SELECT
    pb.product_id,
    cal.sale_date,
    CASE
        WHEN pb.product_id = 3
             AND (DATEDIFF(day, '1899-12-31', cal.sale_date) % 7) NOT IN (0, 6)   -- 工作日
             AND NOT (cal.sale_date BETWEEN '2026-10-01' AND '2026-10-07')
             AND ((pb.product_id * 31 + cal.day_index * 17) % 100) < 20
            THEN 0
        ELSE
            ( pb.base * f.fn * (7000 + 60 * ((pb.product_id * 31 + cal.day_index * 17) % 100))
              + f.fd * 10000 / 2 ) / (f.fd * 10000)
    END AS quantity,
    CASE WHEN (DATEDIFF(day, '1899-12-31', cal.sale_date) % 7) IN (0, 6) THEN 1 ELSE 0 END AS is_weekend,
    CASE WHEN cal.sale_date BETWEEN '2026-10-01' AND '2026-10-07' THEN 1 ELSE 0 END AS is_holiday
INTO #daily
FROM cal
CROSS JOIN pb
CROSS APPLY (
    SELECT
        CASE
            WHEN cal.sale_date BETWEEN '2026-10-01' AND '2026-10-07' THEN 17
            WHEN (DATEDIFF(day, '1899-12-31', cal.sale_date) % 7) IN (0, 6) THEN 27
            ELSE 1
        END AS fn,
        CASE
            WHEN cal.sale_date BETWEEN '2026-10-01' AND '2026-10-07' THEN 10
            WHEN (DATEDIFF(day, '1899-12-31', cal.sale_date) % 7) IN (0, 6) THEN 20
            ELSE 1
        END AS fd
) AS f
OPTION (MAXRECURSION 200);
GO

/* ---------- 5. 写入合成订单（销量 > 0 的「商品×天」各一单） ---------- */
INSERT INTO dbo.orders
    (order_no, user_id, store_id, pickup_time, remark, total_amount, status, created_at, paid_at, completed_at)
SELECT
    N'S' + CONVERT(varchar(8), d.sale_date, 112) + N'-' + CAST(d.product_id AS varchar(10)),
    1,                                                              -- 演示顾客 alice
    1,                                                              -- 图书馆店
    NULL,
    N'第15周合成销量数据',
    d.quantity * k.price,                                           -- 无折扣，成交总额 = 数量×单价
    N'已完成',
    DATEADD(hour, 12, CAST(d.sale_date AS datetime)),               -- 下单时间=当日 12:00
    DATEADD(minute, 1, DATEADD(hour, 12, CAST(d.sale_date AS datetime))),
    DATEADD(hour, 2, DATEADD(hour, 12, CAST(d.sale_date AS datetime)))
FROM #daily d
JOIN (SELECT product_id, MIN(sku_id) AS sku_id FROM dbo.skus GROUP BY product_id) ps
     ON ps.product_id = d.product_id
JOIN dbo.skus k ON k.sku_id = ps.sku_id
WHERE d.quantity > 0;
GO

/* ---------- 6. 写入合成订单明细 ---------- */
INSERT INTO dbo.order_items
    (order_id, sku_id, product_name, sku_name, unit_price, quantity, subtotal)
SELECT
    o.order_id,
    ps.sku_id,
    p.product_name,
    k.sku_name,
    k.price,
    d.quantity,
    k.price * d.quantity
FROM #daily d
JOIN dbo.orders o
     ON o.order_no = N'S' + CONVERT(varchar(8), d.sale_date, 112) + N'-' + CAST(d.product_id AS varchar(10))
JOIN (SELECT product_id, MIN(sku_id) AS sku_id FROM dbo.skus GROUP BY product_id) ps
     ON ps.product_id = d.product_id
JOIN dbo.skus k     ON k.sku_id = ps.sku_id
JOIN dbo.products p ON p.product_id = d.product_id
WHERE d.quantity > 0;
GO

/* ---------- 7. 生成商品每日销量数据集 sales_daily（零填充已含在 #daily） ---------- */
INSERT INTO dbo.sales_daily (product_id, sale_date, quantity, is_weekend, is_holiday, holiday_name)
SELECT
    d.product_id,
    d.sale_date,
    d.quantity,
    d.is_weekend,
    d.is_holiday,
    c.holiday_name
FROM #daily d
JOIN dbo.sales_calendar c ON c.sale_date = d.sale_date;
GO

DROP TABLE #daily;
GO

/* ---------- 8. 质量检查结果 ---------- */
PRINT N'=== 商品每日销量数据集质量检查 ===';

-- ① 总行数：3 商品 × 90 天 = 270
SELECT COUNT(*) AS total_rows FROM dbo.sales_daily;                       -- 270
-- ② 零填充：无销售日补 0 的行数（芝士蛋糕工作日约 20%）
SELECT COUNT(*) AS zero_rows FROM dbo.sales_daily WHERE quantity = 0;     -- 12
-- ③ 日期覆盖：每商品应覆盖 90 天
SELECT product_id, COUNT(*) AS days
FROM dbo.sales_daily GROUP BY product_id ORDER BY product_id;             -- 各 90
-- ④ 训练/测试划分：训练集 前 76 天，测试集 后 14 天
SELECT
    SUM(CASE WHEN sale_date <= '2026-12-12' THEN 1 ELSE 0 END) AS train_rows,   -- 228
    SUM(CASE WHEN sale_date >= '2026-12-13' THEN 1 ELSE 0 END) AS test_rows     -- 42
FROM dbo.sales_daily;
-- ⑤ 因素差异：工作日 / 周末 / 节假日 日均销量（应有明显递增）
SELECT
    ROUND(AVG(CASE WHEN is_weekend = 0 AND is_holiday = 0 THEN 1.0*quantity END), 2) AS weekday_avg,
    ROUND(AVG(CASE WHEN is_weekend = 1 AND is_holiday = 0 THEN 1.0*quantity END), 2) AS weekend_avg,
    ROUND(AVG(CASE WHEN is_holiday = 1 THEN 1.0*quantity END), 2) AS holiday_avg
FROM dbo.sales_daily;
GO

PRINT N'[完成] 第 15 周销量数据集已生成：sales_daily(270 行)、sales_calendar、合成订单/明细。';
GO
