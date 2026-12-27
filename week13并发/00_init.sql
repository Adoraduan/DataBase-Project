/* ============================================================
   week13并发 / 00_init.sql —— 并发控制实验基线准备（第 13 周）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   作用：在 A、B 两个会话开始前，把库存与补货数据复位到确定基线，
        并记录会话编号、版本、隔离级别与 RCSI 设置，便于后续对照。

   实验数据映射（P / Q 为实验用商品别名）：
       P = 拿铁咖啡·中杯/热   →  sku_id=1, store_id=2   （基线库存 10）
       Q = 拿铁咖啡·大杯/冰   →  sku_id=2, store_id=2   （基线库存 8）

   执行方式：在【会话 A】与【会话 B】各打开一个查询窗口，都连到
            同一测试库 CampusCoffee，各自先执行本脚本的对应部分。

   注意：本脚本只读设置/复位数据，不开启未结束事务。执行后请确认
        两个窗口的 @@SPID 不同。
   ============================================================ */

USE CampusCoffee;
GO

/* ---------- 0. 会话与版本信息（每个窗口各执行一次，记录结果） ---------- */
PRINT N'会话 SPID：' + CAST(@@SPID AS NVARCHAR(20));
SELECT @@VERSION AS [SQL Server 版本];
GO

-- 当前会话的隔离级别（默认 READ COMMITTED）与其它设置
DBCC USEROPTIONS;
GO

-- 数据库 READ_COMMITTED_SNAPSHOT（RCSI）是否开启：1=开启，0=关闭
-- 该设置影响「脏读对照」实验中 B 的 READ COMMITTED 是否等待。
SELECT name,
       is_read_committed_snapshot_on AS [RCSI_ON]
FROM sys.databases
WHERE name = N'CampusCoffee';
GO

/* ---------- 1. 复位实验基线数据（在会话 A 执行一次即可） ---------- */
SET XACT_ABORT ON;
GO

-- P / Q 复位到 10 / 8（与 02 基线一致；若此前实验改动过库存，这里强制复位）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;  -- P
UPDATE dbo.inventory SET quantity = 8  WHERE sku_id = 2 AND store_id = 2;  -- Q
GO

-- 清掉第 10—12 周新增表里的历史记录，得到干净基线（补货单/明细/调整/审计）
DELETE FROM dbo.restock_items;
DELETE FROM dbo.restock_orders;
DELETE FROM dbo.inventory_adjustments;
DELETE FROM dbo.inventory_audit;
GO

-- 复位订单 3（第 12 周订单完成事务用）为「待取餐、金额一致、取餐码待核销」
UPDATE dbo.order_items SET discount_rate = 0, discount_amount = 0 WHERE order_id = 3;
UPDATE dbo.orders SET total_amount = 18, discount_amount = 0, status = N'待取餐', completed_at = NULL WHERE order_id = 3;
UPDATE dbo.pickup_codes SET status = N'待取餐', verified_at = NULL, verify_employee_id = NULL WHERE order_id = 3;
GO

/* ---------- 2. 核对基线（应看到 P=10、Q=8，@@TRANCOUNT=0） ---------- */
SELECT sku_id, store_id, quantity,
       CASE WHEN sku_id = 1 AND store_id = 2 THEN N'P' WHEN sku_id = 2 AND store_id = 2 THEN N'Q' ELSE N'' END AS tag
FROM dbo.inventory
WHERE store_id = 2 AND sku_id IN (1, 2)
ORDER BY sku_id;

SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO

PRINT N'[完成] 并发实验基线已就绪：P=10，Q=8，@@TRANCOUNT=0。请确认 A/B 两个窗口 @@SPID 不同后开始实验。';
GO
