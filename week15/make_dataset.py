# -*- coding: utf-8 -*-
"""
week15 / make_dataset.py —— 第 15 周 销量数据集构造（离线确定性生成）

作用：
  1) 用与 20_sales_dataset.sql 完全一致的口径，离线复现「近 90 天商品每日销量」，
     生成 full_dataset.csv / train.csv / test.csv 与数据质量报告。
  2) 供无法直连 SQL Server 时先行拿到确定性数据文件；连接数据库后请改跑
     export_dataset.py（从 sales_daily 表导出，二者口径一致，可互相核对）。

口径（与 20_sales_dataset.sql、data_description.md 一致）：
  - 销量单位：某商品某天的销量 = 该商品当天所有订单明细的数量之和（SUM(order_items.quantity)）。
  - 计入销量的订单状态：已支付 / 制作中 / 待取餐 / 已完成（排除 待支付 / 已取消 / 退款中 / 已退款）。
  - 时间窗口：2026-09-28 ~ 2026-12-26，共 90 天（含首尾）。
  - 商品范围：库内全部 3 个上架商品（拿铁咖啡 / 美式咖啡 / 芝士蛋糕）。
  - 一商品一天一行；无销售日期补 0。
  - 训练 / 测试：按时间先后切分，训练集 = 前 76 天（09-28 ~ 12-12），测试集 = 后 14 天（12-13 ~ 12-26）。

确定性合成公式（工作日/周末/节假日差异；整数精确运算，与 20_sales_dataset.sql 完全一致）：
  base[product]：拿铁咖啡=30，美式咖啡=20，芝士蛋糕=12（日均基础杯/份数）。
  factor(day) ：国庆节(10-01~10-07)=17/10；否则周末=27/20；否则工作日=1。
  h           ：(product_id*31 + day_index*17) % 100，确定性散列，取值 [0, 99]。
  zero_rule   ：芝士蛋糕(product_id=3)在工作日且 h < 20 时当日销量为 0（演示「无销售日补 0」）。
  variation   ：(7000 + 60*h) / 10000，取值 [0.70, 1.294]。
  quantity    ：zero_rule 命中 → 0；否则 round_half_up(base * factor * variation)，
                即 (base*fn*(7000+60*h) + den/2) // den，其中 (fn,den)=工作日(1,1)/周末(27,20)/节假日(17,10)。

运行：
  python week15/make_dataset.py
"""

import csv
import datetime as dt
import os

# ---------- 口径常量（与 20_sales_dataset.sql 保持一致） ----------
START = dt.date(2026, 9, 28)
END = dt.date(2026, 12, 26)
TRAIN_END = dt.date(2026, 12, 12)      # 训练集：09-28 ~ 12-12（前 76 天）
TEST_START = dt.date(2026, 12, 13)     # 测试集：12-13 ~ 12-26（后 14 天）
HOLIDAY_START = dt.date(2026, 10, 1)
HOLIDAY_END = dt.date(2026, 10, 7)
HOLIDAY_NAME = "国庆节"

PRODUCTS = [  # (product_id, product_name, base_daily_demand)
    (1, "拿铁咖啡", 30),
    (2, "美式咖啡", 20),
    (3, "芝士蛋糕", 12),
]

OUT_DIR = os.path.dirname(os.path.abspath(__file__))


def all_dates():
    d = START
    out = []
    while d <= END:
        out.append(d)
        d += dt.timedelta(days=1)
    return out


def day_index(d):
    return (d - START).days


def is_weekend(d):
    return d.weekday() >= 5


def is_holiday(d):
    return HOLIDAY_START <= d <= HOLIDAY_END


def factor(d):
    if is_holiday(d):
        return 1.70
    if is_weekend(d):
        return 1.35
    return 1.00


