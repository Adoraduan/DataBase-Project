/* ============================================================
   33_concurrency_cleanup.sql —— 第 13 周 并发实验收尾
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   用途：实验全部做完后清理测试数据、把库存恢复到 02_insert_sample_data.sql 的基线值，
        让数据库回到可继续演示/验收的状态。

   注意：本文件不删基线数据，只处理 CC13 / RS13 开头的测试订单与补货单。
        要完全回到干净基线，直接重跑 02_insert_sample_data.sql 也可以。

   执行前提：各会话事务都已结束（每个窗口 SELECT @@TRANCOUNT 为 0）。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

/* ---------- 1. 删除测试订单、补货单及其从属数据 ---------- */
DELETE FROM dbo.order_items
WHERE order_id IN (SELECT order_id FROM dbo.orders WHERE order_no LIKE N'CC13%');

DELETE FROM dbo.pickup_codes
WHERE order_id IN (SELECT order_id FROM dbo.orders WHERE order_no LIKE N'CC13%');

DELETE FROM dbo.operation_logs
WHERE object_type = N'order'
  AND (detail LIKE N'第13周并发实验%'
       OR object_id IN (SELECT order_id FROM dbo.orders WHERE order_no LIKE N'CC13%'));

DELETE FROM dbo.orders WHERE order_no LIKE N'CC13%';

DELETE FROM dbo.restock_items
WHERE restock_order_id IN (SELECT restock_order_id FROM dbo.restock_orders WHERE restock_no LIKE N'RS13%');

DELETE FROM dbo.restock_orders WHERE restock_no LIKE N'RS13%';
GO

/* ---------- 2. 库存恢复基线（门店 1：P=50、Q=30、SKU3=40） ---------- */
UPDATE dbo.inventory SET quantity = 50 WHERE sku_id = 1 AND store_id = 1;
UPDATE dbo.inventory SET quantity = 30 WHERE sku_id = 2 AND store_id = 1;
UPDATE dbo.inventory SET quantity = 40 WHERE sku_id = 3 AND store_id = 1;
GO

/* ---------- 3. 核对 ---------- */
SELECT sku_id, quantity FROM dbo.inventory WHERE store_id = 1 ORDER BY sku_id;

SELECT COUNT(*) AS leftover_cc13_orders FROM dbo.orders WHERE order_no LIKE N'CC13%';
SELECT COUNT(*) AS leftover_rs13_restock FROM dbo.restock_orders WHERE restock_no LIKE N'RS13%';
SELECT @@TRANCOUNT AS trancount;   -- 预期 0
GO

PRINT N'[完成] 第 13 周实验数据已清理，库存已恢复到基线值。';
GO
