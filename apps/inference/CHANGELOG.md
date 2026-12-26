# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.7.0] - 2026-12-26

### Added

- Use the ASM execution adapter with a dedicated local CLI stream and request `:transport_closed` evidence.

## [0.6.4] - 2026-12-25

- Use Claude SDK 0.21.4 and Codex SDK 0.23.1 with ASM 0.18.0. The Claude race example pins Opus 5.6.
- Map the ASM provider name `grok` to `:grok` and document `grok_cli_sdk`.
- Refresh live consumer examples and optional-provider docs for ASM 0.18.0 and
  CLI Subprocess Core 0.12.0.
- Refresh the lockfile, including `earmark_parser` 1.4.49.

## [0.6.3] - 2026-12-18

- Refresh the package lock and verify inference contracts with the current tooling.
- Refresh live consumer examples for Gemini Helium, ASM 0.17.11 and Codex SDK 0.23.0.

## [0.6.2] - 2026-12-11

- Restore the Codex SDK lane in the ASM examples with ASM 0.17.10 and Codex SDK 0.22.3. Provider packages remain optional.

## [0.6.1] - 2026-12-11

- Use GPT-6.2 Sol by default in the Codex live examples and demonstrate GPT-6.3 Astra through the ASM Core lane.
- Install ASM 0.17.9 from Hex in the standalone Codex completion examples. Provider libraries remain optional for Inference.
- Refresh the optional provider installation guide and ReqLLM example.

## [0.6.0] - 2026-12-05

- Add optional `Inference.Adapters.Ollixir` and `Inference.Adapters.LlamaCpp` adapters supporting chat completions, streaming, structured JSON output, GBNF grammar (llama.cpp), health probes, and normalized provider errors without adding runtime dependencies to `:inference`.
- Emit complete tool calls before the terminal event in both local adapters. Reject malformed or truncated tool calls, and report incomplete streams as errors. The LlamaCpp adapter accepts `:stream_options` and includes trailing usage in the terminal event.
- Add first-class endpoint locality inspection (`Inference.Locality`, `Inference.locality/1`, `Inference.local?/1`) based on the configured HTTP endpoint host (`localhost`, `127.0.0.0/8`, `::1` for `:local`; `:remote` otherwise) and fail-closed `require_local: true` enforcement (`:remote_endpoint_disallowed`). The classification describes the endpoint even when a loopback proxy forwards requests.
- Add optional `Inference.health/1` facade and `locality/1` / `health/1` adapter callbacks.
- Add optional adapter lifecycle handling through execution handles and demand-driven streams. Existing complete and stream calls keep their behavior.
- Accept managed cancellation error categories and retain a redacted settlement projection.
- Validate cleanly on Elixir 1.20 / OTP 29 with all development dependencies updated to latest Hex releases.

## [0.5.3] - 2026-11-25

- Default the Anthropic ReqLLM adapter to Claude Haiku 5.5 and the live provider races to Claude Opus 5.5.
- Refresh optional provider installation guidance for the November Claude release train and ReqLLM 1.31.0.
- Update development dependency requirements and regenerate both Hex lockfiles.

## [0.5.2] - 2026-10-27

- Refresh workspace and package dependency locks to the latest stable Hex releases; direct development requirements are already current.
- Update optional provider guidance for Agent Session Manager 0.17.4, Codex SDK 0.21.4, and ReqLLM 1.29.0.
- Align workspace release metadata and live Codex examples with the package version and current GPT-6.1 Sol default.
- Verify a live Inference → ASM → Codex SDK query using GPT-6.1 Sol at low effort.

## [0.5.1] - 2026-09-29

- Update all development dependency pins and lockfiles to current published releases.
- Refresh optional provider guidance for Agent Session Manager 0.17.3 and ReqLLM 1.26.0, and default the live Codex example to GPT-6.1 Sol.

## [0.5.0] - 2026-09-26

- Verify the ASM adapter with current GPT-6 Codex models and preserve large prompts across the Inference boundary for Core 0.9.1 stdin delivery.
- Refresh the live ASM example default to GPT-6 Astra and the optional provider guidance for the current release train.

## [0.4.1] - 2026-09-17

- Compatible with September 2026 model catalog updates across GeminiEx 0.18.0, CLI Subprocess Core 0.8.0, and Agent Session Manager 0.16.0.
- Refreshed development dependency locks and validated on Elixir 1.20 / OTP 29 and Elixir 1.19 / OTP 28.

## [0.4.0] - 2026-08-11

- Made managed Gemini stream startup and subscription atomic through
  `start_stream/3`, eliminating the event-delivery race in the previous split
  start/subscribe protocol.
- Mapped known Gemini provider errors onto stable, non-sensitive inference
  error reasons.
- Refreshed release metadata and provider-neutral installation guidance while
  preserving the package's zero provider-SDK dependency boundary.
