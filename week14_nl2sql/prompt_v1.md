# 初版提示模板（prompt_v1）

> 这是第一轮使用的提示模板。**刻意只给表名和字段名**，未给字段业务含义与取值范围，
> 用于观察模型在缺少业务语义时会产生哪些典型错误（供后续归纳问题类型）。

---

下面是一个 SQL Server 数据库的表结构，请把用户的问题转换为 SQL 查询语句。

数据库表：
- users(user_id, username, phone, email, password_hash, status, points_balance, created_at)
- roles(role_id, role_name, description)
- permissions(permission_id, permission_name, description)
- role_permissions(role_id, permission_id)
- user_roles(user_id, role_id)
- stores(store_id, store_name, address, phone, status)
- employees(employee_id, user_id, store_id, name, position, hire_date)
- categories(category_id, parent_id, category_name, sort_order)
- products(product_id, category_id, product_name, description, image_url, status, created_at)
- skus(sku_id, product_id, sku_name, price, status)
- inventory(sku_id, store_id, quantity)
- orders(order_id, order_no, user_id, store_id, pickup_time, remark, total_amount, status, created_at, paid_at, completed_at)
- order_items(order_item_id, order_id, sku_id, product_name, sku_name, unit_price, quantity, subtotal)
- payments(payment_id, payment_no, order_id, channel, channel_trade_no, amount, status, paid_at)
- pickup_codes(pickup_id, order_id, pickup_code, status, verify_employee_id, verified_at)
- reviews(review_id, order_id, user_id, rating, content, created_at)
- point_transactions(transaction_id, user_id, change_type, points_change, balance_after, order_id, created_at)
- coupons(coupon_id, coupon_name, type, value, min_amount, valid_from, valid_to, total_count, status)
- coupon_claims(claim_id, coupon_id, user_id, status, claimed_at, used_at)
- operation_logs(log_id, operator_id, action, object_type, object_id, detail, created_at)

要求：只生成查询语句。

用户问题：{question}
