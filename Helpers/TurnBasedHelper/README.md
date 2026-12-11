# `sidelamp-turnbased-helper`

独立的纯内存单工 / LES 专才常驻 Helper，静态链接 `llama.cpp-omni`（`7bee433` / `tag: b301`）与内嵌 Metal shader，供 Sidelamp 宿主以 JSON-lines `stdio` 协议并发调度 `MiniCPM5`、`MiniCPM-V 4.7`、`MiniCPM-OCR 1.0`，避免与 `omni-duplex-helper` 产生任何动态库符号冲突。

## 工程约束

- **纯内存、零默认落盘**：默认不写任何日志或临时图像文件（支持 `images_base64` 内存直接喂给 `mtmd`），绝不打印用户文本。
- **LES 与物理页归还**：默认启用 `LLAMA_MOE_F_NOCACHE=auto`，通过 `llama_moe_experts_geometry_from_file()` 自动探测 `les.moe.layout`，每回合结束或取消后调用 `llama_moe_park_expert_memory()` 归还 Metal / UMA 物理页。
- **遥测诚实**：通过 Mach `task_vm_info.phys_footprint` 报告真实物理足迹；未导出或未测量的指标（如 LES 内部命中率计数器）直接省略，绝不补 `0`。
- **OCR 数值置信度**：当 `record_ocr_confidence: true` 时，从真实 `logits` 计算采样 token 的 softmax 概率，输出数字片段最小概率元数据供琥珀复核标黄。

## 编译（构建产物放在仓外）

```bash
cmake -S Helpers/TurnBasedHelper -B /tmp/sidelamp-turnbased-build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DSIDELAMP_LLAMA_CPP_OMNI_SOURCE=/Users/sakura/workspace/llama.cpp-omni
cmake --build /tmp/sidelamp-turnbased-build --target sidelamp-turnbased-helper --parallel
```

## 协议命令（stdin 每行一个 JSON 对象）

- `hello`
- `load_model`（`model_path`、可选 `mmproj_path` / `n_ctx` / `enable_les` / `f_nocache` / `moe_slot_bank` / `decode_window` / `thinking_keep`）
- `generate_turn`（`request_id`、`prompt`、可选 `system_prompt` / `history` / `image_paths` / `images_base64` / `deep_thinking` / `max_tokens` / `record_ocr_confidence`）
- `cancel_turn`
- `unload_model`
- `get_status`
- `shutdown`
