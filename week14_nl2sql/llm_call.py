# -*- coding: utf-8 -*-
"""
week14_nl2sql / llm_call.py —— 第 14 周 自然语言转 SQL 调用脚本

作用：把 questions.md 里的 12—15 个自然语言问题，用给定的提示模板
      （初版 prompt_v1.md 或优化版 prompt_v2.md）提交给 LLM，
      将每题的 SQL 汇总写入 sql_round1.sql / sql_round2.sql。

运行配置（环境变量）：
  LLM_API_KEY   必填，LLM 接口密钥
  LLM_BASE_URL  接口地址，默认 https://api.openai.com/v1
  LLM_MODEL     模型名，默认 gpt-4o-mini
  兼容任何 OpenAI Chat Completions 风格的接口（OpenAI / DeepSeek / Moonshot / 本地 Ollama 等）。

用法：
  python week14_nl2sql/llm_call.py --round 1     # 用 prompt_v1 生成 sql_round1.sql
  python week14_nl2sql/llm_call.py --round 2     # 用 prompt_v2 生成 sql_round2.sql

依赖：仅标准库（urllib），无需额外安装。
"""

import argparse
import json
import os
import re
import urllib.request
import urllib.error

BASE = os.path.dirname(os.path.abspath(__file__))
SCHEMA_FILE = os.path.join(BASE, "schema_context.md")
QUESTIONS_FILE = os.path.join(BASE, "questions.md")


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def load_questions():
    """从 questions.md 表格中抽取问题文本（第二列，形如 | Q1 | 问题 | ... |）。"""
    text = read(QUESTIONS_FILE)
    qs = []
    for line in text.splitlines():
        m = re.match(r"^\|\s*(Q\d+)\s*\|\s*([^|]+?)\s*\|", line)
        if m:
            qs.append((m.group(1), m.group(2).strip()))
    return qs


def call_llm(base_url, api_key, model, system, user):
    url = base_url.rstrip("/") + "/chat/completions"
    payload = {
        "model": model,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
        "temperature": 0,
    }
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": "Bearer " + api_key,
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    return data["choices"][0]["message"]["content"].strip()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--round", type=int, choices=[1, 2], default=1)
    args = ap.parse_args()

    api_key = os.getenv("LLM_API_KEY", "")
    base_url = os.getenv("LLM_BASE_URL", "https://api.openai.com/v1")
    model = os.getenv("LLM_MODEL", "gpt-4o-mini")
    if not api_key:
        raise SystemExit("请先设置环境变量 LLM_API_KEY")

    prompt_file = os.path.join(BASE, "prompt_v1.md" if args.round == 1 else "prompt_v2.md")
    out_file = os.path.join(BASE, "sql_round%d.sql" % args.round)

    template = read(prompt_file)
    schema = read(SCHEMA_FILE)
    # 模式上下文只作为参考说明，随系统提示一并交给模型；模板中已含精简结构。
    system = (
        "你是数据库查询助手，只生成 SQL Server 查询语句，不生成 DML/DDL，"
        "字段必须来自用户提供的模式，不编造表名或字段名。\n\n"
        "【完整模式上下文】\n" + schema
    )
    questions = load_questions()

    parts = [
        "-- 第 14 周 自然语言转 SQL：第 %d 轮生成结果" % args.round,
        "-- 由 llm_call.py 调用 LLM 生成，模型=%s，提示模板=%s" % (model, os.path.basename(prompt_file)),
        "",
    ]
    for qid, q in questions:
        user = template.replace("{question}", q)
        try:
            sql = call_llm(base_url, api_key, model, system, user)
        except (urllib.error.URLError, urllib.error.HTTPError, KeyError) as e:
            sql = "-- 调用失败：%s" % e
        parts.append("/* ---------- %s：%s ---------- */" % (qid, q))
        parts.append(sql.strip())
        parts.append("")
        print("[%s] done: %s" % (qid, q))

    with open(out_file, "w", encoding="utf-8") as f:
        f.write("\n".join(parts))
    print("已写入", out_file)


if __name__ == "__main__":
    main()