- Fixed the packaged Mix project so it loads repository-only dependency-source
  tooling conditionally; the Hex archive now loads correctly without
  `build_support`.

## [0.3.0] - 2026-07-27

- Made the ASM adapter's completion, text, streaming, and structured-output
  capability claims derive from ASM's total common-feature manifest instead of
  assuming every recognized provider can satisfy inference semantics.
- Kept Claude and Codex enabled for completion-only ASM inference, while Amp,
  Antigravity, and Grok now return a typed `:unsupported_capability` before
  query or stream dispatch.
- Covered all five ASM SDK providers in the capability and refusal matrix
  without adding provider SDK dependencies to the semantic inference package.
- Updated the shared dependency-source helper to the five-provider release DAG
  and prepared the `0.3.0` package, migration guide, and release metadata.

## [0.2.0] - 2026-07-27

- Publish preflight now verifies the exact local sibling release on Hex, so an
  older package version cannot falsely satisfy release readiness. Nested
  package tasks now resolve the workspace manifest instead of looking for one
  inside `apps/inference`, and manifest self-entries are excluded.
- Removed the outbound ASM strict-common preflight; ASM owns its own run-path
  option gate and the adapter no longer requires an `:asm_options_module`.
- Made `Inference.Request.response_format` a closed, validated union
  (`:text`, `{:json, :object}`, `{:json_schema, %{name:, schema:, strict:}}`).
  Every adapter now maps it or refuses with `:response_format_unsupported`.
- Mapped structured output through to providers: ASM `:output_schema`, Gemini
  `responseJsonSchema`/`responseMimeType`, ReqLLM `generate_object/4`.
- Switched the direct Gemini adapter to `Gemini.generate/2` and propagated the
  provider-reported object, usage, finish reason, response id, and model
  version; the managed Gemini adapter now accepts response formats and reports
  object output.
- Mapped `ASM.Error` kinds and `Gemini.Error` http statuses onto the declared
  error categories and preserved the provider error under
  `metadata.provider_error`.
- Added adapter-reported `Inference.Capability` claims and
  `Inference.capabilities/1`, including ASM's provider-declared
  `:structured_output` feature.
- Added `Inference.Client.agent_session/1` and `agent_session!/1` as the
  explicit agent-session opt-in; the default admitted-kind set is unchanged.
- Made completion-only explicit: ASM calls lock `completion_only: true`, Gemini
  requests refuse tool options, and a provider-returned tool call is a typed
  `:unexpected_tool_call` failure.
- Added `AdapterCase.assert_response_format_contract/2` and
  `assert_capability_contract/2` conformance helpers.

## [0.1.0] - 2026-07-13

- Initial project skeleton.
- Standardized Hex, HexDocs, changelog, and license release metadata.
- Added closed adapter provider kinds and explicit client admission so model
  endpoints remain the default while ASM agent sessions require opt-in.
- Documented `gemini_ex` as the distinct Gemini API SDK, Gemini CLI as retired,
  and Antigravity as the current Google coding-agent SDK behind ASM.
- Added semantic inference contracts.
- Added mock and optional provider adapter modules.
- Added live-gated provider examples.
- Expanded ReqLLM compatibility with structured object generation, provider key
  aliases, and portable tool conversion.
- Expanded ASM compatibility with managed streaming sessions and string-session
  routing.
- Added first-class response and trace cost fields, with shared extraction from
  provider map/struct results.
- Preserved ReqLLM tool-choice options and tool-call response fields through the
  compatibility adapter.
- Added ASM stream lifecycle coverage for early consumer halt and additional
  event-shape normalization.
- Fixed ASM prompt override handling so compatibility wrappers can preserve raw
  prompt text without forwarding internal `:prompt` options to Agent Session
  Manager.

[0.7.0]: https://github.com/nshkrdotcom/inference/compare/v0.6.4...v0.7.0
[0.6.4]: https://github.com/nshkrdotcom/inference/compare/v0.6.3...v0.6.4
[0.6.3]: https://github.com/nshkrdotcom/inference/compare/v0.6.2...v0.6.3
[0.6.2]: https://github.com/nshkrdotcom/inference/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/nshkrdotcom/inference/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/nshkrdotcom/inference/compare/v0.5.3...v0.6.0
[0.5.3]: https://github.com/nshkrdotcom/inference/compare/v0.5.2...v0.5.3
[0.5.2]: https://github.com/nshkrdotcom/inference/compare/v0.5.1...v0.5.2
[0.5.1]: https://github.com/nshkrdotcom/inference/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/nshkrdotcom/inference/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/nshkrdotcom/inference/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/nshkrdotcom/inference/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/nshkrdotcom/inference/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/nshkrdotcom/inference/compare/aa720a3d0e8307f1f67dd09929859f78c25aad14...v0.2.0
[0.1.0]: https://github.com/nshkrdotcom/inference/commit/aa720a3d0e8307f1f67dd09929859f78c25aad14
