/* ============================================================
   week13并发 / 04_deadlock.sql —— 实验 4 死锁构造与改进（第 13 周）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   业务映射：
     - 会话 A = 订单事务：先更新 P（sku1），再更新 Q（sku2）。
     - 会话 B = 补货事务：先更新 Q（sku2），再更新 P（sku1）。
     - P = sku_id=1, store_id=2；Q = sku_id=2, store_id=2。

   死锁成因：
     A 先持有 P 的锁再请求 Q；B 先持有 Q 的锁再请求 P。
     两者形成「A 持有 P 等 Q、B 持有 Q 等 P」的循环等待 → 死锁，
     SQL Server 选择一方作为牺牲品（错误 1205）。

   改进：把两项业务对商品的更新统一为按 sku_id 升序、逐项相同顺序，
         本例中反向访问循环被消除，只剩普通等待。

   执行方式：A、B 两个窗口交替执行；死锁检测约需数秒，请勿设置过短
            的 LOCK_TIMEOUT（保持默认 -1）。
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

-- ================= 场景 1：构造死锁（错误 1205） =================
-- 复位基线（会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
UPDATE dbo.inventory SET quantity = 8  WHERE sku_id = 2 AND store_id = 2;   -- Q
GO

-- 【会话 A】A1：订单事务开始，先更新 P，不提交
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity - 2 WHERE sku_id = 1 AND store_id = 2;   -- 持有 P
    SELECT N'[A1] 已更新 P（持有 P 的 X 锁）' AS step;
GO

-- 【会话 B】B1：补货事务开始，先更新 Q，不提交
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity + 5 WHERE sku_id = 2 AND store_id = 2;   -- 持有 Q
    SELECT N'[B1] 已更新 Q（持有 Q 的 X 锁）' AS step;
GO

-- 【会话 A】A2：请求更新 Q（等待 B 释放 Q）
    UPDATE dbo.inventory SET quantity = quantity + 1 WHERE sku_id = 2 AND store_id = 2;   -- 等待 B
    SELECT N'[A2] 已更新 Q' AS step;
GO

-- 【会话 B】B2：请求更新 P（等待 A 释放 P → 与 A 形成循环等待 → 死锁）
    UPDATE dbo.inventory SET quantity = quantity + 1 WHERE sku_id = 1 AND store_id = 2;   -- 触发死锁，一方报 1205
    SELECT N'[B2] 已更新 P' AS step;
GO

-- 观察：A 或 B 之一被 SQL Server 选为牺牲品，报「事务在锁上被选择为死锁牺牲品」(1205)。
-- 被终止的一方其事务自动回滚；另一方继续并提交。核对后清掉未结束事务：
IF XACT_STATE() <> 0 ROLLBACK;
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO

-- ================= 场景 2：改进（统一按 sku_id 升序更新） =================
-- 复位基线（会话 A 执行）
UPDATE dbo.inventory SET quantity = 10 WHERE sku_id = 1 AND store_id = 2;   -- P
UPDATE dbo.inventory SET quantity = 8  WHERE sku_id = 2 AND store_id = 2;   -- Q
GO

-- 说明：两个事务都改为「先 P(1) 再 Q(2)」的相同顺序。

-- 【会话 A】A1：订单事务，先更新 P（sku_id=1），不提交
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity - 2 WHERE sku_id = 1 AND store_id = 2;   -- 持有 P
    SELECT N'[A1] 已更新 P' AS step;
GO

-- 【会话 B】B1：补货事务，同样先更新 P（此时被 A 的 P 锁阻塞，无法进入下一步）
BEGIN TRANSACTION;
    UPDATE dbo.inventory SET quantity = quantity + 1 WHERE sku_id = 1 AND store_id = 2;   -- 等待 A（普通等待，非死锁）
    SELECT N'[B1] 已更新 P' AS step;
GO

-- 【会话 A】A2：A 继续更新 Q（sku_id=2），随后提交——A 不会与 B 循环等待
    UPDATE dbo.inventory SET quantity = quantity + 1 WHERE sku_id = 2 AND store_id = 2;
COMMIT TRANSACTION;
SELECT N'[A2] A 已完成并提交' AS step;
GO

-- 【会话 B】B2：A 提交后 B 被放行，继续更新 Q 并提交
    UPDATE dbo.inventory SET quantity = quantity + 1 WHERE sku_id = 2 AND store_id = 2;
COMMIT TRANSACTION;
SELECT N'[B2] B 已完成并提交' AS step;
GO

-- 核对：P = 10 - 2 + 1 = 9；Q = 8 + 1 + 1 = 10（两个事务都完成，无死锁）
SELECT sku_id, store_id, quantity FROM dbo.inventory WHERE store_id = 2 AND sku_id IN (1, 2) ORDER BY sku_id;
SELECT @@TRANCOUNT AS [未结束事务数(应为0)];
GO

PRINT N'[完成] 死锁与改进实验结束。场景 1 出现 1205；场景 2 统一顺序后只剩普通等待，无死锁。';
GO
