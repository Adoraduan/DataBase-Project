# 模式上下文（schema_context）

> 校园咖啡店线上点单自取系统 · SQL Server 模式上下文。
> 供第 14 周「自然语言转 SQL」任务使用：整理本组实际使用的表名、字段名、主外键关系、
> 字段业务含义与取值范围，并给出 SQL Server 版本。
> **已删除密码、密钥等敏感信息**（如 `users.password_hash` 的散列值、应用连接串均不在此列出）。

## 0. 环境

- 数据库：Microsoft SQL Server，库名 `CampusCoffee`，排序规则 `Chinese_PRC_CI_AS`
- 版本：SQL Server 2022（示例，以 `SELECT @@VERSION` 实际为准）
- 语法约定：**仅使用 SQL Server (T-SQL) 语法**；字符串用 `N'...'`；取前 N 行用 `TOP (N)`，不用 `LIMIT`；空值判断用 `IS NULL`/`ISNULL`，不用 `IFNULL`。

## 1. 表与字段

### users 用户账号（会员 = 已注册顾客）
| 字段 | 类型 | 含义 | 约束/取值 |
| --- | --- | --- | --- |
| user_id | INT | 主键，用户编号 | 自增 |
| username | NVARCHAR(50) | 登录名 | 唯一 |
| phone | VARCHAR(11) | 手机号 | 唯一 |
| email | VARCHAR(100) | 邮箱 | 可空，唯一索引 |
| password_hash | NVARCHAR(128) | 密码散列（**敏感，不外传**） | — |
| status | NVARCHAR(20) | 状态 | `正常` / `停用` |
| points_balance | INT | 积分余额 | ≥0 |
| created_at | DATETIME | 注册时间 | — |

### roles 角色 / permissions 权限 / role_permissions / user_roles
| 表 | 字段 | 含义 |
| --- | --- | --- |
| roles | role_id, role_name, description | 角色（顾客/店员/店长/系统管理员） |
| permissions | permission_id, permission_name, description | 权限（下单/核销/维护商品/管理优惠券） |
| role_permissions | role_id, permission_id | 角色-权限（复合主键，外键） |
| user_roles | user_id, role_id | 用户-角色（复合主键，外键） |

### stores 门店
| 字段 | 类型 | 含义 | 取值 |
| --- | --- | --- | --- |
| store_id | INT | 主键 | 自增 |
| store_name | NVARCHAR(50) | 门店名 | 唯一，如 `图书馆店` |
| address | NVARCHAR(200) | 地址 | 可空 |
| phone | VARCHAR(11) | 电话 | 可空 |
| status | NVARCHAR(20) | 状态 | `营业` / `停业` |

### employees 员工
| 字段 | 含义 | 说明 |
| --- | --- | --- |
| employee_id | 主键，员工编号 | 自增 |
| user_id | 外键→users | 一员工对应一个登录账号，唯一 |
| store_id | 外键→stores | 所属门店 |
| name | 姓名 | — |
| position | 岗位 | `店员` / `店长` |
| hire_date | 入职日期 | 可空 |

### categories 商品分类（自引用，支持层级）
| 字段 | 含义 |
| --- | --- |
| category_id | 主键 |
| parent_id | 父分类编号，外键自引用，NULL=根节点 |
| category_name | 分类名，唯一，如 `咖啡`、`拿铁系列` |
| sort_order | 排序号 |

### products 商品
| 字段 | 类型 | 含义 | 取值 |
| --- | --- | --- | --- |
| product_id | INT | 主键 | 自增 |
| category_id | INT | 外键→categories | — |
| product_name | NVARCHAR(100) | 商品名 | 唯一，如 `拿铁咖啡` |
| description | NVARCHAR(500) | 描述 | 可空 |
| image_url | NVARCHAR(255) | 图片 | 可空 |
| status | NVARCHAR(20) | 状态 | `上架` / `下架` |
| created_at | DATETIME | 创建时间 | — |

### skus 商品规格 SKU（价格挂在 SKU 上）
| 字段 | 含义 | 取值 |
| --- | --- | --- |
| sku_id | 主键 | 自增 |
| product_id | 外键→products | — |
| sku_name | 规格名，如 `中杯/热`、`大杯/冰` | (product_id, sku_name) 唯一 |
| price | 单价（元） | ≥0 |
| status | 状态 | `上架` / `下架` |

