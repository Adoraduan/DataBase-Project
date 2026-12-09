/* ============================================================
   23_dirty_read_A.sql —— 第 13 周 实验 2：脏读与已提交读（会话 A＝写方）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   会话 A 扮演「补货入库事务」的写入方：把 P(SKU1) 从 10 增加到 15，
   补货单 RS13-DR 置「已入库」，暂不提交，随后回滚。
     A1  第一轮：开始事务，P 10→15，暂不提交   ← 停在这里，让 B 用 READ UNCOMMITTED 读
     A2  第一轮：ROLLBACK（库存恢复 10）
     A3  第二轮（先重跑 20 复位）：再次 P 10→15，暂不提交
     A4  第二轮：ROLLBACK
   会话 B 的脚本是 24_dirty_read_B.sql。

   执行方式：按步骤单独执行，不要整段 F5。每轮之间重跑 20_concurrency_init.sql。

   预期：B 在 READ UNCOMMITTED 下读到 15（脏读，A 回滚后该值从未真正存在）；
        A 回滚后 B 再读为 10。第二轮 B 用 READ COMMITTED：RCSI 开时直接读到已提交的 10，
        RCSI 关时等待 A 结束（可用 READCOMMITTEDLOCK 复现等待）。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_A_spid, SUSER_SNAME() AS login_name;
GO

/* ============================================================
   第一轮：脏读
   ============================================================ */

/* ---------- 步骤 A1（单独执行）：入库 +5，不提交 ---------- */
BEGIN TRANSACTION;

UPDATE dbo.inventory
SET quantity = quantity + 5
WHERE sku_id = 1 AND store_id = 1;                       -- 10 → 15（未提交）

UPDATE dbo.restock_orders
SET status = N'已入库', in_stock_at = GETDATE()
WHERE restock_no = N'RS13-DR';                           -- 单据同时置已入库（未提交）

SELECT sku_id, quantity AS qty_seen_by_A FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT restock_no, status FROM dbo.restock_orders WHERE restock_no = N'RS13-DR';
SELECT @@TRANCOUNT AS trancount_A1;                       -- 预期 1

PRINT N'[A1 完成] P=15 未提交。到 B 窗口执行 B1a（READ UNCOMMITTED 读），应看到 15。';
GO

/* ---------- 步骤 A2（第一轮结束，B1a 读完之后执行）：回滚 ---------- */
ROLLBACK TRANSACTION;

SELECT @@TRANCOUNT AS trancount_after_rollback;           -- 预期 0
SELECT sku_id, quantity AS qty_after_rollback FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;   -- 10
SELECT restock_no, status, in_stock_at FROM dbo.restock_orders WHERE restock_no = N'RS13-DR';        -- 待入库

PRINT N'[A2 回滚] 库存恢复 10、补货单回到「待入库」。到 B 窗口执行 B1b 复核。';
GO

/* ============================================================
   第二轮：已提交读（先重跑 20_concurrency_init.sql，再执行 A3 / A4）
   ============================================================ */

/* ---------- 步骤 A3（单独执行）：再次入库 +5，不提交 ---------- */
BEGIN TRANSACTION;

UPDATE dbo.inventory SET quantity = quantity + 5 WHERE sku_id = 1 AND store_id = 1;   -- 10 → 15（未提交）
UPDATE dbo.restock_orders SET status = N'已入库', in_stock_at = GETDATE() WHERE restock_no = N'RS13-DR';

SELECT sku_id, quantity AS qty_seen_by_A FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT @@TRANCOUNT AS trancount_A3;                        -- 预期 1

PRINT N'[A3 完成] P=15 未提交。到 B 窗口执行 B2a（READ COMMITTED 读）。';
GO

/* ---------- 步骤 A4（第二轮结束，B2a / B2b 读完之后执行）：回滚 ---------- */
ROLLBACK TRANSACTION;

SELECT @@TRANCOUNT AS trancount_after_rollback;           -- 预期 0
SELECT sku_id, quantity AS qty_after_rollback FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;   -- 10
SELECT restock_no, status FROM dbo.restock_orders WHERE restock_no = N'RS13-DR';                      -- 待入库

PRINT N'[A4 回滚] 库存恢复 10。到 B 窗口执行 B2c 复核。';
GO
