/* ============================================================
   29_lock_monitor.sql —— 第 13 周 锁与等待观察（第三个查询窗口）
   校园咖啡店线上点单自取系统 · SQL Server
   ============================================================
   用途：会话 B（或 A）被阻塞期间，在**第三个窗口**执行本文件，
        记录「谁在等谁、等的是什么资源、锁是什么模式」。

   执行时机：
     实验 1 的 B1 挂起时；实验 3 第二轮的 B2 挂起时；实验 4 场景二的 B4 挂起时。

   权限：查询 sys.dm_exec_requests / sys.dm_tran_locks 需要 VIEW SERVER STATE
        （建议用 sa 或 db_owner 账号执行；没有权限时由助教协助采集）。

   说明：SQL Server 锁的对象是键（KEY）、页（PAGE）或对象（OBJECT），
        不是「P 这一行」这种业务概念；下面的查询把 object_name / index_name 一并列出，
        用于把锁落到具体表和索引上。
   ============================================================ */

USE CampusCoffee;
GO
SET NOCOUNT ON;
GO

/* ============================================================
   1. 会话一览：谁挂起、谁的隔离级别是多少、开着几个事务
   ============================================================ */
SELECT s.session_id,
       s.login_name,
       s.status,
       s.open_transaction_count,
       CASE s.transaction_isolation_level
            WHEN 1 THEN N'READ UNCOMMITTED'
            WHEN 2 THEN N'READ COMMITTED'
            WHEN 3 THEN N'REPEATABLE READ'
            WHEN 4 THEN N'SERIALIZABLE'
            WHEN 5 THEN N'SNAPSHOT'
       END AS isolation_level,
       s.last_request_start_time
FROM sys.dm_exec_sessions s
WHERE s.session_id >= 50            -- 只列用户会话
  AND s.is_user_process = 1
ORDER BY s.session_id;
GO

/* ============================================================
   2. 阻塞链：被谁挡住、等什么
   ============================================================ */
SELECT r.session_id                    AS waiting_session,
       r.blocking_session_id           AS blocking_session,
       r.status,
       r.command,
       r.wait_type,
       r.wait_time                    AS wait_ms,
       r.wait_resource,
       SUBSTRING(st.text, (r.statement_start_offset / 2) + 1,
                 ((CASE r.statement_end_offset WHEN -1 THEN DATALENGTH(st.text)
                                               ELSE r.statement_end_offset END
                   - r.statement_start_offset) / 2) + 1) AS current_statement
FROM sys.dm_exec_requests r
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) st
WHERE r.session_id >= 50
  AND r.session_id <> @@SPID
  AND (r.blocking_session_id <> 0 OR r.status <> N'running')
ORDER BY r.blocking_session_id DESC, r.session_id;
GO

/* ============================================================
   3. 锁明细：资源类型、模式、授予/等待状态（对应到表和索引）
   ============================================================ */
SELECT l.request_session_id                          AS session_id,
       l.resource_type,
       l.resource_description,
       l.request_mode,
       l.request_status,                             -- GRANT = 已授予，CONVERT/WAIT = 在等
       OBJECT_NAME(COALESCE(p.object_id, l.resource_associated_entity_id)) AS object_name,
       i.name                                        AS index_name,
       l.request_owner_type
FROM sys.dm_tran_locks l
LEFT JOIN sys.partitions p
       ON p.hobt_id = l.resource_associated_entity_id
LEFT JOIN sys.indexes i
       ON i.object_id = p.object_id AND i.index_id = p.index_id
WHERE l.resource_database_id = DB_ID(N'CampusCoffee')
ORDER BY l.request_session_id, l.resource_type, l.request_status;
GO

/* ============================================================
   4. 只看等待中的锁（记录「谁在等哪一行」最直接的一条）
   ============================================================ */
SELECT l.request_session_id AS waiting_session,
       l.resource_type,
       l.resource_description,
       l.request_mode,
       l.request_status
FROM sys.dm_tran_locks l
WHERE l.resource_database_id = DB_ID(N'CampusCoffee')
  AND l.request_status <> 'GRANT'
ORDER BY l.request_session_id;
GO

/* ============================================================
   5. 死锁图（可选，实验 4 之后执行）

   取自 system_health 扩展事件会话的环形缓冲区，需要 sysadmin 或
   VIEW SERVER STATE 权限；查询不到结果时，直接把「1205」报错文本截图即可，
   任务只要求「死锁图或会话／锁记录」二者之一。
   备选：EXEC sys.xp_readerrorlog 0, 1, N'deadlock'（需要 sysadmin）。
   ============================================================ */
SELECT TOP 5
       ev.value('(@timestamp)[1]', 'nvarchar(40)') AS event_time_utc,
       CONVERT(nvarchar(max), ev.query('(data[@name="xml_report"]/value/deadlock)[1]')) AS deadlock_graph
FROM (SELECT CAST(st.target_data AS XML) AS xd
      FROM sys.dm_xe_session_targets st
      JOIN sys.dm_xe_sessions s ON s.address = st.event_session_address
      WHERE s.name = N'system_health' AND st.target_name = N'ring_buffer') AS t
CROSS APPLY t.xd.nodes('//event[@name="xml_deadlock_report"]') AS e(ev)
ORDER BY event_time_utc DESC;
GO

/* ============================================================
   6. 实验期间的事务与隔离级别复位检查（每轮结束时）
   ============================================================ */
-- 各窗口在自己的会话里执行：
--   SELECT @@TRANCOUNT AS trancount;
--   SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
-- 本查询从第三窗口查看是否还有会话挂着未结束的事务或非默认隔离级别
SELECT s.session_id, s.open_transaction_count,
       CASE s.transaction_isolation_level
            WHEN 1 THEN N'READ UNCOMMITTED'
            WHEN 2 THEN N'READ COMMITTED'
            WHEN 3 THEN N'REPEATABLE READ'
            WHEN 4 THEN N'SERIALIZABLE'
            WHEN 5 THEN N'SNAPSHOT'
       END AS isolation_level
FROM sys.dm_exec_sessions s
WHERE s.session_id >= 50 AND s.is_user_process = 1
  AND (s.open_transaction_count > 0 OR s.transaction_isolation_level <> 2)
ORDER BY s.session_id;
GO