### inventory 库存（SKU × 门店，防超卖）
| 字段 | 含义 |
| --- | --- |
| sku_id | 外键→skus |
| store_id | 外键→stores |
| quantity | 当前库存量 | ≥0 |
| （复合主键 (sku_id, store_id)；第 10 周起另有 min_quantity 最低库存 / target_quantity 目标库存，可空） |

### orders 订单
| 字段 | 类型 | 含义 | 取值 |
| --- | --- | --- | --- |
| order_id | INT | 主键 | 自增 |
| order_no | NVARCHAR(32) | 订单号 | 唯一 |
| user_id | INT | 外键→users | — |
| store_id | INT | 外键→stores | — |
| pickup_time | DATETIME | 取餐时间 | 可空 |
| remark | NVARCHAR(200) | 备注 | 可空 |
| total_amount | DECIMAL(10,2) | **成交总额**（原价总额−折扣总额） | ≥0 |
| discount_amount | DECIMAL(10,2) | 折扣总额 | ≥0（第 10 周新增） |
| status | NVARCHAR(20) | 状态 | `待支付`/`已支付`/`制作中`/`待取餐`/`已完成`/`已取消`/`退款中`/`已退款` |
| created_at | DATETIME | 下单时间 | — |
| paid_at / completed_at | DATETIME | 支付/完成时间 | 可空 |

### order_items 订单明细（含下单时的商品快照）
| 字段 | 含义 | 说明 |
| --- | --- | --- |
| order_item_id | 主键 | 自增 |
| order_id | 外键→orders | — |
| sku_id | 外键→skus | 可空（快照） |
| product_name / sku_name | 下单时的商品名/规格名快照 | 防止改价/改名影响历史订单 |
| unit_price | 下单时单价 | ≥0 |
| quantity | 数量 | >0 |
| subtotal | 小计 = unit_price × quantity | ≥0 |
| discount_rate / discount_amount | 折扣率/折扣金额 | 第 10 周新增，默认 0 |
| actual_amount | **成交金额 = subtotal − discount_amount（计算列）** | 恒自洽 |

### payments 支付记录 / pickup_codes 取餐码 / reviews 评价
| 表 | 关键字段 | 含义 |
| --- | --- | --- |
| payments | payment_id, payment_no, order_id, channel, amount, status, paid_at | 支付（渠道：微信/支付宝/校园卡） |
| pickup_codes | pickup_id, order_id, pickup_code, status, verify_employee_id, verified_at | 取餐码（一单一码，状态：待取餐/已核销） |
| reviews | review_id, order_id, user_id, rating, content, created_at | 评价（rating 1~5） |

### point_transactions 积分流水 / coupons 优惠券 / coupon_claims 领取
| 表 | 关键字段 | 含义 |
| --- | --- | --- |
| point_transactions | transaction_id, user_id, change_type, points_change, balance_after, order_id | 积分流水（余额=本人末笔 balance_after） |
| coupons | coupon_id, coupon_name, type, value, min_amount, valid_from, valid_to | 优惠券（满减/折扣） |
| coupon_claims | claim_id, coupon_id, user_id, status, claimed_at, used_at | 领取记录（每用户每券一次） |

### operation_logs 操作日志
| 字段 | 含义 |
| --- | --- |
| log_id, operator_id, action, object_type, object_id, detail, created_at | 操作审计（operator_id 外键→users） |

### 第 10—12 周新增表
| 表 | 关键字段 | 含义 |
| --- | --- | --- |
| inventory_adjustments | adjustment_id, sku_id, store_id, adjust_quantity, reason, operator_employee_id, quantity_before/after | 库存调整记录 |
| inventory_audit | audit_id, sku_id, store_id, quantity_before/after, change_quantity, operation_type, operator_name | 库存审计（触发器日志） |
| restock_orders | restock_order_id, restock_no, store_id, operator_employee_id, status, in_stock_at | 补货单（状态：待入库/已入库/已取消） |
| restock_items | restock_item_id, restock_order_id, sku_id, quantity | 补货明细 |

## 2. 关键业务口径（生成 SQL 时必须遵守）

1. **销量** = `SUM(order_items.quantity)`（按订单明细数量求和）；成交金额 = `order_items.actual_amount` 或订单级 `orders.total_amount`。
2. **排除已取消订单**：统计销售时 `orders.status <> N'已取消'`。
3. **日期闭区间**：`orders.created_at >= @start AND orders.created_at < DATEADD(day,1,@end)`（结束日含当天）。
4. **商品规格层级**：`order_items.sku_id → skus.sku_id → skus.product_id → products.product_id` 才能由明细回溯到商品。
5. **门店层级**：订单→门店直接 `orders.store_id → stores.store_id`。
