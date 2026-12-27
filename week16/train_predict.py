# -*- coding: utf-8 -*-
"""
week16 / train_predict.py —— 第 16 周 简单线性回归预测 + 补货建议

流程：
  1) 读取商品每日销量（数据库 sales_daily 或 CSV）；
  2) 构造特征（is_weekend / is_holiday / lag_1 / lag_7 / roll_mean_7），按商品训练
     线性回归模型（最小二乘，等价 sklearn.linear_model.LinearRegression 的闭式解）；
  3) 在测试集（按时间保留的后 14 天）上评估：输出实际值 vs 预测值、MAE/RMSE；
  4) 预测「次日」销量，结合当前库存与安全库存计算建议补货量，写回数据库
     prediction_run / prediction_result（可追溯）。

依赖：pyodbc（读库/写库）；CSV 模式无需任何第三方库（纯标准库实现最小二乘）。

用法：
  # 从数据库读/写（需 .env）
  python week16/train_predict.py
  # 仅评估、不写库；从 CSV 读（离线）
  python week16/train_predict.py --source csv --evaluate-only

补货口径：
  建议补货量 = max(0, ceil(预测销量) + 安全库存 - 当前库存)
  安全库存   = ceil(3 × 最近 7 天平均销量)
  预测销量  不得为负（截断到 0）；小数销量向上取整后用于补货计算。
"""

import argparse
import csv
import math
import os
import sys

BASE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(BASE)
WEEK15 = os.path.join(ROOT, "week15")
sys.path.insert(0, ROOT)

PREDICT_DATE = "2026-12-27"
TRAIN_END = "2026-12-12"
TEST_START = "2026-12-13"

PRODUCTS = [(1, "拿铁咖啡"), (2, "美式咖啡"), (3, "芝士蛋糕")]


# ---------- 纯 Python 最小二乘（高斯消元） ----------
def _solve(a, b):
    """解线性方程组 a·x = b（a 为 n×n 方阵，原地消元，带部分主元）。"""
    n = len(a)
    m = [list(row) + [b[i]] for i, row in enumerate(a)]  # 增广矩阵
    for col in range(n):
        piv = max(range(col, n), key=lambda r: abs(m[r][col]))
        m[col], m[piv] = m[piv], m[col]
        if abs(m[col][col]) < 1e-12:
            return None  # 奇异
        for r in range(col + 1, n):
            f = m[r][col] / m[col][col]
            for c in range(col, n + 1):
                m[r][c] -= f * m[col][c]
    x = [0.0] * n
    for r in range(n - 1, -1, -1):
        s = m[r][n] - sum(m[r][c] * x[c] for c in range(r + 1, n))
        x[r] = s / m[r][r]
    return x


class LinearRegression:
    """最小二乘线性回归（与 sklearn.linear_model.LinearRegression 同解）。"""

    def __init__(self):
        self.coef_ = None  # [b0, b1, ...]（b0 为截距，对应特征列第一列恒为 1）

    def fit(self, X, y):
        p = len(X[0])
        XtX = [[0.0] * p for _ in range(p)]
        Xty = [0.0] * p
        for i in range(len(X)):
            for j in range(p):
                Xty[j] += X[i][j] * y[i]
                for k in range(j, p):
                    XtX[j][k] += X[i][j] * X[i][k]
        for j in range(p):
            for k in range(j + 1, p):
                XtX[k][j] = XtX[j][k]
        beta = _solve(XtX, Xty)
        if beta is None:  # 奇异 → 退化为均值
            mean = sum(y) / len(y) if y else 0.0
            beta = [mean] + [0.0] * (p - 1)
        self.coef_ = beta
        return self

    def predict(self, X):
        return [sum(x[j] * self.coef_[j] for j in range(len(x))) for x in X]


# ---------- 数据读取 ----------
def load_rows(source):
    """返回按 (product_id, sale_date) 排序的销量行。"""
    rows = []
    if source == "csv":
        path = os.path.join(WEEK15, "full_dataset.csv")
        with open(path, encoding="utf-8-sig") as f:
            for r in csv.DictReader(f):
                rows.append({
                    "product_id": int(r["product_id"]),
                    "sale_date": r["sale_date"],
                    "quantity": int(r["quantity"]),
                    "is_weekend": int(r["is_weekend"]),
                    "is_holiday": int(r["is_holiday"]),
                })
    else:  # db
        from dotenv import load_dotenv
        import pyodbc
        load_dotenv(os.path.join(ROOT, ".env"))
        parts = [
            f"DRIVER={{{os.getenv('DB_DRIVER', 'ODBC Driver 18 for SQL Server')}}}",
            f"SERVER={os.getenv('DB_SERVER', r'.\\SQLEXPRESS')}",
            f"DATABASE={os.getenv('DB_NAME', 'CampusCoffee')}",
        ]
        if os.getenv("DB_USER"):
            parts += [f"UID={os.getenv('DB_USER')}", f"PWD={os.getenv('DB_PASSWORD')}"]
        else:
            parts += ["Trusted_Connection=yes"]
        parts += ["Encrypt=yes", "TrustServerCertificate=yes"]
        c = pyodbc.connect(";".join(parts))
        cur = c.cursor()
        cur.execute("""
            SELECT product_id, CONVERT(varchar(10), sale_date, 120) AS sale_date,
                   quantity, is_weekend, is_holiday
            FROM dbo.sales_daily ORDER BY product_id, sale_date;
        """)
        rows = [{"product_id": r[0], "sale_date": r[1], "quantity": r[2],
                 "is_weekend": r[3], "is_holiday": r[4]} for r in cur.fetchall()]
        c.close()
    return rows


