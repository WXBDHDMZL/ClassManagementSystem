# 内置 excel 4.0.6（打补丁）

## 为什么要内置

`excel` 4.0.6（pub.dev 上的最新版，2026-07 之后未再发版）把依赖钉死了：

```yaml
archive: ^3.6.1        # 挡住 archive 4.x
xml: ">=5.0.0 <7.0.0"  # 挡住 xml 7.x
```

本项目需要 `archive ^4.7.1` 与 `xml ^7.1.0`（3.x 系列已停止维护，4.x 才有
zip64/安全修复），而 pub 不允许覆盖传递依赖的约束，因此把 excel 以 path 依赖
方式内置，只做**最小 API 适配补丁**，业务代码零改动。

## 改了什么（仅 3 处，全部是 archive / collection 4.x 的 API 改名）

| 文件 | 上游 4.0.6 | 本仓库 |
| --- | --- | --- |
| `lib/src/excel.dart`（`Excel.decodeBuffer`） | `ZipDecoder().decodeBuffer(input)` | `ZipDecoder().decodeStream(input)`（archive 4 移除 `decodeBuffer`） |
| `lib/src/utilities/archive.dart`（zip 克隆） | `var content = file.content as Uint8List;` + `..compress = bool` | `var content = file.content;`（archive 4 的 `content` 已是 `Uint8List` 别名）+ `..compression = CompressionType.none / CompressionType.deflate` |
| `lib/src/save/save_file.dart`（自定义数字格式排序） | `.whereNotNull()` | `.nonNulls`（collection 1.19 起弃用该扩展） |

`pubspec.yaml` 同步改为 `archive: ^4.7.1`、`xml: ^7.1.0`；`name`/`version`
沿用上游（`excel 4.0.6`），便于对照审阅。

## 验证

- 该包 `dart analyze`：0 error。
- 上游自带的 33 个测试：在临时副本（含上游 `test/` 与 `dev_dependencies`）
  中 `dart test` **33/33 通过**。本仓库只保留 `lib/` 与元数据，不含上游
  `test/`、`example/`（它们依赖 web 环境与示例资源，且不属于本项目测试面）。
- 本项目侧：`test/excel_export_test.dart`、`test/import_service*`、
  `test/transfer_service*` 等 10 个测试文件覆盖导出与解析路径，随全量
  `flutter test` 一起跑。

## 许可证

上游为 MIT（见同目录 `LICENSE`，版权归 justkawal 等贡献者）。本项目以
AGPL-3.0-only 发布；MIT 代码可被再分发与并入 AGPL 工程，前提是保留原始
版权与许可声明——本目录原样保留上游 `LICENSE` 与 `CHANGELOG.md`。

## 什么时候可以删掉

`excel` 上游发布同时支持 `archive >=4` 与 `xml >=7` 的版本后，改回
`excel: ^x.y.z` 并删除本目录即可；本项目的 `package:excel/excel.dart`
导入点无需改动。