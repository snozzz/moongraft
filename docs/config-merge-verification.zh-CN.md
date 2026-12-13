# 配置合并技术复核指南

本文提供一套从干净 checkout 可重复执行的配置合并技术复核。重点是两条安全性质：合并结果必须是有效 TOML，YAML 的修改不能在命令返回成功时静默丢失。

复核源码时先记录 `git rev-parse HEAD`，不要把 registry 包自动当作同一份源码。若要复核已发布模块，只有在 `0.3.1` 已出现在 registry 后才执行 `moon add snozzz/moongraft@0.3.1`，并记录 MoonBit 实际解析到的版本。

## 准备环境

需要 MoonBit 工具链、Node.js 和 Python 3.11 或更新版本，并且 Python 能导入 `tomllib` 与 PyYAML：

```bash
git rev-parse HEAD
python3 -c "import tomllib, yaml; print('Python TOML/YAML parsers ready')"
moon check --target all --deny-warn
moon test --deny-warn
moon build --target js --release
```

浏览器 workbench 另外需要生成 bundle：

```bash
cp _build/js/release/build/cmd/main/main.js web/moongraft.bundle.js
```

`scripts/moongraft-cli.sh` 和 `scripts/verify_harness.py` 在找不到 `_build/js/release/build/cmd/main/main.js` 时会尝试调用 `moon build`。没有 MoonBit、Node 或 PyYAML 时，不能把脚本未运行记作通过。

## 一键复核 TOML 与 YAML

直接运行已有的独立 harness：

```bash
python3 scripts/verify_harness.py
```

该脚本在 Python 临时目录中写入输入文件，并使用 `tomllib` 与拒绝重复键的 PyYAML loader 检查完整解析树。每个固定例子都断言退出码和冲突标记，不靠打印结果判断：

- TOML dotted namespace 的三个输入分别有效，但合并会形成重复表头，预期 `rc=1` 且保留 `<<<<<<<`、`|||||||`、`=======`、`>>>>>>>` 标记。
- TOML 无日期的 `23:59:59.123+05:30` 预期无效并返回 `1`。
- TOML 完整的 `2024-02-29 23:59:59.123+05:30` 预期有效并返回 `0`。
- YAML 正例比较完整的 `jobs.build` 映射、`env` 字段和有序 `steps`，预期 `rc=0`，保留 checkout、带 timeout 的 test 和 package 三个步骤及两侧环境变量。
- YAML 序列顺序无法安全推断时预期 `rc=1` 和冲突标记；workflow 回归还覆盖两侧在不同位置插入同一个 `lint` 步骤，防止旧版返回 `0` 并重复输出。

## 关键回归边界

当前 MoonBit 回归测试还覆盖以下边界：

- `2024-02-29` 有效，`2026-02-30` 无效。
- 完整日期加时区的 datetime 有效，缺少日期的带时区时间、`29:00:00junk` 和带垃圾后缀的 datetime 无效。
- `9223372036854775807` 与 `-9223372036854775808` 有效，超出 Int64 范围的十进制和十六进制整数无效。
- YAML 重复键由严格 loader 拒绝，序列元素的顺序和字段修改不能静默丢失。

## 独立回归入口

完整检查命令为：

```bash
moon test --deny-warn
python3 scripts/verify_harness.py
```

回归测试位于 `src/config_model/toml_parser_regression_test.mbt`、`src/config_model/yaml_regression_test.mbt`、`src/lang/yaml_cst_regression_test.mbt` 以及配置合并相关测试文件。`verify_harness.py` 还会运行 24 个内置场景、外部解析器检查和随机试验。

## 支持边界

MoonGraft 负责结构化合并和配置语法/三路保全门禁。它不会替代 MoonBit 编译器、YAML schema 校验器、TOML 应用语义检查或部署系统测试。无法安全判断的配置变更可以保留冲突，调用方必须处理非零退出状态。
