# MoonGraft 配置合并复核指南

[源码变更对比](https://github.com/snozzz/moongraft/compare/ea2d4e18a7b2e48c2a66be0c2f26f910ddf726b4...main) · [持续集成](https://github.com/snozzz/moongraft/actions/workflows/ci.yml) · [回归问题 #9](https://github.com/snozzz/moongraft/issues/9)

## 五分钟复现

从 GitHub 检出源码，使用 MoonBit 和 Node.js 22。从仓库根目录运行以下命令。`./demo.sh` 会创建临时文件，验证正确合并、遗漏修改和 TOML 冲突三种结果，退出时清理临时文件。

```bash
git clone https://github.com/snozzz/moongraft.git
cd moongraft
git rev-parse HEAD
moon version --all
moon check --target all --deny-warn
moon test --deny-warn
./demo.sh
```

`0.4.0` 是当前源码版本。复核时应记录提交号，独立核对所用包的版本。`moon package` 只生成本地发布包。

## 直接检查合并结果

以下复现使用[六份固定输入](../examples/config-merge)，均可查看原文。两个分支分别修改不同的步骤。第一步 `run: |` 下的 `# unit tests` 是脚本文本的一部分，第二步修改构建参数。两处改动在源文件里相邻。

```bash
cli=./scripts/moongraft-cli.sh
d=examples/config-merge
"$cli" merge "$d/base.yml" "$d/left.yml" "$d/right.yml" -o _build/result.yml --json
"$cli" verify-merge "$d/base.yml" "$d/left.yml" "$d/right.yml" _build/result.yml --json
```

两次退出码均应为 `0`。输出包含 `# unit tests on wasm-gc` 和 `moon build --release`，保留步骤顺序。以下命令用右侧文件模拟一个语法正确、却遗漏了左侧修改的合并结果。

```bash
"$cli" validate-config "$d/right.yml"
"$cli" verify-merge "$d/base.yml" "$d/left.yml" "$d/right.yml" "$d/right.yml" --json
```

语法检查返回 `0`，三路复核返回 `1`，`issues` 指向 `$.jobs.build.steps`。`verify-merge` 只读，适合检查人工、Git 或其他工具生成的候选文件。使用 `-p app.yml` 或 `--lang yaml` 可以指定无扩展名临时文件的格式。

### TOML 表定义冲突

`base.toml` 先声明 `[service.http.headers]`。左侧在 `[service]` 下写入 `http.port`，右侧显式声明 `[service.http]`。三份输入分别有效，直接拼接会重复定义表。

```bash
"$cli" merge "$d/base.toml" "$d/left.toml" "$d/right.toml" -o _build/result.toml --json
```

预期退出码为 `1`，`syntax_valid` 为 `false`，结果保留冲突标记。可以整理成以下合法写法，将两个键放在同一个表下，再复核。

```bash
printf '%s\n' '[service.http]' 'port = 8080' 'timeout = 15' \
  '[service.http.headers]' 'enabled = true' > _build/resolved.toml
"$cli" verify-merge "$d/base.toml" "$d/left.toml" "$d/right.toml" _build/resolved.toml --json
```

此时预期退出码为 `0`。删除 `port` 后重试，应返回 `1` 并指向 `$.service.http.port`。文件读取失败或字节不是有效 UTF-8 时，CLI 返回 `2`，不会把替代字符写入 Git 的工作文件。

## 自动验证

使用 Git、Node.js 22、Python 3.11 或更新版本和 PyYAML。独立验证脚本会先增量构建 JS，避免误测旧产物。

```bash
python3 -c "import tomllib, yaml"
python3 scripts/verify_harness.py
```

- 在独立的临时 Git 仓库中使用 `setup` 生成的驱动参数，合并包含空格的文件名，检查 Git 索引、冲突标签、输出内容、错误退出码和人工修复结果。
- 对 YAML 的 `|`、`|-`、`|+`、`>`、`>-`、`>+` 六种写法，覆盖具名和匿名脚本所在的工作流、左右分支交换及同一脚本上的竞争修改，共 36 项。使用 PyYAML 解析完整结果并比较顺序和内容。
- 运行 24 个内置场景及 1,000 轮固定种子的差分检查，涵盖 360 轮 TOML、360 轮 YAML、160 轮 JSON 和 120 轮 MoonBit。配置检查允许显式冲突，另外用固定正例断言能够成功合并。全部 120 份生成的 MoonBit 合并结果都执行 `moon check`。

### TOML 1.0 外部样本

CI 使用 [toml-lang/toml-test](https://github.com/toml-lang/toml-test/tree/96fd088448ec0f4d9f061c730ed7854399c46faf) 的 [MIT 许可](https://github.com/toml-lang/toml-test/blob/96fd088448ec0f4d9f061c730ed7854399c46faf/LICENSE)测试数据。首次运行时单独检出该版本。

```bash
git clone https://github.com/toml-lang/toml-test.git _build/toml-test
git -C _build/toml-test checkout --detach 96fd088448ec0f4d9f061c730ed7854399c46faf
python3 scripts/check_toml_corpus.py _build/toml-test
```

按 `files-toml-1.0.0` 逐个检查 208 个合法和 509 个非法样本。合法文件在三份输入完全相同时必须逐字节不变，非法文本必须返回冲突，非法编码必须在读取阶段失败。此检查只验证接受、拒绝和相同输入合并行为，不逐项比较上游 JSON 中的解码值。

## 12 月变更范围

| 开发记录 | 对应能力 | 复核入口 |
| --- | --- | --- |
| [PR #5](https://github.com/snozzz/moongraft/pull/5) | JSON、TOML、YAML 的语义模型和三路比较 | `src/config_model` |
| [PR #6](https://github.com/snozzz/moongraft/pull/6) | 结构化补丁、跨分支迁移、语义差分 | `src/patch`、`cherry-pick`、`config-diff` |
| [PR #7](https://github.com/snozzz/moongraft/pull/7) 和 [PR #8](https://github.com/snozzz/moongraft/pull/8) | 表定义冲突、日期时间、整数范围、工作流顺序回归 | `moon test` 和差分验证 |
| [Issue #9](https://github.com/snozzz/moongraft/issues/9) | 嵌套脚本、TOML 字符串和编码修复、只读复核、真实 Git 集成测试 | 本文示例及两套独立脚本 |

## 其他固定回归

- `2024-02-29` 和 `2024-02-29 23:59:59.123+05:30` 有效。`2026-02-30`、缺少日期的带时区时间和带垃圾后缀的日期时间均应被拒绝。
- TOML 十进制整数支持 `-9223372036854775808` 至 `9223372036854775807`。越界十进制、十六进制数及非法行尾注释控制字符应被拒绝。
- 同一工作流步骤在两侧被插入不同位置时保留冲突。可确定顺序的新增步骤和已有步骤字段修改应同时保留。
- 对应测试见 [TOML](../src/config_model/toml_parser_regression_test.mbt)、[YAML](../src/config_model/yaml_regression_test.mbt) 和[合并引擎](../src/merger/merger_test.mbt)。

## 支持边界

解析器覆盖常见配置子集。YAML 的标签、复杂键和全部 schema 类型推断未完全实现。PyYAML 对部分标量的解释与 YAML 1.2 不同，外部对照限于所测样本。JSON 与 JSONC 共用允许注释和尾逗号的解析器。三路语义比较关注键、值、文档和序列，无法保证保留所有排版及标量外的注释。遇到无法可靠判断的结果，应保留冲突并人工核对。部署前仍需执行应用自己的 schema 检查和测试。
