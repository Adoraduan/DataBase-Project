/* ============================================================
   25_repeatable_read_A.sql —— 第 13 周 实验 3：不可重复读与可重复读（会话 A＝读方）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   会话 A 只查询 P(SKU1)，不改数据：
     A1  第一轮（READ COMMITTED）：开始事务，第一次读 P → 10
     A2  第一轮：B 提交入库后，同一事务内再读 → 15（不可重复读）；然后 COMMIT
     A3  第二轮（READ COMMITTED → 改为 REPEATABLE READ）：开始事务，第一次读 P → 10，保持事务
     A4  第二轮：B 被阻塞期间再读 → 仍是 10；COMMIT 之后 B 才能继续
     A5  恢复默认隔离级别
   会话 B 的脚本是 26_repeatable_read_B.sql。

   执行方式：按步骤单独执行，每轮之间重跑 20_concurrency_init.sql。

   预期：READ COMMITTED 下同一事务两次读结果不同（10 → 15）；
        REPEATABLE READ 下第二次读仍是 10，B 的入库在 A 提交前一直等待。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_A_spid, SUSER_SNAME() AS login_name;
GO

/* ============================================================
   第一轮：READ COMMITTED（不可重复读）
   ============================================================ */

/* ---------- 步骤 A1（单独执行）：开始事务并第一次读 ---------- */
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN TRANSACTION;

SELECT sku_id, quantity AS first_read, 'READ COMMITTED' AS iso
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;     -- 预期 10

SELECT @@TRANCOUNT AS trancount_A1;                       -- 预期 1

PRINT N'[A1 完成] 第一次读到 10，事务保持打开。到 B 窗口执行 B1（入库 +5）。';
GO

/* ---------- 步骤 A2（B1 提交之后执行）：同一事务再读 ---------- */
SELECT sku_id, quantity AS second_read, 'READ COMMITTED' AS iso
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;     -- 预期 15（不可重复读）

COMMIT TRANSACTION;
SELECT @@TRANCOUNT AS trancount_after_commit;             -- 预期 0

PRINT N'[A2 提交] 同一事务内两次读 10 → 15，即不可重复读。';
GO

/* ============================================================
   第二轮：REPEATABLE READ（可重复读）—— 先重跑 20_concurrency_init.sql
   ============================================================ */

/* ---------- 步骤 A3（单独执行）：可重复读，第一次读 ---------- */
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN TRANSACTION;

-- 本语句读完即持有该行的共享锁（S 锁），直到事务结束
SELECT sku_id, quantity AS first_read_rr, 'REPEATABLE READ' AS iso
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;     -- 预期 10

SELECT @@TRANCOUNT AS trancount_A3;                       -- 预期 1

PRINT N'[A3 完成] 第一次读到 10 并持有共享锁。到 B 窗口执行 B2（入库 +5），B 应被阻塞。';
GO

/* ---------- 步骤 A4（B2 阻塞之后执行）：同一事务再读，然后提交 ---------- */
SELECT sku_id, quantity AS second_read_rr, 'REPEATABLE READ' AS iso
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;     -- 预期仍是 10

COMMIT TRANSACTION;
SELECT @@TRANCOUNT AS trancount_after_commit;             -- 预期 0

-- 提交后 B 解除等待并完成入库；B 尚未提交时这里可能仍读到 10，以 B 窗口输出为准，
-- B 提交后再查一次即为 15
SELECT sku_id, quantity AS qty_after_B FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
PRINT N'[A4 提交] 可重复读下两次都是 10；提交后 B 才能改库存。';
GO

/* ---------- 步骤 A5：恢复默认隔离级别（隔离级别是会话级设置，必须复位） ---------- */
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
DBCC USEROPTIONS;
GO