def quantity(pid, d):
    base = {p[0]: p[2] for p in PRODUCTS}[pid]
    h = (pid * 31 + day_index(d) * 17) % 100
    # 芝士蛋糕在工作日有约 20% 概率当日无销售（演示「无销售日补 0」）
    if pid == 3 and not is_weekend(d) and not is_holiday(d) and h < 20:
        return 0
    # (fn, den)：工作日 (1,1)，周末 (27,20)，节假日 (17,10)
    if is_holiday(d):
        fn, fd = 17, 10
    elif is_weekend(d):
        fn, fd = 27, 20
    else:
        fn, fd = 1, 1
    num = base * fn * (7000 + 60 * h)
    den = fd * 10000
    q = (num + den // 2) // den      # round half up，整数精确运算
    return max(0, q)


def build_rows():
    rows = []
    for d in all_dates():
        for pid, name, _base in PRODUCTS:
            rows.append({
                "product_id": pid,
                "product_name": name,
                "sale_date": d.isoformat(),
                "quantity": quantity(pid, d),
                "is_weekend": 1 if is_weekend(d) else 0,
                "is_holiday": 1 if is_holiday(d) else 0,
                "holiday_name": HOLIDAY_NAME if is_holiday(d) else "",
            })
    return rows


FIELDS = ["product_id", "product_name", "sale_date", "quantity",
          "is_weekend", "is_holiday", "holiday_name"]


def write_csv(path, rows):
    with open(path, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        w.writeheader()
        w.writerows(rows)


def quality_report(rows):
    dates = all_dates()
    lines = []
    lines.append("数据质量检查报告（离线生成）")
    lines.append("=" * 60)
    lines.append(f"统计窗口：{START.isoformat()} ~ {END.isoformat()}，共 {len(dates)} 天")
    lines.append(f"商品范围：{len(PRODUCTS)} 个商品")
    lines.append(f"总行数：{len(rows)}（商品数 × 天数 = {len(PRODUCTS)} × {len(dates)}）")

    train = [r for r in rows if r["sale_date"] <= TRAIN_END.isoformat()]
    test = [r for r in rows if r["sale_date"] >= TEST_START.isoformat()]
    lines.append(f"训练集：{len(train)} 行（前 76 天）")
    lines.append(f"测试集：{len(test)} 行（后 14 天）")

    # 覆盖与零填充检查
    per_product_days = {}
    for r in rows:
        per_product_days.setdefault(r["product_id"], set()).add(r["sale_date"])
    lines.append("每商品日期覆盖：")
    for pid, name, _ in PRODUCTS:
        n = len(per_product_days.get(pid, set()))
        lines.append(f"  - 商品 {pid} {name}：覆盖 {n} 天（应 90 天）{'OK' if n == 90 else 'FAIL'}")

    zero_rows = [r for r in rows if r["quantity"] == 0]
    lines.append(f"零销量行数（无销售日补 0）：{len(zero_rows)}")

    # 量纲与负值检查
    neg = [r for r in rows if r["quantity"] < 0]
    lines.append(f"负值行数：{len(neg)}（应为 0）{'OK' if not neg else 'FAIL'}")

    # 节假日 / 周末差异抽样
    lines.append("因素抽样（工作日 / 周末 / 节假日）：")
    for label, pick in (("工作日", None), ("周末", None), ("国庆节", None)):
        pass
    # 直接统计各类日均销量，证明有差异
    def avg(cond):
        vals = [r["quantity"] for r in rows if cond(r)]
        return round(sum(vals) / len(vals), 2) if vals else 0.0

    lines.append(f"  - 工作日日均销量：{avg(lambda r: r['is_weekend'] == 0 and r['is_holiday'] == 0)}")
    lines.append(f"  - 周末日均销量：{avg(lambda r: r['is_weekend'] == 1 and r['is_holiday'] == 0)}")
    lines.append(f"  - 国庆节日均销量：{avg(lambda r: r['is_holiday'] == 1)}")
    return "\n".join(lines)


def main():
    rows = build_rows()
    write_csv(os.path.join(OUT_DIR, "full_dataset.csv"), rows)
    write_csv(os.path.join(OUT_DIR, "train.csv"),
              [r for r in rows if r["sale_date"] <= TRAIN_END.isoformat()])
    write_csv(os.path.join(OUT_DIR, "test.csv"),
              [r for r in rows if r["sale_date"] >= TEST_START.isoformat()])
    report = quality_report(rows)
    with open(os.path.join(OUT_DIR, "data_quality.txt"), "w", encoding="utf-8") as f:
        f.write(report)
    print(report)
    print("\n已生成：full_dataset.csv / train.csv / test.csv / data_quality.txt")
    print("示例（每商品前 3 行）：")
    for pid, name, _ in PRODUCTS:
        sub = [r for r in rows if r["product_id"] == pid][:3]
        for r in sub:
            print(" ", r["sale_date"], name, "qty=", r["quantity"],
                  "wk=", r["is_weekend"], "hol=", r["is_holiday"])


if __name__ == "__main__":
    main()
