/* ============================================================
   20_concurrency_init.sql —— 第 13 周 并发实验初始化（基线 + 测试数据）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   用途：
     把数据库置回并发实验的确定起点——门店 1 的 P(SKU1)=10、Q(SKU2)=8，
     并准备本次实验用的测试订单与补货单。每轮实验之间重跑本文件即可复位。

   先决条件：01 → 12_week10_12_schema.sql → 02 → 14 → 13 → 15 → 16 → 17 → 18 → 19

   测试数据的构造口径：
     - 测试订单状态「待取餐」、明细与金额一致、取餐码待核销，但**库存未预先扣减**，
       用于演示「订单完成事务内含受保护的库存扣减」（18_order_transaction.sql 第 13 周修正口径）。
     - 测试订单与补货单分别以 CC13 / RS13 开头，便于初始化与清理按前缀识别。
     - 本文件会清空 inventory_audit，让每轮实验的审计记录只反映本轮操作。

   执行方式：在 A、B 两个（再加一个观察）查询窗口都先跑一次本文件的 Part 0，
   确认三个窗口的 @@SPID 不同、数据库设置一致，再按各实验脚本的步骤执行。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

/* ============================================================
   Part 0  环境信息（三个会话各确认一次）
   ============================================================ */
SELECT @@SPID                         AS session_id,
       DB_NAME()                      AS db_name,
       SUSER_SNAME()                  AS login_name,
       CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(32)) AS product_version;

SELECT name, compatibility_level, is_read_committed_snapshot_on, snapshot_isolation_state_desc
FROM sys.databases
WHERE name = N'CampusCoffee';

-- 当前会话的隔离级别（DBCC USEROPTIONS 的 isolation level 一行）
DBCC USEROPTIONS;
GO

/* ============================================================
   Part 1  清理上一次的实验数据（幂等）
   ============================================================ */
DELETE FROM dbo.order_items
WHERE order_id IN (SELECT order_id FROM dbo.orders WHERE order_no LIKE N'CC13%');

DELETE FROM dbo.pickup_codes
WHERE order_id IN (SELECT order_id FROM dbo.orders WHERE order_no LIKE N'CC13%');

DELETE FROM dbo.operation_logs
WHERE object_type = N'order'
  AND object_id IN (SELECT order_id FROM dbo.orders WHERE order_no LIKE N'CC13%');

DELETE FROM dbo.orders WHERE order_no LIKE N'CC13%';

DELETE FROM dbo.restock_items
WHERE restock_order_id IN (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no LIKE N'RS13%');

DELETE FROM dbo.restock_orders WHERE restock_no LIKE N'RS13%';

-- 审计表是纯日志：清空后，本轮实验的库存变化记录从零开始
DELETE FROM dbo.inventory_audit;
GO

/* ============================================================
   Part 2  库存基线：P(SKU1)=10、Q(SKU2)=8（门店 1）
   ============================================================ */
IF NOT EXISTS (SELECT 1 FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1)
    INSERT INTO dbo.inventory (sku_id, store_id, quantity) VALUES (1, 1, 10);
ELSE
    UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 1;

IF NOT EXISTS (SELECT 1 FROM dbo.inventory WHERE sku_id = 2 AND store_id = 1)
    INSERT INTO dbo.inventory (sku_id, store_id, quantity) VALUES (2, 1, 8);
ELSE
    UPDATE dbo.inventory SET quantity = 8 WHERE sku_id = 2 AND store_id = 1;
GO

/* ============================================================
   Part 3  测试订单（门店 1，状态待取餐，库存未预扣）
     CC13-LW-P2  P×2        30.00  写等待实验（扣 2 件）
     CC13-DL     P×1 + Q×1  33.00  死锁实验（先 P 后 Q 与先 Q 后 P）
     CC13-P6A    P×6        90.00  库存竞争实验（会话 A）
     CC13-P6B    P×6        90.00  库存竞争实验（会话 B）
   ============================================================ */
DECLARE @o_lw INT, @o_dl INT, @o_a INT, @o_b INT;

INSERT INTO dbo.orders (order_no, user_id, store_id, pickup_time, remark, total_amount, status, created_at, paid_at)
VALUES (N'CC13-LW-P2', 1, 1, NULL, N'第13周·写等待实验 P×2', 30.00, N'待取餐', GETDATE(), GETDATE());
SET @o_lw = SCOPE_IDENTITY();

INSERT INTO dbo.orders (order_no, user_id, store_id, pickup_time, remark, total_amount, status, created_at, paid_at)
VALUES (N'CC13-DL', 1, 1, NULL, N'第13周·死锁实验 P×1+Q×1', 33.00, N'待取餐', GETDATE(), GETDATE());
SET @o_dl = SCOPE_IDENTITY();

INSERT INTO dbo.orders (order_no, user_id, store_id, pickup_time, remark, total_amount, status, created_at, paid_at)
VALUES (N'CC13-P6A', 1, 1, NULL, N'第13周·库存竞争实验 A 单 P×6', 90.00, N'待取餐', GETDATE(), GETDATE());
SET @o_a = SCOPE_IDENTITY();

