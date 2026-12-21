#!/usr/bin/env python3
"""
BlinkDive CLI helper for InstaBox GPU machines.
Usage:
    blinkdive pair - XXXX-XXXX
    blinkdive pair XXXX-XXXX
"""
import json
import os
import sys
import urllib.error
import urllib.request

PAIR_ENV = "/data/blinkdive-ai/.pairing.env"
DEFAULT_PORT = int(os.environ.get("BLINKDIVE_PORT", "8000"))


def load_api_key() -> str:
    key = os.environ.get("BLINKDIVE_API_KEY", "").strip()
    if key:
        return key
    if os.path.isfile(PAIR_ENV):
        with open(PAIR_ENV, "r", encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line.startswith("BLINKDIVE_API_KEY="):
                    return line.split("=", 1)[1].strip()
    return ""


def send_decision(port: int, code: str, approve: bool, api_key: str) -> dict:
    url = f"http://127.0.0.1:{port}/pair/approve"
    body = json.dumps({"code": code, "approve": approve}).encode("utf-8")
    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    req = urllib.request.Request(url, data=body, headers=headers, method="POST")
    with urllib.request.urlopen(req, timeout=10) as resp:
        return json.loads(resp.read().decode("utf-8"))


def main() -> int:
    args = [a for a in sys.argv[1:] if a.strip()]
    if len(args) >= 2 and args[0].lower() == "pair":
        code = args[2].strip().upper() if len(args) >= 3 and args[1] == "-" else args[1].strip().upper()
    else:
        print("用法：blinkdive pair - XXXX-XXXX")
        return 2

    if len(code) != 9 or code[4] != "-":
        print(f"授權碼格式錯誤：{code}（正確格式為 XXXX-XXXX）")
        return 2

    api_key = load_api_key()
    print("")
    print("================================================================")
    print("  BlinkDive 裝置安全授權確認")
    print("================================================================")
    print(f"  授權碼：{code}")
    print("  警告：請不要輸入別人的授權碼！")
    print("  授權後，該電腦將可透過加密隧道存取此機器的 GPU 模型與語音服務。")
    print("----------------------------------------------------------------")

    try:
        first = input("【第 1 次確認】確定需要授權此裝置嗎？請輸入 Y（輸入其他任何內容自動取消）：")
    except (EOFError, KeyboardInterrupt):
        first = ""
    if first.strip() != "Y":
        try:
            send_decision(DEFAULT_PORT, code, approve=False, api_key=api_key)
        except Exception:
            pass
        print("已自動取消授權。")
        return 1

    print("")
    print("⚠️  【二次確認】請再次核對：此授權碼是否由你本人電腦上的 BlinkDive 產生？")
    print("    請絕對不要輸入別人發給你的授權碼！")
    try:
        second = input(f"    確定授權碼 {code} 並啟用存取權限嗎？請再次輸入 Y（其他任何輸入自動取消）：")
    except (EOFError, KeyboardInterrupt):
        second = ""
    if second.strip() != "Y":
        try:
            send_decision(DEFAULT_PORT, code, approve=False, api_key=api_key)
        except Exception:
            pass
        print("已自動取消授權。")
        return 1

    try:
        result = send_decision(DEFAULT_PORT, code, approve=True, api_key=api_key)
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", errors="ignore")
        print(f"授權失敗（HTTP {err.code}）：{detail}")
        return 1
    except Exception as err:
        print(f"無法連線至本機 BlinkDive 服務（127.0.0.1:{DEFAULT_PORT}）：{err}")
        return 1

    print("")
    print(f"✓ 已成功授權裝置：{result.get('client_name', 'BlinkDive Desktop')}")
    print(f"  設備指紋：{result.get('server_fingerprint', '')}")
    print("  請回到電腦上的 BlinkDive 查看模型列表與狀態。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
