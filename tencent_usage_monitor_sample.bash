#!/usr/bin/env bash
# Tencent Lighthouse -> PushMe chart (one-shot; no dependencies beyond Python 3).
# Usage: bash tencent_usage_monitor_sample.bash [--init-config | --dry-run | --self-test]
# Read-only CAM actions: monitor:GetMonitorData, lighthouse:DescribeInstancesTrafficPackages
# First run: --init-config creates a local-only credentials file and .gitignore rules.
# Instance and secrets are loaded from config/credentials.env.
set -euo pipefail
# Resolve the config relative to this script, independent of the working directory.
export SELF_SERVER_DEP_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# Secrets: config/credentials.env (local only; ignored by Git).
# Never commit a SecretKey or PushMe key into this script.
command -v python3 >/dev/null || { echo "Python 3 is required." >&2; exit 1; }

exec python3 - "$@" <<'PY'
import argparse
import datetime as dt
import hashlib
import hmac
import json
import math
import os
from pathlib import Path
import re
import stat
import sys
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
from xml.sax.saxutils import escape

UTC = dt.timezone.utc
LOCAL = dt.timezone(dt.timedelta(hours=8))
CONTENT_TYPE = "application/json; charset=utf-8"
PUSH_URL = "https://push.i-i.me/"
SIGNED_HEADERS = "content-type;host;x-tc-action"
PERIOD = 60
LOOKBACK_SECONDS = 600
MAX_SAMPLE_AGE = 300
TIMEOUT_SECONDS = 20
CODEX_TIMER_UNIT = "self-server-codex-report.timer"
CODEX_SERVICE_UNIT = "self-server-codex-report.service"
CODEX_STATUS_TITLE = "Codex 调度状态"
PROJECT_ROOT = Path(os.environ["SELF_SERVER_DEP_ROOT"])
CREDENTIALS_PATH = PROJECT_ROOT / "config" / "credentials.env"
GITIGNORE_RULES = ("/config/credentials.env", "/config/credentials.env.*", "/config/credentials.env~", "!/config/credentials.env.example")
# Defaults are used ONLY to initialize or migrate the local file; runtime reads the file.
CONFIG_DEFAULTS = {
    "TENCENTCLOUD_REGION": "ap-seoul",
    "TENCENTCLOUD_INSTANCE_ID": "lhins-007pd8ji",
    "TENCENTCLOUD_SECRET_ID": "",
    "TENCENTCLOUD_SECRET_KEY": "",
    "PUSHME_KEY": "",
}
CONFIG_KEYS = set(CONFIG_DEFAULTS) | {"TENCENTCLOUD_TOKEN"}
# Keep titles and series labels stable for PushMe chart merging.
METRICS = [
    ("CpuUsage", "CPU使用率", True),
    ("MemUsage", "内存使用率", True),
    ("DiskUsage", "磁盘使用率", True),
    ("LighthouseIntraffic", "公网入带宽", False),
    ("LighthouseOuttraffic", "公网出带宽", False),
]


class MonitorError(Exception):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


HTTP = urllib.request.build_opener(NoRedirect())


def log(level, message):
    stamp = dt.datetime.now(LOCAL).isoformat(timespec="seconds")
    print(f"[{stamp}] [{level}] {message}", flush=True)


def required_env(key):
    value = os.environ.get(key, "").strip()
    if not value:
        raise MonitorError(f"缺少 {key}；请编辑 {CREDENTIALS_PATH}（首次可运行 --init-config）")
    return value


def verify_git_ignore(root=PROJECT_ROOT):
    """Refuse tracked/unignored credentials in an initialized Git worktree."""
    try:
        repo = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"], cwd=root,
            capture_output=True, text=True, check=False
        )
    except FileNotFoundError:
        return  # Git is optional for a standalone deployment.
    if repo.returncode:
        return
    if Path(repo.stdout.strip()).resolve() != root.resolve():
        raise MonitorError("请将本脚本放在 Git 仓库根目录")
    check = subprocess.run(
        ["git", "check-ignore", "-q", "--", "config/credentials.env"],
        cwd=root, capture_output=True, check=False
    )
    if check.returncode != 0:
        raise MonitorError("密钥文件未被 Git 忽略，或已被 Git 跟踪。"
                           "请检查 .gitignore；已跟踪时先取消跟踪（git rm --cached -- config/credentials.env）")