def series_for(rows, pid):
    return [r for r in rows if r["product_id"] == pid]


def features(series, idx):
    """第 idx 天的特征（只用过去数据，不用当天/未来销量）。"""
    q = [r["quantity"] for r in series]
    lag1 = q[idx - 1] if idx - 1 >= 0 else 0
    lag7 = q[idx - 7] if idx - 7 >= 0 else 0
    window = q[max(0, idx - 7):idx]
    roll7 = (sum(window) / len(window)) if window else 0.0
    return [1.0, series[idx]["is_weekend"], series[idx]["is_holiday"],
            float(lag1), float(lag7), float(roll7)]


def metrics(actual, pred):
    n = len(actual)
    mae = sum(abs(a - p) for a, p in zip(actual, pred)) / n if n else 0.0
    rmse = math.sqrt(sum((a - p) ** 2 for a, p in zip(actual, pred)) / n) if n else 0.0
    return mae, rmse


def current_stock(pid, source):
    """商品级当前库存 = 该商品全部 SKU 在各门店库存之和（CSV 模式返回演示值）。"""
    if source == "csv":
        return {1: 98, 2: 55, 3: 20}.get(pid, 0)  # 与 02 基线库存一致
    from dotenv import load_dotenv
    import pyodbc
    load_dotenv(os.path.join(ROOT, ".env"))
    parts = [
        f"DRIVER={{{os.getenv('DB_DRIVER', 'ODBC Driver 18 for SQL Server')}}}",
        f"SERVER={os.getenv('DB_SERVER', r'.\\SQLEXPRESS')}",
        f"DATABASE={os.getenv('DB_NAME', 'CampusCoffee')}",
    ]
    if os.getenv("DB_USER"):
        parts += [f"UID={os.getenv('DB_USER')}", f"PWD={os.getenv('DB_PASSWORD')}"]
    else:
        parts += ["Trusted_Connection=yes"]
    parts += ["Encrypt=yes", "TrustServerCertificate=yes"]
    c = pyodbc.connect(";".join(parts))
    cur = c.cursor()
    cur.execute("""
        SELECT p.product_id, ISNULL(SUM(i.quantity), 0)
        FROM dbo.products p
        JOIN dbo.skus k ON k.product_id = p.product_id
        LEFT JOIN dbo.inventory i ON i.sku_id = k.sku_id
        GROUP BY p.product_id
        HAVING p.product_id = ?;
    """, pid)
    row = cur.fetchone()
    c.close()
    return row[1] if row else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--source", choices=["db", "csv"], default="db")
    ap.add_argument("--evaluate-only", action="store_true",
                    help="只评估测试集，不写库")
    args = ap.parse_args()

    rows = load_rows(args.source)
    eval_lines = []
    summary = []

    for pid, name in PRODUCTS:
        s = series_for(rows, pid)
        # 训练样本：第 8 天起（前 7 天用于构造 lag/rolling 特征），且 ≤ TRAIN_END
        train_idx = [i for i in range(len(s))
                     if i >= 7 and s[i]["sale_date"] <= TRAIN_END]
        X = [features(s, i) for i in train_idx]
        y = [s[i]["quantity"] for i in train_idx]
        model = LinearRegression().fit(X, y)

        # 测试集评估（12-13 ~ 12-26）
        test_idx = [i for i in range(len(s)) if s[i]["sale_date"] >= TEST_START]
        Xt = [features(s, i) for i in test_idx]
        pred_test = model.predict(Xt)
        actual_test = [s[i]["quantity"] for i in test_idx]
        mae, rmse = metrics(actual_test, pred_test)
        for i, p in zip(test_idx, pred_test):
            eval_lines.append([pid, name, s[i]["sale_date"], actual_test[test_idx.index(i)],
                               round(max(0.0, p), 2)])
        summary.append((pid, name, round(mae, 2), round(rmse, 2)))

        # 次日预测（PREDICT_DATE）
        # 次日特征：is_weekend/is_holiday 取 PREDICT_DATE；lag 用全序列尾部
        last_idx = len(s) - 1
        q = [r["quantity"] for r in s]
        lag1 = q[last_idx]
        lag7 = q[last_idx - 6] if last_idx - 6 >= 0 else 0
        window = q[max(0, last_idx - 6):last_idx + 1]
        roll7 = (sum(window) / len(window)) if window else 0.0
        # PREDICT_DATE 的周末/节假日（2026-12-27 为周日，非节假日）
        is_weekend, is_holiday = 1, 0
        if args.source == "db":
            try:
                from dotenv import load_dotenv
                import pyodbc
                load_dotenv(os.path.join(ROOT, ".env"))
                parts = [
                    f"DRIVER={{{os.getenv('DB_DRIVER', 'ODBC Driver 18 for SQL Server')}}}",
                    f"SERVER={os.getenv('DB_SERVER', r'.\\SQLEXPRESS')}",
                    f"DATABASE={os.getenv('DB_NAME', 'CampusCoffee')}",
                ]
                if os.getenv("DB_USER"):
                    parts += [f"UID={os.getenv('DB_USER')}", f"PWD={os.getenv('DB_PASSWORD')}"]
                else:
                    parts += ["Trusted_Connection=yes"]
                parts += ["Encrypt=yes", "TrustServerCertificate=yes"]
                c = pyodbc.connect(";".join(parts))
                cur = c.cursor()
                cur.execute("SELECT is_weekend, is_holiday FROM dbo.sales_calendar WHERE sale_date = ?", PREDICT_DATE)
                row = cur.fetchone()
                c.close()
                if row:
                    is_weekend, is_holiday = int(row[0]), int(row[1])
            except Exception:
                pass
        x_next = [1.0, float(is_weekend), float(is_holiday), float(lag1), float(lag7), float(roll7)]
        pred_next = model.predict([x_next])[0]
        pred_next = max(0.0, pred_next)

        # 补货建议
        stock = current_stock(pid, args.source)
        safety = int(math.ceil(3 * roll7))
        pred_round = int(math.ceil(pred_next))
        suggest = max(0, pred_round + safety - stock)

        summary[-1] = summary[-1] + (pred_next, pred_round, stock, safety, suggest)

    # 输出评估文件
    with open(os.path.join(BASE, "eval_results.csv"), "w", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        w.writerow(["product_id", "product_name", "sale_date", "actual", "predicted"])
        w.writerows(eval_lines)

    print("=== 测试集评估（MAE/RMSE） ===")
    for pid, name, mae, rmse, *_ in summary:
        print(f"  商品 {pid} {name}: MAE={mae}, RMSE={rmse}")
    print("\n=== 次日({PREDICT_DATE})预测与补货建议 ===")
    for pid, name, mae, rmse, pn, pr, st, sf, sg in summary:
        print(f"  商品 {pid} {name}: 预测={pn:.2f} 取整={pr} 当前库存={st} "
              f"安全库存={sf} 建议补货={sg}")

    if args.evaluate_only or args.source == "csv":
        print("\n（--evaluate-only / csv 模式，未写库）")
        return

    # 写库：prediction_run + prediction_result
    from dotenv import load_dotenv
    import pyodbc
    load_dotenv(os.path.join(ROOT, ".env"))
    parts = [
        f"DRIVER={{{os.getenv('DB_DRIVER', 'ODBC Driver 18 for SQL Server')}}}",
        f"SERVER={os.getenv('DB_SERVER', r'.\\SQLEXPRESS')}",
        f"DATABASE={os.getenv('DB_NAME', 'CampusCoffee')}",
    ]
    if os.getenv("DB_USER"):
        parts += [f"UID={os.getenv('DB_USER')}", f"PWD={os.getenv('DB_PASSWORD')}"]
    else:
        parts += ["Trusted_Connection=yes"]
    parts += ["Encrypt=yes", "TrustServerCertificate=yes"]
    c = pyodbc.connect(";".join(parts))
    cur = c.cursor()
    cur.execute(
        "INSERT INTO dbo.prediction_run (predict_date, train_start_date, train_end_date, model_name, status, note) "
        "OUTPUT INSERTED.run_id "
        "VALUES (?, ?, ?, ?, N'成功', ?)",
        PREDICT_DATE, "2026-09-28", TRAIN_END, "LinearRegression(OLS)",
        "第16周线性回归预测：按商品预测次日销量并给出补货建议",
    )
    run_id = cur.fetchone()[0]
    for pid, name, mae, rmse, pn, pr, st, sf, sg in summary:
        cur.execute(
            "INSERT INTO dbo.prediction_result "
            "(run_id, product_id, predicted_quantity, predicted_quantity_rounded, "
            " current_stock, safety_stock, suggested_restock_quantity) "
            "VALUES (?, ?, ?, ?, ?, ?, ?)",
            run_id, pid, pn, pr, st, sf, sg,
        )
    c.commit()
    c.close()
    print(f"\n已写库：prediction_run.run_id={run_id}，及 {len(summary)} 条 prediction_result。")


if __name__ == "__main__":
    main()
