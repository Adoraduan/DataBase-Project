# -*- coding: utf-8 -*-
"""
week15 / export_dataset.py —— 第 15 周 销量数据集导出与质量检查（从数据库）

作用：连接 SQL Server，从 sales_daily 表导出 full_dataset.csv / train.csv / test.csv，
     并做质量检查（行数、日期覆盖、零填充、训练/测试划分、因素差异）。

与 make_dataset.py 的关系：
  - make_dataset.py 离线确定性复现同一口径（无需数据库），二者结果应一致，可互相核对。
  - 本脚本读取的是数据库里实际生成的 sales_daily（由 20_sales_dataset.sql 生成）。

运行前：复制仓库根目录 .env（含 DB_* 连接信息）后运行：
  python week15/export_dataset.py
"""

import csv
import os
import sys

BASE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(BASE)
sys.path.insert(0, ROOT)

import pyodbc  # noqa: E402
from dotenv import load_dotenv  # noqa: E402

load_dotenv(os.path.join(ROOT, ".env"))

DRIVER = os.getenv("DB_DRIVER", "ODBC Driver 18 for SQL Server")
SERVER = os.getenv("DB_SERVER", r".\SQLEXPRESS")
DB = os.getenv("DB_NAME", "CampusCoffee")
USER = os.getenv("DB_USER", "")
PWD = os.getenv("DB_PASSWORD", "")

TRAIN_END = "2026-12-12"
TEST_START = "2026-12-13"

FIELDS = ["product_id", "product_name", "sale_date", "quantity",
          "is_weekend", "is_holiday", "holiday_name"]


def conn():
    parts = [f"DRIVER={{{DRIVER}}}", f"SERVER={SERVER}", f"DATABASE={DB}"]
    if USER:
        parts += [f"UID={USER}", f"PWD={PWD}"]
    else:
        parts += ["Trusted_Connection=yes"]
    parts += ["Encrypt=yes", "TrustServerCertificate=yes"]
    return pyodbc.connect(";".join(parts))


def main():
    c = conn()
    cur = c.cursor()
    cur.execute("""
        SELECT sd.product_id, p.product_name, sd.sale_date, sd.quantity,
               sd.is_weekend, sd.is_holiday, sd.holiday_name
        FROM dbo.sales_daily sd
        JOIN dbo.products p ON p.product_id = sd.product_id
        ORDER BY sd.product_id, sd.sale_date;
    """)
    rows = [dict(zip(FIELDS, r)) for r in cur.fetchall()]
    c.close()

    def write(name, subset):
        path = os.path.join(BASE, name)
        with open(path, "w", newline="", encoding="utf-8-sig") as f:
            w = csv.DictWriter(f, fieldnames=FIELDS)
            w.writeheader()
            w.writerows(subset)

    write("full_dataset.csv", rows)
    write("train.csv", [r for r in rows if r["sale_date"] <= TRAIN_END])
    write("test.csv", [r for r in rows if r["sale_date"] >= TEST_START])

    # 质量检查
    lines = ["数据质量检查报告（从数据库导出）", "=" * 60]
    lines.append(f"总行数：{len(rows)}")
    lines.append(f"零销量行数：{sum(1 for r in rows if r['quantity'] == 0)}")
    lines.append(f"负值行数：{sum(1 for r in rows if r['quantity'] < 0)}")
    lines.append(f"训练集：{sum(1 for r in rows if r['sale_date'] <= TRAIN_END)} 行")
    lines.append(f"测试集：{sum(1 for r in rows if r['sale_date'] >= TEST_START)} 行")
    # 每商品日期覆盖
    days = {}
    for r in rows:
        days.setdefault(r["product_id"], set()).add(r["sale_date"])
    for pid in sorted(days):
        lines.append(f"  商品 {pid} 覆盖 {len(days[pid])} 天（应 90）")
    with open(os.path.join(BASE, "data_quality.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print("\n".join(lines))
    print("已生成 full_dataset.csv / train.csv / test.csv / data_quality.txt")


if __name__ == "__main__":
    main()
