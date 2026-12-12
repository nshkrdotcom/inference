# Live Examples

Default tests are mock-only. Live provider calls are demonstrated by the
repository-level `examples/*.exs` scripts. These scripts run directly and make
real provider calls when the underlying provider dependency and credentials are
available.

Run examples from the repository root:

```bash
elixir examples/live_ollixir.exs
elixir examples/live_llama_cpp.exs
elixir examples/live_gemini_ex.exs
```

## Ollixir (Ollama)

Requires a running Ollama server (`http://127.0.0.1:11434` by default) and at
least one pulled model:

```bash
# Linux / WSL: ollama serve && ollama pull qwen3:4b
# Windows: winget install Ollama.Ollama && ollama pull qwen3:4b
elixir examples/live_ollixir.exs
```

## LlamaCppSdk (`llama-server`)

Requires a running `llama-server` (`http://127.0.0.1:8080` by default):

```bash
# Linux / WSL: llama-server -m /path/to/model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja
# Windows: winget install ggml.llamacpp && llama-server.exe -m C:\models\model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja
elixir examples/live_llama_cpp.exs
```

## GeminiEx

```bash
export GEMINI_API_KEY=...
export INFERENCE_GEMINI_MODEL=gemini-3.1-flash-lite-preview
elixir examples/live_gemini_ex.exs
```

## Agent Session Manager

The completion-only examples use Claude or Codex. Amp, Antigravity, and Cursor
are recognized ASM providers, but Inference intentionally returns a typed
unsupported-capability error for them until their SDK feature manifests prove
completion-only execution.

```bash
elixir examples/asm_adapter/text_only.exs \
  --provider codex \
  --lane sdk \
  --model gpt-6.3-astra \
  --prompt "Reply with exactly: INFERENCE_ASM_OK"

elixir examples/asm_adapter/tools_unsupported.exs \
  --provider codex \
  --model gpt-6.2-sol
```

The text example installs ASM 0.17.10 and Codex SDK 0.22.3 from Hex.
ASM requires CLI Subprocess Core 0.10.5. Install Make and a C++17 compiler
for the native process helper. The Codex examples default to GPT-6.2 Sol
in `live_asm.exs` and the provider races. The Astra command above returned
`INFERENCE_ASM_OK` with Codex CLI 0.177.1 on 2026-12-11.

## ReqLlmNext

```bash
export GEMINI_API_KEY=...
export INFERENCE_REQLLM_NEXT_PROVIDER=google
export INFERENCE_REQLLM_NEXT_MODEL=gemini-3.1-flash-lite-preview
elixir examples/live_reqllm_next.exs
```

## ReqLLM Compatibility

Installs the latest compatible Hex package, currently `req_llm ~> 1.32.0`.

```bash
export GEMINI_API_KEY=... # or GOOGLE_API_KEY=...
export INFERENCE_REQ_LLM_PROVIDER=google
export INFERENCE_REQ_LLM_MODEL=gemini-3.1-flash-lite-preview
elixir examples/live_req_llm.exs
```
