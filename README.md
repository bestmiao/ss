```bash
if ! command -v curl >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then apt-get update && apt-get install -y curl
  elif command -v apk >/dev/null 2>&1; then apk add --no-cache curl bash
  elif command -v dnf >/dev/null 2>&1; then dnf install -y curl
  elif command -v yum >/dev/null 2>&1; then yum install -y curl
  else echo "找不到包管理器，请先手动安装 curl" >&2; exit 1; fi
fi
if ! command -v bash >/dev/null 2>&1; then
  if command -v apk >/dev/null 2>&1; then apk add --no-cache bash
  elif command -v apt-get >/dev/null 2>&1; then apt-get update && apt-get install -y bash
  elif command -v dnf >/dev/null 2>&1; then dnf install -y bash
  elif command -v yum >/dev/null 2>&1; then yum install -y bash
  else echo "bash 未安装，请先手动安装 bash" >&2; exit 1; fi
fi
command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || { echo "curl 和 wget 都没有且装不上，请先手动安装 curl" >&2; exit 1; }
command -v bash >/dev/null 2>&1 || { echo "bash 未安装且装不上，请先手动安装 bash" >&2; exit 1; }
tmp="$(mktemp)"
if command -v curl >/dev/null 2>&1; then curl -fsSL https://raw.githubusercontent.com/bestmiao/ss/main/install.sh -o "$tmp" || { echo "下载安装脚本失败" >&2; exit 1; }
else wget -qO "$tmp" https://raw.githubusercontent.com/bestmiao/ss/main/install.sh || { echo "下载安装脚本失败" >&2; exit 1; }; fi
bash "$tmp"
rm -f "$tmp"
```