INSERT INTO dbo.orders (order_no, user_id, store_id, pickup_time, remark, total_amount, status, created_at, paid_at)
VALUES (N'CC13-P6B', 1, 1, NULL, N'第13周·库存竞争实验 B 单 P×6', 90.00, N'待取餐', GETDATE(), GETDATE());
SET @o_b = SCOPE_IDENTITY();

-- 订单明细：名称/单价取当下快照（与 app 下单时一致）
INSERT INTO dbo.order_items (order_id, sku_id, product_name, sku_name, unit_price, quantity, subtotal)
SELECT @o_lw, k.sku_id, p.product_name, k.sku_name, k.price, 2, k.price * 2
FROM dbo.skus k JOIN dbo.products p ON p.product_id = k.product_id
WHERE k.sku_id = 1;

INSERT INTO dbo.order_items (order_id, sku_id, product_name, sku_name, unit_price, quantity, subtotal)
SELECT @o_dl, k.sku_id, p.product_name, k.sku_name, k.price, v.qty, k.price * v.qty
FROM dbo.skus k
JOIN dbo.products p ON p.product_id = k.product_id
JOIN (VALUES (1, 1), (2, 1)) AS v(sku_id, qty) ON v.sku_id = k.sku_id;

INSERT INTO dbo.order_items (order_id, sku_id, product_name, sku_name, unit_price, quantity, subtotal)
SELECT @o_a, k.sku_id, p.product_name, k.sku_name, k.price, 6, k.price * 6
FROM dbo.skus k JOIN dbo.products p ON p.product_id = k.product_id
WHERE k.sku_id = 1;

INSERT INTO dbo.order_items (order_id, sku_id, product_name, sku_name, unit_price, quantity, subtotal)
SELECT @o_b, k.sku_id, p.product_name, k.sku_name, k.price, 6, k.price * 6
FROM dbo.skus k JOIN dbo.products p ON p.product_id = k.product_id
WHERE k.sku_id = 1;

-- 取餐码（一单一码，待核销）
INSERT INTO dbo.pickup_codes (order_id, pickup_code, status) VALUES
(@o_lw, N'CC13A', N'待取餐'),
(@o_dl, N'CC13B', N'待取餐'),
(@o_a,  N'CC13C', N'待取餐'),
(@o_b,  N'CC13D', N'待取餐');
GO

/* ============================================================
   Part 4  补货单（门店 1，状态待入库，操作员工 2 = 店员 bob）
     每个实验各用一张，避免「已入库不能重复入库」跨实验串场；
     重跑本文件会全部重建。
   ============================================================ */
DECLARE @ro INT;

-- RS13-LW1：写等待实验·提交分支（P +5）
INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-LW1', 1, 2, N'待入库');
SET @ro = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro, 1, 5);

-- RS13-LW2：写等待实验·回滚分支（P +5）
INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-LW2', 1, 2, N'待入库');
SET @ro = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro, 1, 5);

-- RS13-DR：脏读对照（P +5）
INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-DR', 1, 2, N'待入库');
SET @ro = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro, 1, 5);

-- RS13-RR1 / RS13-RR2：不可重复读对照（P +5，两轮各一张）
INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-RR1', 1, 2, N'待入库');
SET @ro = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro, 1, 5);

INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-RR2', 1, 2, N'待入库');
SET @ro = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro, 1, 5);

-- RS13-DL：死锁实验（Q×3 + P×2，便于按「先 Q 后 P」或「先 P 后 Q」两种顺序执行）
INSERT INTO dbo.restock_orders (restock_no, store_id, operator_employee_id, status) VALUES (N'RS13-DL', 1, 2, N'待入库');
SET @ro = SCOPE_IDENTITY();
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro, 2, 3);
INSERT INTO dbo.restock_items (restock_order_id, sku_id, quantity) VALUES (@ro, 1, 2);
GO

/* ============================================================
   Part 5  起点核对（预期见每列后注释）
   ============================================================ */
-- P=10、Q=8
SELECT sku_id, store_id, quantity
FROM dbo.inventory WHERE store_id = 1 AND sku_id IN (1, 2) ORDER BY sku_id;

-- 四张测试订单：待取餐，金额 30.00 / 33.00 / 90.00 / 90.00
SELECT o.order_id, o.order_no, o.status, o.total_amount,
       ISNULL(SUM(oi.actual_amount), 0) AS items_amount, COUNT(oi.order_item_id) AS item_rows
FROM dbo.orders o
LEFT JOIN dbo.order_items oi ON oi.order_id = o.order_id
WHERE o.order_no LIKE N'CC13%'
GROUP BY o.order_id, o.order_no, o.status, o.total_amount
ORDER BY o.order_id;

-- 六张待入库补货单及明细
SELECT ro.restock_no, ro.status, ri.sku_id, ri.quantity
FROM dbo.restock_orders ro
JOIN dbo.restock_items ri ON ri.restock_order_id = ro.restock_order_id
WHERE ro.restock_no LIKE N'RS13%'
ORDER BY ro.restock_no, ri.sku_id;

-- 无未结束事务（应为 0）
SELECT @@TRANCOUNT AS trancount;
GO

PRINT N'[完成] 并发实验起点已就绪：P=10、Q=8，4 张测试订单、6 张待入库补货单。';
GO
