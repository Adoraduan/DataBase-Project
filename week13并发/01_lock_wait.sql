/* ============================================================
   week13并发 / 01_lock_wait.sql —— 实验 1 同一库存上的写入等待（第 13 周）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   业务映射：
     - 会话 A = 订单事务（下单即扣库存，扣减 P 的 2 件，先不提交）
     - 会话 B = 补货事务（给同一 P 增加 5 件，先记录后提交）
     - P = sku_id=1, store_id=2（基线 10）

   现象：B 的 UPDATE 与 A 未提交的 X 锁发生冲突 → B 等待；
         等 A 提交/回滚后 B 才能继续。最终结果因 A 提交还是回滚而不同。

   执行方式（必须分两个窗口，按步骤序号交替执行）：
     【会话 A】执行 A1，停住；【会话 B】执行 B1，观察等待；…
     不要一次性把 A、B 整段跑完。

   可选的等待观察（在会话 B 等待期间，另开查询或用下列语句查看锁与阻塞）：
     SELECT session_id, blocking_session_id, wait_type, wait_resource
     FROM sys.dm_exec_requests WHERE blocking_session_id <> 0;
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

-- ================= 场景 1：A 提交 → P 最终 = 13 =================
-- 先复位基线（在会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
SELECT sku_id, store_id, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 应 10
GO

-- 【会话 A】A1：订单事务开始，扣减 P 2 件（10 → 8），暂不提交
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity - 2 WHERE sku_id = 1 AND store_id = 2;  -- P: 10→8
    -- 此处故意不 COMMIT，让 A 持有 P 的 X 锁
    SELECT N'[A1] 已扣减 P 2 件，事务未提交' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;
GO

-- 【会话 B】B1：补货事务开始，尝试给 P 增加 5 件（此句会等待 A 释放锁）
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity + 5 WHERE sku_id = 1 AND store_id = 2;  -- P: 等待中……
    -- 此句要等 A 提交/回滚后才会返回
    SELECT N'[B1] 已给 P 增加 5 件' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;
GO

-- 【会话 A】A2：完成订单其余步骤并提交（放行 B）
COMMIT TRANSACTION;
SELECT N'[A2] 订单事务已提交' AS step;
GO

-- 【会话 B】B2：B 被放行，继续并提交
COMMIT TRANSACTION;
SELECT N'[B2] 补货事务已提交' AS step;
GO

-- 核对：P 最终应为 13（10 - 2 + 5）
SELECT sku_id, store_id, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 应 13
GO

-- ================= 场景 2：A 回滚 → P 最终 = 15 =================
-- 复位基线（在会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
GO

-- 【会话 A】A1：订单事务开始，扣减 P 2 件（10 → 8），暂不提交
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity - 2 WHERE sku_id = 1 AND store_id = 2;
    SELECT N'[A1] 已扣减 P 2 件，事务未提交' AS step, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;
GO

-- 【会话 B】B1：补货事务开始，给 P 增加 5 件（等待 A）
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity + 5 WHERE sku_id = 1 AND store_id = 2;
GO

-- 【会话 A】A2：A 回滚（放弃扣减），放行 B
ROLLBACK TRANSACTION;
SELECT N'[A2] 订单事务已回滚' AS step;
GO

-- 【会话 B】B2：B 被放行，继续并提交
COMMIT TRANSACTION;
SELECT N'[B2] 补货事务已提交' AS step;
GO

-- 核对：P 最终应为 15（10 回滚未变 + 5）
SELECT sku_id, store_id, quantity FROM dbo.inventory WHERE sku_id = 1 AND store_id = 2;  -- 应 15
GO

-- ================= 收尾与思考 =================
-- 解释为什么两次结果不同：
--   场景 1：A 扣减 2 后提交，B 在「8」的基础上加 5 → 13。
--   场景 2：A 扣减 2 后回滚，P 恢复 10，B 在「10」的基础上加 5 → 15。
--   差异源于 A 是提交还是回滚——B 的加 5 一定发生在 A 释放锁之后。
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO
