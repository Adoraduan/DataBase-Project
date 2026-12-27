/* ============================================================
   week13并发 / 02_dirty_read.sql —— 实验 2 脏读 vs 已提交读（第 13 周）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   业务映射：
     - 会话 A = 补货事务：把 P 从 10 加到 15，暂不提交，随后回滚。
     - 会话 B = 只读查询：分别在 READ UNCOMMITTED / READ COMMITTED 下读 P。

   现象：
     - READ UNCOMMITTED：B 读到 A 尚未提交的 15（脏读），A 回滚后实际是 10。
     - READ COMMITTED：
         * RCSI 关闭（默认）→ B 的读会等待 A 结束，再读到 10；
         * RCSI 开启 → B 读到已提交的 10（版本快照），不等待。

   执行方式：A、B 两个窗口交替执行；实验结束务必恢复隔离级别。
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

-- ================= 场景 1：READ UNCOMMITTED 脏读 =================
-- 复位基线（会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
GO

-- 【会话 A】A1：补货事务开始，P 10 → 15，暂不提交
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = 15 WHERE sku_id = 1 AND store_id = 2;
    SELECT N'[A1] P 已改为 15，事务未提交' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;
GO

-- 【会话 B】B1：以 READ UNCOMMITTED 读 P（读到未提交的 15）
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SELECT N'[B1] READ UNCOMMITTED 读到 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 应 15（脏读）
GO

-- 【会话 A】A2：A 回滚，P 恢复 10
ROLLBACK TRANSACTION;
SELECT N'[A2] 补货事务已回滚' AS step;
GO

-- 【会话 B】B2：回滚后再读，确认实际是 10（说明 B1 读到的是脏数据）
SELECT N'[B2] 回滚后读到 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 应 10
GO

-- ================= 场景 2：READ COMMITTED 已提交读 =================
-- 复位基线（会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
GO

-- 【会话 B】B0：设置 READ COMMITTED（默认，显式声明便于对照）
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
GO

-- 【会话 A】A1：补货事务开始，P 10 → 15，暂不提交
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = 15 WHERE sku_id = 1 AND store_id = 2;
    SELECT N'[A1] P 已改为 15，事务未提交' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;
GO

-- 【会话 B】B1：以 READ COMMITTED 读 P
--   RCSI 关闭 → 此 SELECT 会等待 A 提交/回滚；
--   RCSI 开启 → 立即读到已提交的 10（不加锁等待）。
SELECT N'[B1] READ COMMITTED 读到 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 等待，或读到 10
GO

-- 【会话 A】A2：回滚
ROLLBACK TRANSACTION;
SELECT N'[A2] 补货事务已回滚' AS step;
GO

-- 【会话 B】B2：再次读取（无论 RCSI 开关，都应读到 10，无脏数据）
SELECT N'[B2] 回滚后读到 P' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 应 10
GO

-- ================= 收尾：恢复默认隔离级别 =================
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO

PRINT N'[完成] 脏读对照实验结束。结论：READ UNCOMMITTED 会读到未提交的 15（脏读），READ COMMITTED 不会。';
GO
