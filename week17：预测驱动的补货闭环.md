# week17：预测驱动的补货闭环（v3.0 第 17 周）

> 第 17 周任务：用最新有效预测替换第 12 周的人工模拟补货量，更新补货事务；回放自然语言转 SQL 与销量预测驱动补货两条流程，完成第四阶段项目与报告。
> 交付物：`22_restock_from_prediction.sql`、本报告、`阶段报告/v3.0_第14-17周.md`。

## 一、交付物清单

| 文件 | 说明 |
| --- | --- |
| `22_restock_from_prediction.sql` | ① `restock_orders` 加 `prediction_run_id`；② 新表 `restock_feedback`；③ 过程 `usp_restock_from_prediction`；④ 演示与测试 |
| `阶段报告/v3.0_第14-17周.md` | 第四阶段报告 + 学期总结 |

## 二、闭环设计

```
自然语言 → SQL（第14周） ─┐
                           ├─ 销量数据集（第15周）→ 线性回归预测（第16周）→ prediction_run/result
数据库模式上下文 ─────────┘                                        │
                                                                   ▼
                                      usp_restock_from_prediction（第17周）
                                         └→ restock_orders/items → inventory → restock_feedback
```

- **最新有效预测**：`status='成功' 且 predict_date 未过期` 的最新 `run_id`（不用失败/过期/不完整结果）。
- **不再人工填模拟值**：补货量从 `prediction_result.suggested_restock_quantity` 读取，并保留 `prediction_run_id` 追溯依据。

## 三、补货事务（`usp_restock_from_prediction`）

| 步骤 | 动作 |
| --- | --- |
| 校验 | 有效预测、门店、员工、未重复补货 |
| 建单 | `restock_orders`（含 `prediction_run_id`） |
| 明细 | `restock_items`（商品→主 SKU，数量=建议量） |
| 加库存 | `inventory` 更新/插入（触发器 `trg_inventory_audit` 自动记录且随事务回滚） |
| 反馈 | `restock_feedback`（建议量/实际量/库存前后/状态/时间） |
| 提交/回滚 | 全部成功才提交；出错整体回滚 |

**失败反馈持久化**：回滚后，`CATCH` 块在独立操作里写 `restock_feedback(status='失败')`，不随事务回滚。

## 四、演示结果（基线库存 + 演示种子）

| 商品 | 建议补货 | 补货前库存 | 补货后库存 | 状态 |
| --- | --- | --- | --- | --- |
| 拿铁咖啡 | 43 | 50 | 93 | 成功 |
| 美式咖啡 | 42 | 40 | 82 | 成功 |
| 芝士蛋糕 | 35 | 20 | 55 | 成功 |

补货单 `prediction_run_id`、明细、反馈记录一一关联，可追溯「预测 → 建议 → 实际补货 → 库存变化 → 状态」。

## 五、测试用例（`22` 文件尾部）

| 用例 | 预期 |
| --- | --- |
| T1 正常补货 | 补货单「已入库」，库存按建议量增加，反馈 3 条「成功」 |
| T2 重复补货 | 报「该预测运行已执行过补货入库」 |
| T3 无效预测 | 报「预测运行不存在或状态不是成功」 |
| T4 回滚 | 加库存后出错 → 库存恢复、单据未入库，`@@TRANCOUNT=0` |

## 六、两条流程的复现

1. **自然语言转 SQL**：`week14_nl2sql/`（`schema_context` → `questions` → `prompt_v1/v2` → `llm_call.py` → `sql_round1/2` → `analysis`）。
2. **销量预测驱动补货**：`20_sales_dataset.sql` → `21_prediction_schema.sql` → `week16/train_predict.py` → `22_restock_from_prediction.sql`。

## 七、学期总结（要点）

本学期从 ER 建模与关系设计（第 1—2 周）、建库/查询/视图/约束/权限（第 3—4 周）、规范化与迁移回归（第 5—6 周）、分层 Web 应用（第 7—9 周）、数据库程序对象与事务并发（第 10—13 周），到数据调用与分析、预测驱动补货（第 14—17 周）逐层衔接：先有正确的关系模式与数据基线，再有程序对象把业务规则落库，再用外部程序（Python）读库训练、写回预测，最后用事务闭环补货。完整总结见 `阶段报告/v3.0_第14-17周.md`。

## 八、执行验证与截图证据

`22_restock_from_prediction.sql` 已在 SQL Server 上实跑验证，截图存于 `验证结果截图/week17/`：

| 证据 | 截图 |
| --- | --- |
| `22_restock_from_prediction.sql` 执行结果（含 T1~T4 测试与追溯链核对） | `验证结果截图/week17/22号sql执行结果.png` |

结合第四节演示结果与第五节测试用例：T1 正常补货（库存 50/40/20 → 93/82/55，反馈 3 条「成功」）、T2 重复补货被拒、T3 无效预测被拒、T4 回滚后库存恢复，均与预期一致；`restock_feedback` 把「建议量 / 实际量 / 库存前后 / 状态」关联，验证了闭环可追溯。
