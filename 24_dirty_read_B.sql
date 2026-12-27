/* ============================================================
   24_dirty_read_B.sql —— 第 13 周 实验 2：脏读与已提交读（会话 B＝读方）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   会话 B 只是查询，不改数据。读取顺序：
     B1a  第一轮：READ UNCOMMITTED 读 P（A1 已把 P 改到 15 且未提交）→ 预期 15
     B1b  第一轮：A 回滚后同一隔离级别再读 → 预期 10
     B2a  第二轮：READ COMMITTED 读 P（A3 已把 P 改到 15 且未提交）
     B2b  第二轮：READ COMMITTED + READCOMMITTEDLOCK 表提示，复现等待（仅 RCSI 开启时需要）
     B2c  第二轮：A 回滚后再读 → 预期 10

   执行方式：按步骤单独执行。每一步都要等 A 侧对应的步骤先执行完。

   判断分支：先看 20_concurrency_init.sql 里 is_read_committed_snapshot_on 的值
     = 1（RCSI 开）：B2a 立即返回 10；再用 B2b 复现等待
     = 0（RCSI 关）：B2a 本身就会等待，A4 回滚后返回 10；B2b 可跳过
   注意：实验不修改数据库的 READ_COMMITTED_SNAPSHOT 选项，只按现状记录现象。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

SELECT @@SPID AS session_B_spid, SUSER_SNAME() AS login_name;
-- 记录本库的 RCSI 设置，决定第二轮走哪个分支
SELECT name, is_read_committed_snapshot_on FROM sys.databases WHERE name = N'CampusCoffee';
GO

/* ============================================================
   第一轮：脏读（A1 已执行、尚未提交）
   ============================================================ */

/* ---------- 步骤 B1a（单独执行）：READ UNCOMMITTED 读 P ---------- */
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SELECT sku_id, quantity AS qty_dirty_read, 'READ UNCOMMITTED' AS iso
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;    -- 预期 15（A 未提交的修改）
GO

/* ---------- 步骤 B1b（A2 回滚之后执行）：同一隔离级别再读 ---------- */
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SELECT sku_id, quantity AS qty_after_rollback, 'READ UNCOMMITTED' AS iso
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;    -- 预期 10（15 从未真正提交）
-- 脏读结论记录点：这个 15 在后来的任何已提交数据里都不存在
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;          -- 恢复默认隔离级别
GO

/* ============================================================
   第二轮：已提交读（重跑 20 之后 A3 已执行、尚未提交）
   ============================================================ */

/* ---------- 步骤 B2a（单独执行）：READ COMMITTED 读 P ---------- */
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

-- RCSI 开：立即返回 10（读不到 A 未提交的 15），不等待
-- RCSI 关：挂起等待 A 的排他锁；等 A4 回滚后返回 10
SELECT sku_id, quantity AS qty_read_committed, 'READ COMMITTED' AS iso
FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;
SELECT @@TRANCOUNT AS trancount_B2a;                     -- 预期 0
GO

/* ---------- 步骤 B2b（仅 RCSI=1 时执行）：加锁读，复现等待 ---------- */
-- RCSI 开时普通 SELECT 走行版本、不等待；加 READCOMMITTEDLOCK 才走加锁读
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

-- 预期：挂起等待，直到 A4（ROLLBACK）释放库存行，然后返回 10
SELECT sku_id, quantity AS qty_read_committed_lock, 'READ COMMITTED + READCOMMITTEDLOCK' AS iso
FROM dbo.inventory WITH (READCOMMITTEDLOCK)
WHERE sku_id = 1 AND store_id = 1;
GO

/* ---------- 步骤 B2c（A4 回滚之后执行）：复核库存 ---------- */
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT sku_id, quantity AS qty_after_rollback FROM dbo.inventory WHERE sku_id = 1 AND store_id = 1;   -- 10
SELECT restock_no, status FROM dbo.restock_orders WHERE restock_no = N'RS13-DR';                      -- 待入库
GO

/* ============================================================
   结果核对（两轮都做完后）
   ============================================================ */
SELECT audit_id, sku_id, quantity_before, quantity_after, change_quantity, operation_type, created_at
FROM dbo.inventory_audit
WHERE sku_id = 1 AND store_id = 1
ORDER BY audit_id;
-- 说明：A 两轮都在「增加库存」后回滚，审计记录随事务一起回滚，
--       因此这里不会留下 A 的 +5 记录（审计表不是独立的失败日志）。
GO
