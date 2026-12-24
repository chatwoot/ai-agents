# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Set `langfuse.observation.type` to `"agent"` and add `langfuse.observation.metadata.agent_name` on agent spans, so Langfuse shows them as agents and can filter by agent name.
- Expose the trace ID as `result.context[:__otel_trace_id]` after a run, including failed runs.

### Changed
- Agent spans now have the fixed name `<trace_name>.agent` instead of `<trace_name>.agent.<agent name>`. Update saved filters or queries that match the old names to use the `agent_name` metadata key.
- Generation spans now record tool calls as OpenAI-style `tool_calls` instead of `"Tool calls: name(args)"` text. Tool results include `tool_call_id` and the tool `name`.

## [0.15.0] - 2026-12-07

### Added
- `AgentRunner#configure_handoffs(description:, result_message:, enabled:)` so callers can customize handoff tool descriptions, tool result messages, and dynamic per-step enablement (boolean or callable receiving `(source_agent, target_agent, context_wrapper)`).
- Optional `description:` and `result_message:` overrides on `HandoffTool.new` (accepting a `String` or callable).

### Changed
- The default handoff tool result now names the agent that handed over the conversation, for example `"Triage handed this conversation to Billing."` (or `"This conversation was handed to Billing."` when no `source_agent:` is provided), instead of `"I'll transfer you to Billing who can better assist you with this."`.

## [0.14.0] - 2026-11-04

### Added
- Allow RubyLLM 2.1. ai-agents supports `>= 2.0, < 2.2`.

### Changed
- Store `thinking_provider` and `thinking_model` beside `thinking_signature` in conversation history. RubyLLM 2.1 replays restored reasoning only to the provider and model that produced it. Histories saved before this change do not replay reasoning on RubyLLM 2.1.
- On RubyLLM 2.0, reasoning restored from history now replays only to the provider that produced it. Before, it went to any provider.

## [0.13.0] - 2026-10-07

### Changed
- Require RubyLLM 2.0 starting with ai-agents 0.13.0. Applications using RubyLLM 1.x can keep ai-agents 0.12.0.
- Keep the previous `param :name, desc: "..."` tool declaration syntax working with RubyLLM 2.0.

## [0.12.0] - 2026-06-29

### Added
- Propagate Langfuse trace metadata and filter attributes from root traces to child agent, tool, and generation spans, while keeping span-specific input/output attributes local to each span.
- Support optional generation-level attributes via `attribute_provider#generation_attributes(context_wrapper, chat, message)`.
- Add `gen_ai.request.temperature` to generation spans when an agent temperature is configured.

## [0.11.0] - 2026-05-27

