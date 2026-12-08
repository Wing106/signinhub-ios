#!/usr/bin/env python3
"""检查注入到 WKWebView 的 JS 是否真的能被解析。

为什么需要这个：WebShell.swift 里用 Swift 多行字符串（\"\"\"）承载注入脚本。
Swift 会**先**处理 `\\n`、`\\"` 这类转义，然后才把结果交给 JS。于是：

    // 注释里写 \\n  ->  Swift 解码成真实换行  ->  JS 注释被截断
    //                                         -> 后半句变成裸代码
    //                                         -> 整段脚本 SyntaxError

这种错误在 Xcode 里完全看不出来（Swift 侧是合法字符串），App 里只表现为
`Script error. 0:0` 且整块面板凭空消失。2026-12-08 就因为注释里一个 `\\n`
让整个「账号管理」面板不渲染。

所以这里按 Swift 的转义规则解码，再交给 node --check 做真语法检查。
"""

import glob
import os
import re
import subprocess
import sys
import tempfile

SOURCES = glob.glob(os.path.join(os.path.dirname(__file__), "..", "SigninHubIOS", "Sources", "*.swift"))
# 只有这个文件里的多行字符串是注入到 WebView 的 JS
TARGETS = [p for p in SOURCES if os.path.basename(p) == "WebShell.swift"]

SIMPLE_ESCAPES = {
    "\\": "\\",
    "n": "\n",
    "t": "\t",
    "r": "\r",
    "0": "\0",
    '"': '"',
    "'": "'",
}


def swift_multiline_decode(text: str) -> str:
    """按 Swift 的规则解码多行字符串内容（够用即可，不处理 \\( ) 插值）。"""
    out = []
    i = 0
    while i < len(text):
        c = text[i]
        if c == "\\" and i + 1 < len(text):
            n = text[i + 1]
            if n in SIMPLE_ESCAPES:
                out.append(SIMPLE_ESCAPES[n])
                i += 2
            else:
                out.append(c)
                i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def strip_common_indent(text: str) -> str:
    """Swift 多行字符串会按结尾定界符的缩进剥离前导空白。"""
    lines = text.split("\n")
    indents = [len(l) - len(l.lstrip(" ")) for l in lines if l.strip()]
    cut = min(indents) if indents else 0
    return "\n".join(l[cut:] if len(l) >= cut else l for l in lines)


def main() -> int:
    if not TARGETS:
        print("没有找到 WebShell.swift，跳过")
        return 0

    node = None
    for candidate in ("node", "nodejs"):
        try:
            subprocess.run([candidate, "--version"], capture_output=True, check=True)
            node = candidate
            break
        except (OSError, subprocess.CalledProcessError):
            continue
    if node is None:
        print("警告：没有 node，无法做注入脚本语法检查，跳过")
        return 0

    failed = 0
    for path in TARGETS:
        src = open(path, encoding="utf-8").read()
        blocks = re.findall(r'"""([\s\S]*?)"""', src)
        for idx, block in enumerate(blocks):
            js = strip_common_indent(swift_multiline_decode(block))
            with tempfile.NamedTemporaryFile("w", suffix=".js", delete=False, encoding="utf-8") as fh:
                fh.write(js)
                tmp = fh.name
            try:
                res = subprocess.run([node, "--check", tmp], capture_output=True, text=True)
                label = f"{os.path.basename(path)} block{idx}"
                if res.returncode == 0:
                    print(f"OK   {label}")
                else:
                    failed += 1
                    print(f"FAIL {label}")
                    print(res.stderr.strip()[:1200])
            finally:
                os.unlink(tmp)

    if failed:
        print(f"\n{failed} 段注入脚本语法不通过：检查 Swift 多行字符串里的 \\n 是否写成了 \\\\n")
        return 1
    print("\n注入脚本语法全部通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
