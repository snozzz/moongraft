# 配置合并技术复核指南

本文记录 `moongraft` 对配置合并退回意见的复核方法。重点是两条验收风险：合并结果必须是有效 TOML，YAML 的修改不能在命令返回成功时静默丢失。

本文针对一个明确的 Git checkout 编写。复核源码时请记录 `git rev-parse HEAD`，不要把 registry 包自动当作同一份源码。若要复核已发布模块，只有在 `0.3.1` 已出现在 registry 后才执行 `moon add snozzz/moongraft@0.3.1`，并记录 MoonBit 实际解析到的版本。

## 准备环境

需要 MoonBit 工具链、Node.js 和 Python 3.11 或更新版本。Python 复核使用标准库 `tomllib`，YAML 复核使用 PyYAML。源码复核先从仓库根目录执行：

```bash
git rev-parse HEAD
```

然后执行：

```bash
moon check --target all --deny-warn
moon test --deny-warn
moon build --target js --release
cp _build/js/release/build/cmd/main/main.js web/moongraft.bundle.js
```

如果只运行 MoonBit 回归测试而没有构建 JavaScript CLI，可以跳过最后两行。`scripts/moongraft-cli.sh` 在找不到 bundle 时会尝试调用 `moon build`。

## TOML 命名空间重开

下面的三个文件表示一个共同祖先和两个分别有效的分支：

```bash
cat > /tmp/moongraft-base.toml <<'EOF'
[a.b.c]
x = 1
EOF

cat > /tmp/moongraft-left.toml <<'EOF'
[a.b.c]
x = 1
[a]
b.d = 2
EOF

cat > /tmp/moongraft-right.toml <<'EOF'
[a.b.c]
x = 1
[a]
[a.b]
e = 3
EOF
```

先确认每个分支本身都能被 Python 的 TOML 解析器读取：

```bash
python3 - <<'PY'
from pathlib import Path
import tomllib
for name in ("base", "left", "right"):
    with Path(f"/tmp/moongraft-{name}.toml").open("rb") as f:
        print(name, tomllib.load(f))
PY
```

复核三路合并：

```bash
set +e
./scripts/moongraft-cli.sh merge \
  /tmp/moongraft-base.toml \
  /tmp/moongraft-left.toml \
  /tmp/moongraft-right.toml \
  -p config.toml -o /tmp/moongraft-merged.toml
rc=$?
set -e
printf 'merge exit=%s\n' "$rc"
if test "$rc" -eq 0; then
    if grep -n '<<<<<<<\|=======\|>>>>>>>' /tmp/moongraft-merged.toml; then
        echo 'unexpected conflict markers in a clean result'
        exit 1
    fi
    python3 - <<'PY'
from pathlib import Path
import tomllib
with Path('/tmp/moongraft-merged.toml').open('rb') as f:
    print(tomllib.load(f))
PY
else
    grep -n '<<<<<<<\|=======\|>>>>>>>' /tmp/moongraft-merged.toml || true
fi
```

只有在结果确实无冲突且保留两边修改时才应返回 `0`。三个输入分别有效，但把两边的命名空间操作直接拼在一起会形成非法 TOML：`[a.b]` 在 `b.d` 通过 dotted key 使用后又被表头重新声明。修复后的安全行为是返回非零状态并保留冲突标记。当前 MoonBit 回归测试还覆盖了以下边界：

- `2024-02-29` 有效，`2026-02-30` 无效。
- `23:59:59.123+05:30` 有效，`29:00:00junk` 和带垃圾后缀的 datetime 无效。
- `9223372036854775807` 与 `-9223372036854775808` 有效，超出 Int64 范围的十进制和十六进制整数无效。

可直接验证一个坏文件：

```bash
printf 'value = 2026-02-30\n' > /tmp/moongraft-bad.toml
set +e
./scripts/moongraft-cli.sh validate-config /tmp/moongraft-bad.toml
printf 'validate exit=%s\n' "$?"
set -e
```

## YAML 序列顺序和修改保全

该场景同时改变序列顺序和两个不同元素的值。序列元素的相对顺序属于 YAML 数据，不能只按 `name` 映射后丢弃：

```bash
cat > /tmp/moongraft-base.yaml <<'EOF'
items:
  - name: a
    value: 1
  - name: b
    value: 2
EOF

cat > /tmp/moongraft-left.yaml <<'EOF'
items:
  - name: b
    value: 2
  - name: a
    value: 10
EOF

cat > /tmp/moongraft-right.yaml <<'EOF'
items:
  - name: a
    value: 1
  - name: b
    value: 20
EOF
```

执行合并并检查状态：

```bash
set +e
./scripts/moongraft-cli.sh merge \
  /tmp/moongraft-base.yaml \
  /tmp/moongraft-left.yaml \
  /tmp/moongraft-right.yaml \
  -p config.yaml -o /tmp/moongraft-merged.yaml
rc=$?
set -e
printf 'merge exit=%s\n' "$rc"
```

合并若为 clean，输出应保留 `b` 在 `a` 前、`a.value: 10` 和 `b.value: 20`。实现认为顺序或插入点无法安全推断时，返回非零状态并留下冲突标记也符合安全行为。不能返回 `0` 同时丢掉顺序或任意一个修改。

重复键也必须拒绝：

```bash
printf 'server:\n  port: 8080\n  "port": 9090\n' > /tmp/moongraft-duplicate.yaml
set +e
./scripts/moongraft-cli.sh validate-config /tmp/moongraft-duplicate.yaml
printf 'validate exit=%s\n' "$?"
set -e
```

## 独立回归入口

本次新增和调整的 MoonBit 回归测试位于 `src/config_model/toml_parser_regression_test.mbt` 以及配置合并相关测试文件。完整检查命令为：

```bash
moon test --deny-warn
python3 scripts/verify_harness.py
```

`verify_harness.py` 会用 `tomllib` 和拒绝重复键的 PyYAML loader 检查 clean 输出，并检查冲突结果的退出码和标记。脚本依赖当前 checkout 构建出的 JavaScript bundle。没有 MoonBit、Node 或 bundle 时，不能把脚本未运行记作通过。

## 支持边界

MoonGraft 负责结构化合并和配置语法/三路保全门禁。它不会替代 MoonBit 编译器、YAML schema 校验器、TOML 应用语义检查或部署系统测试。无法安全判断的配置变更可以保留冲突，调用方必须处理非零退出状态。
