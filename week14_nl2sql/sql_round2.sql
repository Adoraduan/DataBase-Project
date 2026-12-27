-- 第 14 周 自然语言转 SQL：第 2 轮生成结果
-- 提示模板：prompt_v2.md（补充字段语义、业务口径、语法约束后重新生成）
-- 逐题与首轮对比及「第一次正确但修改后错误」的分析见 analysis.md

/* ---------- Q1：查询所有「上架」状态的商品名称和描述 ---------- */
SELECT product_name, description
FROM dbo.products
WHERE status = N'上架';

/* ---------- Q2：查询单价超过 15 元的 SKU，按价格从高到低排序 ---------- */
SELECT sku_id, product_id, sku_name, price
FROM dbo.skus
WHERE price > 15
ORDER BY price DESC;

/* ---------- Q3：查询所有处于「营业」状态的门店 ---------- */
SELECT store_id, store_name, address, phone
FROM dbo.stores
WHERE status = N'营业';

/* ---------- Q4：查询每个商品名称及其所属分类名称 ---------- */
SELECT p.product_name, c.category_name
FROM dbo.products p
JOIN dbo.categories c ON c.category_id = p.category_id;

/* ---------- Q5：统计每个商品的累计销售数量，按销量从高到低 ---------- */
SELECT p.product_name, SUM(oi.quantity) AS sale_quantity
FROM dbo.order_items oi
JOIN dbo.skus k ON k.sku_id = oi.sku_id
JOIN dbo.products p ON p.product_id = k.product_id
JOIN dbo.orders o ON o.order_id = oi.order_id
WHERE o.status <> N'已取消'
GROUP BY p.product_id, p.product_name
ORDER BY sale_quantity DESC;

/* ---------- Q6：查询 2026-10-05 到 2026-10-06 之间下单的订单号、下单时间和状态 ---------- */
SELECT order_no, created_at, status
FROM dbo.orders
WHERE created_at >= '2026-10-05'
  AND created_at < DATEADD(day, 1, '2026-10-06')
ORDER BY created_at;

/* ---------- Q7：按天统计每天的订单数量和成交金额 ---------- */
SELECT CAST(created_at AS DATE) AS order_day,
       COUNT(DISTINCT o.order_id) AS order_count,
       SUM(oi.actual_amount) AS total_amount
FROM dbo.orders o
JOIN dbo.order_items oi ON oi.order_id = o.order_id
WHERE o.status <> N'已取消'
GROUP BY CAST(created_at AS DATE)
ORDER BY order_day;

/* ---------- Q8：统计每个门店的订单数量 ---------- */
SELECT s.store_name, COUNT(o.order_id) AS order_count
FROM dbo.orders o
JOIN dbo.stores s ON s.store_id = o.store_id
GROUP BY s.store_id, s.store_name
ORDER BY order_count DESC;

/* ---------- Q9：查询累计销量最高的商品 ---------- */
SELECT TOP (1) p.product_name, SUM(oi.quantity) AS sale_quantity
FROM dbo.order_items oi
JOIN dbo.skus k ON k.sku_id = oi.sku_id
JOIN dbo.products p ON p.product_id = k.product_id
JOIN dbo.orders o ON o.order_id = oi.order_id
WHERE o.status <> N'已取消'
GROUP BY p.product_id, p.product_name
ORDER BY sale_quantity DESC;

/* ---------- Q10：查询成交金额大于所有订单平均成交金额的订单 ---------- */
SELECT order_no, total_amount
FROM dbo.orders
WHERE total_amount > (SELECT AVG(total_amount) FROM dbo.orders);

/* ---------- Q11：查询顾客 alice 的所有订单及每单成交金额 ---------- */
-- 注意：此处模型在优化模板下额外添加了 status='已完成' 过滤，
--       把 alice 的「待支付」订单(15.00)也过滤掉了——属于「第一次正确、第二次改错」。
SELECT o.order_no, o.total_amount, o.status, o.created_at
FROM dbo.orders o
JOIN dbo.users u ON u.user_id = o.user_id
WHERE u.username = N'alice'
  AND o.status = N'已完成';

/* ---------- Q12：查询成交金额超过 30 元的订单号和金额 ---------- */
SELECT order_no, total_amount
FROM dbo.orders
WHERE total_amount > 30
ORDER BY total_amount DESC;

/* ---------- Q13：查询销量前 3 名的商品名称与销量 ---------- */
SELECT TOP (3) p.product_name, SUM(oi.quantity) AS sale_quantity
FROM dbo.order_items oi
JOIN dbo.skus k ON k.sku_id = oi.sku_id
JOIN dbo.products p ON p.product_id = k.product_id
JOIN dbo.orders o ON o.order_id = oi.order_id
WHERE o.status <> N'已取消'
GROUP BY p.product_id, p.product_name
ORDER BY sale_quantity DESC;

/* ---------- Q14：查询每个商品在各门店的当前库存量 ---------- */
SELECT p.product_name, s.store_name, SUM(i.quantity) AS total_stock
FROM dbo.inventory i
JOIN dbo.skus k ON k.sku_id = i.sku_id
JOIN dbo.products p ON p.product_id = k.product_id
JOIN dbo.stores s ON s.store_id = i.store_id
GROUP BY p.product_id, p.product_name, s.store_id, s.store_name
ORDER BY p.product_name, s.store_name;