### Added
- Support RubyLLM provider overrides and custom model/deployment IDs on agents, including Azure configuration passthrough (#66)

### Fixed
- Preserve per-message assistant agent attribution when restoring and snapshotting multi-agent conversation history, preventing earlier assistant messages from being re-labeled as the final active agent after handoffs (#68)

## [0.10.0] - 2026-04-20

### Added
- Support for provider-specific params via `with_params` (#44)

### Changed
- **Bump `ruby_llm` dependency**: now `~> 1.14` (was `~> 1.9.1`). Trusts upstream semantic versioning by dropping the PATCH-level pin so minor-version fixes are picked up automatically (#61)
- Various internal refactors to `TracingCallbacks`, `Runner`, and helper modules


## [0.9.1] - 2026-02-24

### Fixed
- **Multimodal Conversation History**: Restored multimodal image content from conversation history, ensuring image URLs and base64 data are preserved across agent turns (#46)
- **Tracing Instrumentation**: Improved serialization of multimodal content in tracing callbacks, returning JSON for non-text content types

### Changed
- **Test Infrastructure**: OpenTelemetry stubs in tests are now conditionally applied only when the `opentelemetry-api` gem is not installed (#45)

## [0.9.0] - 2026-02-09

### Added
- **OpenTelemetry Instrumentation**: Optional OTel tracing for LLM calls, tool executions, and agent handoffs
  - `Agents::Instrumentation.install(runner, tracer:)` registers tracing callbacks on any runner
  - Produces nested spans: `agents.run` → `agents.tool.*` → `agents.llm_call` (GENERATION)
  - Compatible with Langfuse and other OTel-compatible backends out of the box
  - Supports `langfuse.session.id` via `context[:session_id]` for session grouping
  - Custom static and dynamic span attributes via `span_attributes` and `attribute_provider`
  - Idempotent installation with thread-safe mutex guard
  - No hard dependency on `opentelemetry-api` — gracefully no-ops if the gem is absent
- **New callback events**: `on_chat_created` and `on_end_message` for hooking into RubyLLM chat lifecycle
- Instrumentation guide at `docs/guides/instrumentation.md`
- Live instrumentation smoke tests against real LLM providers

### Changed
- `CallbackManager` extended to support `chat_created` and `end_message` event types
- `Runner` and `ToolWrapper` now fire the new lifecycle callbacks

## [0.8.0] - 2026-01-07

### Added
- **Provider Smoke Tests**: Comprehensive smoke tests for validating against the latest RubyLLM version

### Changed
- **RubyLLM Update**: Updated to latest RubyLLM version with improved API integration and tool call handling

### Fixed
- **Tool Message Restoration**: Fixed conversation history restoration to properly handle tool calls and results

## [0.7.0] - 2025-10-16

### Added
- **Lifecycle Callback Hooks**: New callbacks for complete execution visibility and observability integration
  - Added `on_run_start` callback triggered before agent execution begins with agent name, input, and run context
  - Added `on_run_complete` callback triggered after execution ends (success or failure) with agent name, result, and run context
  - Added `on_agent_complete` callback triggered after each agent turn with agent name, result, error (if any), and run context
  - Run context parameter enables storing and retrieving custom data (e.g., span context, trace IDs) throughout execution
  - Designed for integration with observability platforms (OpenTelemetry, Datadog, New Relic, etc.)
  - All callbacks are thread-safe and non-blocking with proper error handling
  - Updated callback documentation with integration patterns for UI feedback, logging, and metrics

### Changed
- CallbackManager now supports 7 event types (previously 4)
- Enhanced callback system to provide complete lifecycle coverage for monitoring and tracing

## [0.6.0] - 2025-10-16

### Added
- **Custom HTTP Headers Support**: Agents can now specify custom HTTP headers for LLM requests
  - Added `headers` parameter to `Agent#initialize` for setting agent-level default headers
  - Runtime headers can be passed via `headers` parameter in `AgentRunner#run` method
  - Runtime headers take precedence over agent-level headers when keys overlap
  - Headers are automatically normalized (symbolized keys) and validated
  - Full support for headers across agent handoffs with proper merging logic
  - New `Agents::Helpers::Headers` module for header normalization and merging
  - Comprehensive test coverage for header functionality

### Changed
- **Code Organization**: Refactored internal helpers into dedicated module structure
  - Moved `MessageExtractor` to `Agents::Helpers::MessageExtractor` module
  - Converted `MessageExtractor` from class-based to module-function pattern
  - Created `lib/agents/helpers/` directory for helper modules
  - All helper modules now use consistent flat naming convention (`Agents::Helpers::ModuleName`)

## [0.5.0] - 2025-08-20

### Added
- Tool halting functionality for enhanced agent control

### Removed
- Removed chat.rb component that made the codebase brittle

## [0.4.3] - 2025-08-04

### Fixed
- **Schema Parameter Passing**: Fixed issue where response schema parameters were not being properly passed through in agent conversations
  - Ensured schema configuration flows correctly through the agent execution pipeline
  - Improved parameter handling for structured output validation

## [0.4.2] - 2025-08-04

### Fixed
- **Structured Output Conversation History**: Fixed crash when restoring conversation history containing Hash content from structured output responses
  - Runner and MessageExtractor now properly handle Hash content without calling `.strip()` method
  - Added `MessageExtractor.content_empty?` utility method to handle both String and Hash content types

## [0.4.1] - 2025-08-04

### Fixed
- **Structured Output JSON Parsing**: Fixed automatic JSON parsing for structured output responses
  - Chat class now properly parses JSON string responses to Hash objects when schema is configured
  - Maintains compatibility with RubyLLM's automatic parsing behavior from the documentation
  - Gracefully handles invalid JSON by keeping original string content
  - Added comprehensive test coverage for both valid and invalid JSON scenarios

## [0.4.0] - 2025-08-01

### Added
- **Structured Output Support**: Agents can now enforce JSON schema validation for responses
  - Added `response_schema` parameter to `Agent#initialize` supporting both JSON Schema objects and `RubyLLM::Schema` classes
  - Automatic response validation ensures agents return data in predictable formats
  - Full support for complex nested schemas with objects, arrays, and validation constraints
  - Multi-agent systems can use different response schemas per agent
  - Comprehensive documentation with examples for data extraction and API integrations
- Updated to RubyLLM 1.5.0 with enhanced structured output capabilities
- New structured output documentation guide with practical examples

### Changed
- Enhanced `Chat` class to pass through `response_schema` configuration to underlying RubyLLM provider
- Improved agent cloning to preserve and override response schemas

## [0.3.0] - 2025-07-22

### Added
- Temperature control for agent responses
  - Added `temperature` parameter to `Agent#initialize` with default value of 0.7
  - Temperature controls randomness in LLM responses (0.0 = deterministic, 1.0 = very random)
  - Temperature is passed through to underlying Chat instance for model configuration
  - Agent cloning supports temperature overrides via `clone(temperature: value)`

## [0.2.2] - 2025-07-14

### Added
- Support for additional LLM providers:
  - DeepSeek (`deepseek_api_key`)
  - OpenRouter (`openrouter_api_key`)
  - Ollama (`ollama_api_base`)
  - AWS Bedrock (`bedrock_api_key`, `bedrock_secret_key`, `bedrock_region`, `bedrock_session_token`)
- OpenAI API base URL configuration (`openai_api_base`) for custom endpoints
- OpenAI organization and project ID configuration (`openai_organization_id`, `openai_project_id`)
- Updated `Configuration#configured?` method to check all supported providers

## [0.2.1] - 2025-07-08

### Fixed
- Fixed string role handling in conversation history restoration
  - `msg[:role]` is now converted to symbol before checking inclusion in restore_conversation_history
  - Prevents string roles like "user" from being skipped during history restoration

## [0.2.0] - 2025-07-08

### Added
- Real-time callback system for monitoring agent execution
  - `on_agent_thinking` callback for when agents are processing
  - `on_tool_start` callback for when tools begin execution
  - `on_tool_complete` callback for when tools finish execution
  - `on_agent_handoff` callback for when control transfers between agents
- Enhanced conversation history with complete tool call audit trail
  - Tool calls now captured in assistant messages with arguments
  - Tool result messages linked to original calls via `tool_call_id`
  - Full conversation replay capability for debugging
- CallbackManager for centralized event handling
- MessageExtractor service for clean conversation history processing

### Changed
- RunContext now includes callback management capabilities
- Improved thread safety for callback execution
- Enhanced error handling for callback failures (non-blocking)

## [0.1.3] - Previous Release

### Added
- Multi-agent orchestration with seamless handoffs
- Thread-safe agent execution architecture
- Tool integration system
- Shared context management
- Provider support for OpenAI, Anthropic, and Gemini