def validate_config_file(stream, path):
    info = os.fstat(stream.fileno())
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise MonitorError(f"密钥文件必须为当前用户所有且权限为 600：{path}；请运行 chmod 600 config/credentials.env")


def parse_config(lines):
    """Read KEY=value without executing shell syntax."""
    values = {}
    for lineno, line in enumerate(lines, 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        if not sep or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            raise MonitorError(f"密钥文件第 {lineno} 行格式错误，应为 KEY=value")
        if key in values:
            raise MonitorError(f"密钥文件第 {lineno} 行存在重复字段：{key}")
        values[key] = value.strip()
    return values


def init_config(root=PROJECT_ROOT):
    """Create/update the ignored 0600 configuration; never overwrite existing values."""
    ignore = root / ".gitignore"
    path = root / "config" / "credentials.env"
    try:
        if ignore.is_symlink():
            raise MonitorError(".gitignore 不能是符号链接")
        existing = ignore.read_text(encoding="utf-8") if ignore.exists() else ""
        missing = [rule for rule in GITIGNORE_RULES if rule not in existing.splitlines()]
        if missing:
            with ignore.open("a", encoding="utf-8") as stream:
                if existing and not existing.endswith("\n"):
                    stream.write("\n")
                stream.write("\n# Local credentials: never commit plaintext secrets\n")
                stream.write("\n".join(missing) + "\n")
        verify_git_ignore(root)
        path.parent.mkdir(parents=True, exist_ok=True)
        try:
            fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        except FileExistsError:
            # Migrate earlier versions by appending ONLY absent keys.
            fd = os.open(path, os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, "r+", encoding="utf-8") as stream:
                validate_config_file(stream, path)
                old_text = stream.read()
                old_values = parse_config(old_text.splitlines())
                missing = {k: v for k, v in CONFIG_DEFAULTS.items() if k not in old_values}
                if missing:
                    stream.seek(0, os.SEEK_END)
                    if old_text and not old_text.endswith("\n"):
                        stream.write("\n")
                    for key, value in missing.items():
                        stream.write(f"{key}={value}\n")
                    log("OK", f"已补齐配置字段：{', '.join(missing)}；原值未修改")
                else:
                    log("INFO", f"已保留现有配置文件：{path}")
        else:
            with os.fdopen(fd, "w", encoding="utf-8") as stream:
                stream.write("# Local service configuration. Raw KEY=value; no quotes.\n")
                for key, value in CONFIG_DEFAULTS.items():
                    stream.write(f"{key}={value}\n")
            log("OK", f"已创建本地配置：{path}（权限 600）")
        log("OK", "已确认／添加 .gitignore 密钥规则。请在 VS Code 中编辑配置文件。")
    except OSError as exc:
        raise MonitorError(f"无法初始化配置：{exc.strerror}") from None


def load_credentials(path=CREDENTIALS_PATH):
    """Read a plain KEY=value file as data, never execute it as shell code."""
    if path == CREDENTIALS_PATH:
        verify_git_ignore()
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return
    except OSError as exc:
        raise MonitorError(f"无法读取密钥文件：{exc.strerror}") from None
    with os.fdopen(fd, "r", encoding="utf-8") as stream:
        validate_config_file(stream, path)
        for key, value in parse_config(stream).items():
            # Allow other services to share the file; load only keys used here.
            if key in CONFIG_KEYS and value:
                os.environ.setdefault(key, value)



def sha256(data):
    return hashlib.sha256(data).hexdigest()


def mac(key, message):
    return hmac.new(key, message.encode("utf-8"), hashlib.sha256).digest()


def canonical_request(host, action, payload):
    canonical_headers = (
        f"content-type:{CONTENT_TYPE}\n"
        f"host:{host}\n"
        f"x-tc-action:{action.lower()}\n"
    )
    return (
        f"POST\n/\n\n{canonical_headers}\n{SIGNED_HEADERS}\n{sha256(payload)}"
    ).encode("utf-8")


def tc3_headers(service, action, version, region, secret_id, secret_key, payload,
                timestamp=None, token=None):
    timestamp = int(time.time()) if timestamp is None else timestamp
    host = f"{service}.tencentcloudapi.com"
    date = dt.datetime.fromtimestamp(timestamp, UTC).strftime("%Y-%m-%d")
    scope = f"{date}/{service}/tc3_request"
    request_hash = sha256(canonical_request(host, action, payload))
    string_to_sign = f"TC3-HMAC-SHA256\n{timestamp}\n{scope}\n{request_hash}"
    signing_key = mac(mac(mac(("TC3" + secret_key).encode(), date), service), "tc3_request")
    signature = mac(signing_key, string_to_sign).hex()
    headers = {
        "Authorization": (
            f"TC3-HMAC-SHA256 Credential={secret_id}/{scope}, "
            f"SignedHeaders={SIGNED_HEADERS}, Signature={signature}"
        ),
        "Content-Type": CONTENT_TYPE,
        "Host": host,
        "X-TC-Action": action,
        "X-TC-Timestamp": str(timestamp),
        "X-TC-Version": version,
        "X-TC-Region": region,
    }
    if token:
        headers["X-TC-Token"] = token
    return headers


def post(url, body, headers):
    request = urllib.request.Request(url, data=body, headers=headers, method="POST")
    try:
        with HTTP.open(request, timeout=TIMEOUT_SECONDS) as response:
            data = response.read(4 * 1024 * 1024 + 1)
        if len(data) > 4 * 1024 * 1024:
            raise MonitorError("HTTP 响应体过大")
        return data.decode("utf-8")
    except urllib.error.HTTPError as exc:
        raise MonitorError(f"HTTP {exc.code}") from None
    except (urllib.error.URLError, TimeoutError, OSError, UnicodeError) as exc:
        raise MonitorError(f"网络或响应异常：{type(exc).__name__}") from None


class Tencent:
    def __init__(self, secret_id, secret_key, region, token=None):
        self.secret_id = secret_id
        self.secret_key = secret_key
        self.region = region
        self.token = token

    def call(self, service, action, version, params):
        payload = json.dumps(params, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        headers = tc3_headers(
            service, action, version, self.region, self.secret_id, self.secret_key,
            payload, token=self.token,
        )
        response = post(f"https://{service}.tencentcloudapi.com/", payload, headers)
        try:
            result = json.loads(response)["Response"]
            if not isinstance(result, dict):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            raise MonitorError(f"{action} 返回了无法解析的响应") from None
        if result.get("Error"):
            error = result["Error"]
            raise MonitorError(
                f"{action}: {error.get('Code', 'UnknownError')} "
                f"(RequestId={result.get('RequestId', 'unknown')})"
            )
        return result


def iso_utc(timestamp):
    return dt.datetime.fromtimestamp(timestamp, UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_datetime(value):
    result = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if result.tzinfo is None:
        raise ValueError("timezone missing")
    return result


def local_time(timestamp):
    return dt.datetime.fromtimestamp(timestamp, LOCAL).strftime("%Y-%m-%d %H:%M:%S")


def latest_point(result, now, percentage):
    points = []
    for series in result.get("DataPoints") or []:
        for timestamp, value in zip(series.get("Timestamps") or [], series.get("Values") or []):
            if isinstance(timestamp, bool) or isinstance(value, bool):
                continue
            try:
                stamp, number = int(timestamp), float(value)
            except (TypeError, ValueError, OverflowError):
                continue
            if not math.isfinite(number) or number < 0 or (percentage and number > 100):
                continue
            if now - MAX_SAMPLE_AGE <= stamp <= now:
                points.append((stamp, number))
    if not points:
        raise MonitorError(f"没有最近 {MAX_SAMPLE_AGE // 60} 分钟内的有效采样")
    return max(points, key=lambda item: item[0])


def query_metric(api, instance_id, metric, percentage, now):
    response = api.call("monitor", "GetMonitorData", "2018-07-24", {
        "Namespace": "QCE/LIGHTHOUSE",
        "MetricName": metric,
        "Instances": [{"Dimensions": [{"Name": "InstanceId", "Value": instance_id}]}],
        "Period": PERIOD,
        "StartTime": iso_utc(now - LOOKBACK_SECONDS),
        "EndTime": iso_utc(now),
    })
    return latest_point(response, now, percentage)


def traffic_info(result, instance_id, now):
    instant = dt.datetime.fromtimestamp(now, UTC)
    packages = []
    for instance in result.get("InstanceTrafficPackageSet") or []:
        if instance.get("InstanceId") != instance_id:
            continue
        for package in instance.get("TrafficPackageSet") or []:
            try:
                start = parse_datetime(package["StartTime"])
                end = parse_datetime(package["EndTime"])
                if not start <= instant < end:
                    continue
                total, used, remaining, overflow = (
                    int(package[key]) for key in (
                        "TrafficPackageTotal", "TrafficUsed",
                        "TrafficPackageRemaining", "TrafficOverflow"
                    )
                )
                if total <= 0 or min(used, remaining, overflow) < 0:
                    raise ValueError
                packages.append((start, end, total, used, remaining, overflow))
            except (KeyError, TypeError, ValueError, OverflowError):
                raise MonitorError("流量包字段无效，不能可靠计算额度") from None
    if not packages:
        raise MonitorError("没有找到当前有效的流量包（可能为不限流量套餐）")
    return {
        "total": sum(p[2] for p in packages),
        "used": sum(p[3] for p in packages),
        "remaining": sum(p[4] for p in packages),
        "overflow": sum(p[5] for p in packages),
        "end": min(p[1] for p in packages).timestamp(),
        "count": len(packages),
    }


def query_traffic(api, instance_id, now):
    response = api.call("lighthouse", "DescribeInstancesTrafficPackages", "2020-03-24",
                        {"InstanceIds": [instance_id]})
    return traffic_info(response, instance_id, now)


def pie_content(percentage):
    # Limit only the chart, not the underlying traffic statistics.
    used = round(max(0.0, min(100.0, percentage)), 8)
    remaining = round(100.0 - used, 8)

    def fmt(number):
        return f"{number:.8f}".rstrip("0").rstrip(".") or "0"

    return f"pie|2::{fmt(used)}|已用,{fmt(remaining)}|剩余"


def push(key, title, kind, content):
    body = urllib.parse.urlencode({
        "push_key": key, "title": title, "type": kind, "content": content
    }).encode("utf-8")
    response = post(PUSH_URL, body, {"Content-Type": "application/x-www-form-urlencoded"})
    # The public PushMe API returns 'success' as plain text.
    if response.strip().lower() != "success":
        raise MonitorError("PushMe 未返回 success，请检查推送密钥或服务状态")


def format_bytes(value):
    # Tencent returns bytes; display binary units explicitly.
    return f"{value / 1024**3:.3f} GiB"


def systemd_unit_state(unit):
    """Query local user-level systemd properties without changing service state."""
    # Do not propagate credentials loaded by the monitor into systemctl.
    env = {key: os.environ[key] for key in (
        "PATH", "HOME", "USER", "LOGNAME", "XDG_RUNTIME_DIR",
        "DBUS_SESSION_BUS_ADDRESS", "LANG", "LC_ALL",
    ) if key in os.environ}
    try:
        result = subprocess.run(
            ["/usr/bin/systemctl", "--user", "show", "--no-pager",
             "--property=LoadState", "--property=ActiveState",
             "--property=SubState", "--property=UnitFileState", unit],
            env=env, capture_output=True, text=True, timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired, UnicodeError):
        return None
    props = {}
    for line in result.stdout.splitlines():
        key, sep, value = line.partition("=")
        if sep:
            props[key] = value
    if props.get("LoadState") == "not-found":
        return props
    if result.returncode != 0 or not props.get("LoadState") or not props.get("ActiveState"):
        return None
    return props


def format_codex_scheduler(timer, service):
    if timer is None:
        scheduling = "状态未知"
    elif timer.get("LoadState") == "not-found":
        scheduling = "未安装"
    elif timer.get("LoadState") != "loaded" or timer.get("ActiveState") == "failed":
        scheduling = "异常"
    elif timer.get("ActiveState") == "active":
        scheduling = "已开启"
        if timer.get("SubState") == "elapsed":
            scheduling = "异常（无待触发时刻）"
        if timer.get("UnitFileState") in ("disabled", "enabled-runtime"):
            scheduling += "（未设永久开机自启）"
    elif timer.get("ActiveState") == "inactive":
        scheduling = "已关闭"
    elif timer.get("ActiveState") in ("activating", "deactivating", "reloading"):
        scheduling = "状态切换中"
    else:
        scheduling = "状态未知"

    if service is None:
        execution = "状态未知"
    elif service.get("LoadState") == "not-found":
        execution = "未安装"
    elif service.get("LoadState") != "loaded":
        execution = "异常"
    elif service.get("ActiveState") in ("activating", "active", "reloading"):
        # Type=oneshot is normally activating throughout a report run.
        execution = "执行中"
    elif service.get("ActiveState") == "deactivating":
        execution = "停止中"
    elif service.get("ActiveState") == "inactive":
        execution = "空闲"
    elif service.get("ActiveState") == "failed":
        execution = "执行失败"
    else:
        execution = "状态未知"
    return f"{scheduling} | 当前报告任务：{execution}"


def query_codex_scheduler():
    return format_codex_scheduler(
        systemd_unit_state(CODEX_TIMER_UNIT),
        systemd_unit_state(CODEX_SERVICE_UNIT),
    )


def codex_status_svg(status):
    """A fixed-title, text-only SVG data card: actual color and bold text."""
    scheduling, _, execution = status.partition(" | 当前报告任务：")
    execution = execution or "状态未知"
    primary, sep, detail = scheduling.partition("（")
    detail = (sep + detail) if sep else ""
    color = "#15803d" if primary == "已开启" else "#b91c1c"
    height = 120 if detail else 96
    # Coil's SVG decoder uses the supplied original size. Use a 3x canvas
    # for legibility on high-density Android screens; no chart/webview needed.
    detail_line = (
        f'<text x="180" y="72" text-anchor="middle" font-size="15" fill="#475569">{escape(detail)}</text>'
        if detail else ""
    )
    execution_y = 101 if detail else 77
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="1080" height="{height * 3}" viewBox="0 0 360 {height}">'
        f'<rect width="360" height="{height}" rx="8" fill="#ffffff"/>'
        f'<text x="180" y="43" text-anchor="middle" font-family="sans-serif" font-size="30" font-weight="bold" fill="{color}">{escape(primary)}</text>'
        + detail_line
        + f'<text x="180" y="{execution_y}" text-anchor="middle" font-family="sans-serif" font-size="17" fill="#475569">报告任务：{escape(execution)}</text>'
        + '</svg>'
    )


def report(now, region, instance_id, metric_data, traffic, errors):
    lines = [
        f"获取时间：{local_time(now)} (UTC+8)",
        f"地域：{region}",
        f"实例：{instance_id}",
        "",
        "### 当前使用率",
    ]
    for metric, title, percentage in METRICS:
        if metric not in metric_data:
            lines.append(f"- {title}：获取失败")
            continue
        stamp, number = metric_data[metric]
        value = f"{number:.3f}%" if percentage else f"{number * 8:.3f} Mbps"
        lines.append(f"- {title}：{value}（{local_time(stamp)[11:]}）")
    lines.extend(["", "### 流量包"])
    if traffic:
        percentage = traffic["used"] / traffic["total"] * 100
        lines.extend([
            f"- 使用比例：{percentage:.6f}%",
            f"- 已用：{format_bytes(traffic['used'])}",
            f"- 总额度：{format_bytes(traffic['total'])}",
            f"- 剩余：{format_bytes(traffic['remaining'])}",
            f"- 超额：{format_bytes(traffic['overflow'])}",
            f"- 最近到期：{local_time(traffic['end'])} (UTC+8)",
            f"- 有效流量包数：{traffic['count']}",
        ])
    else:
        lines.append("- 获取失败，未更新流量饼图。")
    if errors:
        lines.extend(["", "### 本次异常（对应的图表不更新）"])
        lines.extend(f"- {message}" for message in errors)
    lines.extend(["", "数据源：腾讯云可观测平台 / Lighthouse API；非瞬时本机读数。"])
    return "\n".join(lines)


def self_test():
    # Tencent's published TC3 example: check canonical request hash and signature.
    example_payload = json.dumps({
        "Limit": 1, "Filters": [{"Values": ["未命名"], "Name": "instance-name"}]
    }).encode()
    assert sha256(example_payload) == (
        "35e9c5b0e3ae67532d3c9f17ead6c90222632e5b1ff7f6e89887f1398934f064"
    )
    hashed = sha256(canonical_request("cvm.tencentcloudapi.com", "DescribeInstances", example_payload))
    assert hashed == "7019a55be8395899b900fb5564e4200d984910f34794a27cb3fb7d10ff6a1e84"
    scope = "2019-02-25/cvm/tc3_request"
    signed = mac(bytes.fromhex(
        "b596b923aad85185e2d1f6659d2a062e0a86731226e021e61bfe06f7ed05f5af"
    ), f"TC3-HMAC-SHA256\n1551113065\n{scope}\n{hashed}").hex()
    assert signed == "10b1a37a7301a02ca19a647ad722d5e43b4b3cff309d421d85b46093f6ab6c4f"

    assert pie_content(1.18) == "pie|2::1.18|已用,98.82|剩余"
    assert pie_content(0.0006) == "pie|2::0.0006|已用,99.9994|剩余"
    assert pie_content(102) == "pie|2::100|已用,0|剩余"
    assert pie_content(0) == "pie|2::0|已用,100|剩余"
    now = 1800000000
    fixture = {"DataPoints": [{"Timestamps": [now - 50, now - 20, now - 10],
                               "Values": [1.5, None, 101]}]}
    assert latest_point(fixture, now, True) == (now - 50, 1.5)
    try:
        latest_point({"DataPoints": [{"Timestamps": [now - 301], "Values": [0]}]}, now, True)
    except MonitorError:
        pass
    else:
        raise AssertionError("stale sample accepted")
    pkg = {"StartTime": iso_utc(now - 100), "EndTime": iso_utc(now + 100),
           "TrafficPackageTotal": 10000, "TrafficUsed": 3000,
           "TrafficPackageRemaining": 7000, "TrafficOverflow": 0}
    expired = dict(pkg, EndTime=iso_utc(now - 1))
    result = traffic_info({"InstanceTrafficPackageSet": [
        {"InstanceId": "lhins-test", "TrafficPackageSet": [pkg, expired]}
    ]}, "lhins-test", now)
    assert result["used"] == 3000 and result["count"] == 1
    timer = {"LoadState": "loaded", "ActiveState": "active",
             "SubState": "waiting", "UnitFileState": "enabled"}
    assert format_codex_scheduler(timer, {"LoadState": "loaded", "ActiveState": "inactive"}) == "已开启 | 当前报告任务：空闲"
    assert format_codex_scheduler(timer, {"LoadState": "loaded", "ActiveState": "activating"}) == "已开启 | 当前报告任务：执行中"
    assert format_codex_scheduler({"LoadState": "loaded", "ActiveState": "inactive"}, {"LoadState": "loaded", "ActiveState": "failed"}) == "已关闭 | 当前报告任务：执行失败"
    assert format_codex_scheduler({"LoadState": "not-found"}, {"LoadState": "not-found"}) == "未安装 | 当前报告任务：未安装"
    assert format_codex_scheduler(None, None) == "状态未知 | 当前报告任务：状态未知"
    green = codex_status_svg("已开启 | 当前报告任务：空闲")
    assert 'font-weight="bold" fill="#15803d">已开启' in green
    for bad in ("已关闭", "未安装", "异常", "状态未知", "状态切换中"):
        red = codex_status_svg(f"{bad} | 当前报告任务：空闲")
        assert f'font-weight="bold" fill="#b91c1c">{bad}' in red
    assert 'fill="#b91c1c">异常' in codex_status_svg("异常（无待触发时刻） | 当前报告任务：空闲")
    detail = report(now, "ap-seoul", "lhins-test", {}, None, [])
    assert "Codex 调度" not in detail
    from xml.etree import ElementTree as ET
    ET.fromstring(green)
    ET.fromstring(red)
    ET.fromstring(codex_status_svg("已开启（未设永久开机自启） | 当前报告任务：执行中"))
    log("OK", "TC3 签名、饼图格式、采样新鲜度、流量包解析、Codex 调度状态离线测试通过")


def main():
    parser = argparse.ArgumentParser(
        prog="tencent_usage_monitor_sample.bash",
        description="One-shot Tencent Lighthouse resource monitoring -> PushMe charts."
    )
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--init-config", "--configure", dest="init_config", action="store_true", help="初始化或补齐本地配置及 Git 忽略规则，不覆盖已有值，不联网")
    modes.add_argument("--dry-run", action="store_true", help="查询真实腾讯云数据，但不发送 PushMe")
    modes.add_argument("--self-test", action="store_true", help="离线测试，不需要密钥或网络")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    if args.init_config:
        init_config()
        return 0

    load_credentials()
    region = required_env("TENCENTCLOUD_REGION")
    instance_id = required_env("TENCENTCLOUD_INSTANCE_ID")
    if not re.fullmatch(r"[a-z0-9-]+", region) or not re.fullmatch(r"lhins-[A-Za-z0-9]+", instance_id):
        raise MonitorError("地域或轻量服务器实例 ID 格式不正确")
    api = Tencent(
        required_env("TENCENTCLOUD_SECRET_ID"),
        required_env("TENCENTCLOUD_SECRET_KEY"),
        region, os.environ.get("TENCENTCLOUD_TOKEN") or None,
    )
    push_key = None if args.dry_run else required_env("PUSHME_KEY")

    now = int(time.time())
    metric_data, errors, charts = {}, [], []
    traffic = None
    log("INFO", f"查询 {region}/{instance_id} 的当前监控数据")
    for metric, title, percentage in METRICS:
        try:
            stamp, number = query_metric(api, instance_id, metric, percentage, now)
            metric_data[metric] = (stamp, number)
            if percentage:
                charts.append((title, pie_content(number)))
            log("OK", f"{title}: {number:.6f} {'%' if percentage else 'MB/s'}")
        except MonitorError as exc:
            msg = f"{title}：{exc}"
            errors.append(msg)
            log("WARN", msg)

    try:
        traffic = query_traffic(api, instance_id, now)
        percentage = traffic["used"] / traffic["total"] * 100
        charts.append(("流量包使用率", pie_content(percentage)))
        log("OK", f"流量包使用率: {percentage:.8f}%")
    except MonitorError as exc:
        msg = f"流量包：{exc}"
        errors.append(msg)
        log("WARN", msg)

    if args.dry_run:
        codex_status = query_codex_scheduler()
        log("INFO", f"Codex 调度：{codex_status}")
        print("\n" + report(now, region, instance_id, metric_data, traffic, errors))
        print(f"[DRY-RUN] {CODEX_STATUS_TITLE} (svg): {codex_status}")
        for title, content in charts:
            print(f"[DRY-RUN] {title}: {content}")
        return int(bool(errors))

    # Preserve the previous card if a metric failed; never substitute a synthetic 0.
    for title, content in charts:
        try:
            push(push_key, title, "chart", content)
            log("OK", f"已发送：{title}")
        except MonitorError as exc:
            msg = f"{title} 推送失败：{exc}"
            errors.append(msg)
            log("ERROR", msg)

    try:
        push(push_key, "腾讯云资源详情", "markdata",
             report(now, region, instance_id, metric_data, traffic, errors))
        log("OK", "已发送：腾讯云资源详情")
    except MonitorError as exc:
        errors.append(str(exc))
        log("ERROR", f"资源详情推送失败：{exc}")

    # Dedicated status card, independent of Tencent Cloud resource details.
    codex_status = query_codex_scheduler()
    log("INFO", f"Codex 调度：{codex_status}")
    try:
        push(push_key, CODEX_STATUS_TITLE, "svg", codex_status_svg(codex_status))
        log("OK", f"已发送：{CODEX_STATUS_TITLE}")
    except MonitorError as exc:
        errors.append(f"Codex 调度状态推送失败：{exc}")
        log("ERROR", f"Codex 调度状态推送失败：{exc}")

    log("WARN" if errors else "OK", "本次运行结束（存在异常）" if errors else "本次运行完成")
    return int(bool(errors))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (MonitorError, KeyboardInterrupt) as exc:
        log("ERROR", str(exc) or "用户取消")
        sys.exit(1)
PY
