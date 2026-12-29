# Bionic Local-Agent Setup Pack

Reproduces my LM Studio **Bionic** local-agent setup on another Windows PC:
the same models, the same agent/tool configuration, and load settings
**scaled to the recipient's hardware** (not blindly hard-coded to mine).

It does **not** ship the model weights (97 GB). The installer pulls the exact
same models from Hugging Face with the `lms` CLI, so the package stays tiny and
there's nothing to redistribute.

---

## What you get

**Models** (downloaded from Hugging Face):

| Role | Model | Quant | ~Size | Tier |
|------|-------|-------|-------|------|
| Main coder / agent | Qwen4-35B-A3B-Coder-Uncensored-Abliterated | IQ4_XS | 31.5 GB | core |
| Fast backup | DeepSeek-V4.1-Flash-1017-Distill-Qwen-9B | Q8_0 | 9.8 GB | core |
| Vision subagent | gemma-4-E4B-it-OBLITERATED | Q8_0 | 8.0 GB | core |
| Extra (uncensored 9B) | Ornith-1.5-9B-OBLITERATED | Q8_0 | 9.8 GB | optional |
| Extra (uncensored 35B) | Qwen4-35B-A3B-OBLITERATED | Q4_K_M | 35.5 GB | optional |

The embedding model (nomic-embed-text v1.5) ships bundled with Bionic — no
separate download.

**Bionic settings applied:**

- Default + autofit context length (chosen from your RAM — see below)
- Model-loading guardrails relaxed (so large models are allowed to load)
- Agent tools: **operate** session access, web search, exploration subagent,
  and widgets all enabled
- Vision subagent set to the gemma-4-E4B model
- Local server port set to 1235

**Tools / skills:** the setup uses Bionic's built-in skills (browser control,
Gmail, Google Calendar/Drive, file history, MCP management, etc.) — these ship
with Bionic itself, so there's nothing to copy. No custom skills or custom
external-API models are part of this setup.

---

## Reference hardware (what I tuned on)

- **GPU:** AMD RX 6700 XT, 12 GB VRAM (Vulkan runtime; no ROCm)
- **CPU:** Ryzen 7 7800X3D
- **RAM:** 32 GB
- **Practical ceiling:** ~44 GB combined (VRAM + RAM)

My main model runs at `-c 131072 --parallel 1 --gpu 0.38`
(~16–19 tok/s write, ~241 tok/s prompt read at 8K).

---

## How the installer adapts to other machines

It reads the recipient's real VRAM (from the driver registry, which avoids the
4 GB reporting cap on large cards) and total RAM, then:

- **Context length** by RAM: ≥28 GB → 128K, ≥20 GB → 64K, ≥14 GB → 32K, else 16K.
- **GPU offload** for the main model: `(VRAM_GB − 1.5) / model_GB`, clamped 0–1.
  On a 12 GB card that lands near my 0.33–0.38; on a 24 GB card it goes much higher.
- **Runtime** is left to LM Studio: Vulkan is auto-picked on AMD, CUDA on NVIDIA.
  (I did **not** force Vulkan, since that would be wrong on an NVIDIA box.)

If a machine is too small for the 31.5 GB main model, it warns and points the
user at the 9B fast-backup as a primary.

---

## Install

1. Install **LM Studio Bionic** from <https://lmstudio.ai> and open it once (so
   it creates its config folder and the `lms` CLI).
2. Unzip this pack somewhere and open a normal PowerShell window in the folder.
3. Run:

   ```powershell
   # if scripts are blocked:  Set-ExecutionPolicy -Scope Process Bypass
   .\Install-BionicSetup.ps1                 # core models + settings
   .\Install-BionicSetup.ps1 -IncludeOptional # also the two optional extras
   .\Install-BionicSetup.ps1 -DryRun          # preview, change nothing
   .\Install-BionicSetup.ps1 -SettingsOnly    # apply settings, skip downloads
   ```

   > **Close Bionic before applying settings.** Bionic rewrites its config on
   > exit, so the installer refuses to patch settings while it's running. Do
   > downloads with it open if you like, then close it and run `-SettingsOnly`.

4. Reopen Bionic. Pick the main model in a chat; confirm the context size.

### Load from the CLI instead

`load-models.ps1` re-detects hardware and loads a model with tuned params:

```powershell
.\load-models.ps1                    # main coder model
.\load-models.ps1 -Role fast-backup  # the 9B
.\load-models.ps1 -GpuHeadroomGB 1.0 # push more layers onto the GPU
```

---

## Files

- `Install-BionicSetup.ps1` — downloads models, applies settings, adapts to hardware
- `load-models.ps1` — load a model from the CLI with tuned context/offload
- `models.json` — model manifest (HF repos, quants, roles) — edit to add/remove models
- `bionic-config.reference.json` — the exact knobs I use, for reference/manual setup

## Notes & safety

- The installer backs up each settings file it touches (`*.bak-bionicpack`).
- It only writes the specific keys listed above; it does not overwrite whole files.
- Nothing personal is in this pack: no accounts, credentials, API keys, chat
  history, or project files — only the reproducible configuration.
- These are uncensored/abliterated community models. Use them responsibly and
  within the law; the pack just reproduces a configuration.
