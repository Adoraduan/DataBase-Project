/* ============================================================
   week13并发 / 03_nonrepeatable_read.sql —— 实验 3 不可重复读 vs 可重复读（第 13 周）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   业务映射：
     - 会话 A = 同一事务内两次读取 P（第一次 10）。
     - 会话 B = 补货事务，入库 5 件使 P 10 → 15 并提交。

   现象：
     - READ COMMITTED：A 第一次读 10，B 提交入库后 A 第二次读 15（不可重复读）。
     - REPEATABLE READ：A 第一次读 10 后保持事务，B 的入库被 A 的 S 锁阻塞等待；
       A 第二次读仍为 10；A 提交后 B 才能继续。

   注意：REPEATABLE READ 保护的是「已读取的数据」不被修改，
         不能据此声称所有并发问题都已解决（幻读仍可能出现）。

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

-- ================= 场景 1：READ COMMITTED → 不可重复读 =================
-- 复位基线（会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
GO

-- 【会话 A】A1：READ COMMITTED 事务开始，第一次读 P = 10
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN TRANSACTION;
    SELECT N'[A1] 第一次读 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 10
GO

-- 【会话 B】B1：补货事务，P +5 并提交（10 → 15）
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity + 5 WHERE sku_id = 1 AND store_id = 2;
COMMIT TRANSACTION;
SELECT N'[B1] 补货 5 件已提交' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 15
GO

-- 【会话 A】A2：同一事务第二次读 P = 15（与第一次不同 → 不可重复读）
    SELECT N'[A2] 第二次读 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 15
COMMIT TRANSACTION;
GO

-- ================= 场景 2：REPEATABLE READ → 可重复读 =================
-- 复位基线（会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
GO

-- 【会话 A】A1：REPEATABLE READ 事务开始，第一次读 P = 10，保持事务
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN TRANSACTION;
    SELECT N'[A1] 第一次读 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 10
GO

-- 【会话 B】B1：补货事务，P +5（此句会等待 A 释放 P 上的 S 锁）
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity + 5 WHERE sku_id = 1 AND store_id = 2;  -- 等待中……
GO

-- 【会话 A】A2：第二次读 P 仍为 10（可重复读），随后提交
    SELECT N'[A2] 第二次读 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 10
COMMIT TRANSACTION;
GO

-- 【会话 B】B2：A 提交后 B 被放行，继续并提交（10 → 15）
COMMIT TRANSACTION;
SELECT N'[B2] 补货 5 件已提交' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 15
GO

-- ================= 收尾：恢复默认隔离级别 =================
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO

PRINT N'[完成] 不可重复读对照实验结束。READ COMMITTED 两次读到 10/15；REPEATABLE READ 两次都读到 10。';
GO
