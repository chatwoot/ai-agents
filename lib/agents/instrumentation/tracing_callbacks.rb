# frozen_string_literal: true

require "json"

module Agents
  module Instrumentation
    # Produces OTel spans for agent execution, compatible with Langfuse.
    #
    # Span hierarchy:
    #   root (<trace_name>)
    #   ├── .agent              ← AGENT container; the name is in metadata (no gen_ai.request.model)
    #   │   ├── .generation     ← GENERATION with model + tokens
    #   │   └── .tool.<name>    ← TOOL observation
    #   └── .handoff            ← point event on root
    #
    # Only GENERATION spans carry gen_ai.request.model to avoid Langfuse double-counting costs.
    # Tracing state lives in context[:__otel_tracing], unique per run (thread-safe).
    class TracingCallbacks
      include Constants

      CHILD_LANGFUSE_EXCLUDED_ATTRIBUTES = [
        ATTR_LANGFUSE_TRACE_INPUT,
        ATTR_LANGFUSE_TRACE_OUTPUT,
        ATTR_LANGFUSE_OBS_INPUT,
        ATTR_LANGFUSE_OBS_OUTPUT,
        ATTR_LANGFUSE_OBS_TYPE
      ].freeze
      private_constant :CHILD_LANGFUSE_EXCLUDED_ATTRIBUTES

      def initialize(tracer:, trace_name: SPAN_RUN, span_attributes: {}, attribute_provider: nil)
        @tracer = tracer
        @trace_name = trace_name
        @llm_span_name = "#{trace_name}.generation"
        @tool_span_name = "#{trace_name}.tool.%s"
        @agent_span_name = "#{trace_name}.agent"
        @handoff_event_name = "#{trace_name}.handoff"
        @span_attributes = span_attributes
        @attribute_provider = attribute_provider
      end

      def on_run_start(agent_name, input, context_wrapper)
        # A context reused from an earlier run still holds that run's trace ID.
        context_wrapper.context.delete(:__otel_trace_id)

        attributes = build_root_attributes(agent_name, input, context_wrapper)
        child_attributes = build_child_langfuse_attributes(attributes)

        root_span = @tracer.start_span(@trace_name, attributes: attributes)
        root_context = OpenTelemetry::Trace.context_with_span(root_span)

        store_tracing_state(context_wrapper,
                            root_span: root_span,
                            root_context: root_context,
                            child_langfuse_attributes: child_attributes,
                            current_tool_span: nil,
                            current_agent_name: nil,
                            current_agent_span: nil,
                            current_agent_context: nil)
      end

      def on_agent_thinking(agent_name, input, context_wrapper)
        tracing = tracing_state(context_wrapper)
        return unless tracing

        tracing[:pending_llm_input] = serialize_output(input)
        # The response hook runs after the provider call; preserve its real start time.
        tracing[:llm_started_at] = Time.now

        return if tracing[:current_agent_name] == agent_name

        start_agent_span(tracing, agent_name)
      end

      # No-op: LLM spans are handled by on_end_message hook (see on_chat_created).
      # Kept because the callback interface requires it.
      def on_llm_call_complete(_agent_name, _model, _response, _context_wrapper); end

      def on_agent_complete(_agent_name, _result, _error, context_wrapper)
        tracing = tracing_state(context_wrapper)
        return unless tracing

        finish_agent_span(tracing)
      end

      def on_chat_created(chat, _agent_name, model, context_wrapper, temperature = nil, protocol = nil, thinking = nil)
        tracing = tracing_state(context_wrapper)
        return unless tracing

        tracing[:request_attributes] = { model: model, temperature: temperature,
                                         protocol: protocol, thinking: thinking }
        return if tracing[:instrumented_chat].equal?(chat)

        tracing[:instrumented_chat] = chat

        chat.after_message do |message|
          handle_end_message(chat, message, context_wrapper)
        end
      end

      def on_tool_start(tool_name, args, context_wrapper)
        tracing = tracing_state(context_wrapper)
        return unless tracing

        span_name = format(@tool_span_name, tool_name)
        attributes = {
          ATTR_LANGFUSE_OBS_TYPE => "tool",
          ATTR_LANGFUSE_OBS_INPUT => serialize_output(args)
        }
        attributes.merge!(tracing[:child_langfuse_attributes])

        parent = handoff_tool?(tool_name) ? tracing[:root_context] : parent_context(tracing)
        tool_span = @tracer.start_span(
          span_name,
          with_parent: parent,
          attributes: attributes
        )

        tracing[:current_tool_span] = tool_span
      end

      def on_tool_complete(_tool_name, result, context_wrapper, error = nil)
        tracing = tracing_state(context_wrapper)
        return unless tracing

        tool_span = tracing[:current_tool_span]
        return unless tool_span

        tool_span.set_attribute(ATTR_LANGFUSE_OBS_OUTPUT, serialize_output(result))
        if error
          tool_span.record_exception(error)
          tool_span.status = OpenTelemetry::Trace::Status.error(error.message)
        end
        tool_span.finish
        tracing[:current_tool_span] = nil
      end

      def on_agent_handoff(from_agent, to_agent, reason, context_wrapper)
        tracing = tracing_state(context_wrapper)
        return unless tracing

        tracing[:root_span]&.add_event(
          @handoff_event_name,
          attributes: {
            "handoff.from" => from_agent,
            "handoff.to" => to_agent,
            "handoff.reason" => reason.to_s
          }
        )
      end

      def on_run_complete(_agent_name, result, context_wrapper)
        tracing = tracing_state(context_wrapper)
        return unless tracing

        finish_dangling_spans(tracing)

        root_span = tracing[:root_span]
        return unless root_span

        store_trace_id(context_wrapper, root_span)
        set_run_output_attributes(root_span, result)
        set_run_error_status(root_span, result)

        root_span.finish
        cleanup_tracing_state(context_wrapper)
      end

      private

      def handle_end_message(chat, message, context_wrapper)
        return unless message.respond_to?(:role) && message.role == :assistant

        tracing = tracing_state(context_wrapper)
        return unless tracing

        llm_span = @tracer.start_span(
          @llm_span_name,
          with_parent: parent_context(tracing),
          start_timestamp: tracing.delete(:llm_started_at),
          attributes: generation_span_attributes(tracing, chat, message, context_wrapper)
        )

        set_llm_request_attributes(llm_span, tracing[:request_attributes])

        output = llm_output_text(message)
        set_llm_response_attributes(llm_span, message, output, tracing[:request_attributes])
        tracing[:last_agent_output] = output unless output.empty?

        llm_span.finish
      end

      def generation_span_attributes(tracing, chat, message, context_wrapper)
        attrs = tracing[:child_langfuse_attributes].dup
        input = format_chat_messages(chat)
        attrs[ATTR_LANGFUSE_OBS_INPUT] = input if input
        apply_generation_dynamic_attributes(attrs, context_wrapper, chat, message)
        attrs
      end

      def set_llm_request_attributes(span, request_attributes)
        model = request_attributes[:model]
        temperature = request_attributes[:temperature]

        span.set_attribute(ATTR_GEN_AI_REQUEST_MODEL, model) if model
        span.set_attribute(ATTR_GEN_AI_REQUEST_TEMPERATURE, temperature) unless temperature.nil?
      end

      def finish_dangling_spans(tracing)
        if tracing[:current_tool_span]
          tracing[:current_tool_span].finish
          tracing[:current_tool_span] = nil
        end
        finish_agent_span(tracing)
      end

      def set_run_output_attributes(root_span, result)
        return unless result.respond_to?(:output)

        output_text = serialize_output(result.output)
        return if output_text.empty?

        root_span.set_attribute(ATTR_LANGFUSE_TRACE_OUTPUT, output_text)
        root_span.set_attribute(ATTR_LANGFUSE_OBS_OUTPUT, output_text)
      end

      def set_run_error_status(root_span, result)
        return unless result.respond_to?(:error)

        error = result.error
        return unless error

        root_span.record_exception(error)
        root_span.status = OpenTelemetry::Trace::Status.error(error.message)
      end

      def set_llm_response_attributes(span, response, output, request_attributes)
        tokens = response.tokens if response.respond_to?(:tokens)
        span.set_attribute(ATTR_GEN_AI_USAGE_INPUT, tokens.input) if tokens&.input
        span.set_attribute(ATTR_GEN_AI_USAGE_OUTPUT, tokens.output) if tokens&.output
        span.set_attribute(ATTR_GEN_AI_USAGE_REASONING_OUTPUT, tokens.thinking) if tokens&.thinking
        set_reasoning_summary(span, response, request_attributes)
        span.set_attribute(ATTR_LANGFUSE_OBS_OUTPUT, output) unless output.empty?
      end

      def set_reasoning_summary(span, response, request_attributes)
        return unless request_attributes[:protocol] == :responses
        return unless request_attributes.dig(:thinking, :display).to_s == "summarized"
        return unless response.respond_to?(:thinking) && response.thinking&.text

        span.set_attribute(ATTR_LANGFUSE_REASONING_SUMMARY, response.thinking.text)
      end

      # Returns serialized text content if present, otherwise the tool calls as a JSON assistant message.
      # Uses .to_json for Hash/Array (structured output) to avoid Ruby's .to_s format.
      def llm_output_text(response)
        if response.respond_to?(:content) && response.content
          text = serialize_output(response.content)
          return text unless text.empty?
        end

        return "" unless tool_calls?(response)

        format_single_message(response).to_json
      end

      # Excludes the last message (current response) — returns what was sent to the LLM.
      def format_chat_messages(chat)
        return nil unless chat.respond_to?(:messages)

        messages = chat.messages
        return nil if messages.nil? || messages.empty?

        history = messages[0...-1]
        tool_names = tool_names_by_call_id(history)
        history.map { |m| format_single_message(m, tool_names) }.to_json
      end

      def format_single_message(msg, tool_names = {})
        text = serialize_output(msg.content)
        text = append_attachment_summary(text, msg.attachments) if msg.respond_to?(:attachments)
        message = { role: msg.role.to_s, content: text }

        if tool_calls?(msg)
          message.merge(content: (text unless text.empty?), tool_calls: format_tool_calls(msg))
        else
          message.merge(tool_result_reference(msg, tool_names))
        end
      end

      def tool_result_reference(msg, tool_names)
        return {} unless msg.respond_to?(:tool_call_id) && msg.tool_call_id

        { tool_call_id: msg.tool_call_id, name: tool_names[msg.tool_call_id] }.compact
      end

      # RubyLLM tool results carry only the call ID, so the name comes from the matching assistant call.
      def tool_names_by_call_id(messages)
        messages.select { |msg| tool_calls?(msg) }
                .flat_map { |msg| msg.tool_calls.values }
                .to_h { |tool_call| [tool_call.id, tool_call.name] }
      end

      def tool_calls?(msg)
        msg.respond_to?(:tool_calls) && msg.tool_calls&.any?
      end

      # OpenAI-style tool calls, which Langfuse renders natively. Arguments are a JSON string, as in the OpenAI API.
      def format_tool_calls(msg)
        msg.tool_calls.values.map do |tool_call|
          {
            id: tool_call.id,
            type: "function",
            function: { name: tool_call.name, arguments: serialize_output(tool_call.arguments) }
          }
        end
      end

      def serialize_output(value)
        return serialize_multimodal_content(value) if multimodal_content?(value)

        return value.map { |part| redact_image_source(part) }.to_json if value.is_a?(Array)

        value.is_a?(Hash) ? redact_image_source(value).to_json : value.to_s
      end

      def redact_image_source(part)
        return part unless part.is_a?(Hash) && (part[:type] || part["type"]) == "image_url"

        key = part.key?(:image_url) ? :image_url : "image_url"
        part.merge(key => "[image]")
      end

      def start_agent_span(tracing, agent_name)
        finish_agent_span(tracing) # close previous agent span if missed

        agent_span = @tracer.start_span(@agent_span_name,
                                        with_parent: tracing[:root_context],
                                        attributes: agent_span_attributes(tracing, agent_name))
        agent_context = OpenTelemetry::Trace.context_with_span(agent_span)

        tracing[:current_agent_name] = agent_name
        tracing[:current_agent_span] = agent_span
        tracing[:current_agent_context] = agent_context
        tracing[:last_agent_output] = nil
      end

      def agent_span_attributes(tracing, agent_name)
        attrs = tracing[:child_langfuse_attributes].merge(ATTR_LANGFUSE_OBS_TYPE => "agent",
                                                          "agent.name" => agent_name)
        attrs[ATTR_LANGFUSE_AGENT_NAME] = agent_name unless agent_name.to_s.empty?
        input = tracing[:pending_llm_input]
        attrs[ATTR_LANGFUSE_OBS_INPUT] = input if input && !input.empty?
        attrs
      end

      def finish_agent_span(tracing)
        return unless tracing[:current_agent_span]

        last_output = tracing[:last_agent_output]
        if last_output && !last_output.empty?
          tracing[:current_agent_span].set_attribute(ATTR_LANGFUSE_OBS_OUTPUT, last_output)
        end

        tracing[:current_agent_span].finish
        tracing[:current_agent_name] = nil
        tracing[:current_agent_span] = nil
        tracing[:current_agent_context] = nil
        tracing[:last_agent_output] = nil
      end

      def parent_context(tracing)
        tracing[:current_agent_context] || tracing[:root_context]
      end

      def handoff_tool?(tool_name)
        tool_name.to_s.start_with?("handoff_to_")
      end

      def build_root_attributes(agent_name, input, context_wrapper)
        attributes = @span_attributes.dup
        apply_session_id(attributes, context_wrapper)
        apply_input(attributes, input)
        attributes["agent.name"] = agent_name
        apply_dynamic_attributes(attributes, context_wrapper)
        attributes
      end

      def build_child_langfuse_attributes(root_attributes)
        root_attributes.each_with_object({}) do |(key, value), attrs|
          next if value.nil?
          next unless child_langfuse_attribute?(key)

          attrs[key] = value
          add_observation_metadata_mirror(attrs, key, value) if mirrored_observation_metadata_attribute?(key)
        end
      end

      def child_langfuse_attribute?(key)
        key.start_with?(ATTR_LANGFUSE_PREFIX) && !child_langfuse_excluded_attribute?(key)
      end

      def child_langfuse_excluded_attribute?(key)
        CHILD_LANGFUSE_EXCLUDED_ATTRIBUTES.include?(key)
      end

      def mirrored_observation_metadata_attribute?(key)
        key == ATTR_LANGFUSE_USER_ID ||
          key == ATTR_LANGFUSE_SESSION_ID ||
          key == ATTR_LANGFUSE_TRACE_TAGS ||
          key.start_with?(ATTR_LANGFUSE_TRACE_METADATA_PREFIX)
      end

      def add_observation_metadata_mirror(attrs, key, value)
        metadata_key = observation_metadata_mirror_key(key)
        attrs[observation_metadata_key(metadata_key)] = serialize_metadata_value(value)
      end

      def observation_metadata_mirror_key(key)
        case key
        when ATTR_LANGFUSE_USER_ID
          "user_id"
        when ATTR_LANGFUSE_SESSION_ID
          "session_id"
        when ATTR_LANGFUSE_TRACE_TAGS
          "trace_tags"
        else
          key.delete_prefix(ATTR_LANGFUSE_TRACE_METADATA_PREFIX)
        end
      end

      def observation_metadata_key(key)
        "#{ATTR_LANGFUSE_OBS_METADATA_PREFIX}#{key}"
      end

      def serialize_metadata_value(value)
        value.is_a?(Hash) || value.is_a?(Array) ? value.to_json : value.to_s
      end

      def apply_session_id(attributes, context_wrapper)
        session_id = context_wrapper&.context&.dig(:session_id)&.to_s
        attributes[ATTR_LANGFUSE_SESSION_ID] = session_id if session_id && !session_id.empty?
      end

      def apply_input(attributes, input)
        serialized_input = serialize_output(input)
        return if serialized_input.empty?

        attributes[ATTR_LANGFUSE_TRACE_INPUT] = serialized_input
        attributes[ATTR_LANGFUSE_OBS_INPUT] = serialized_input
      end

      def apply_dynamic_attributes(attributes, context_wrapper)
        return unless @attribute_provider

        dynamic_attrs = @attribute_provider.call(context_wrapper)
        attributes.merge!(dynamic_attrs) if dynamic_attrs.is_a?(Hash)
      end

      def apply_generation_dynamic_attributes(attributes, context_wrapper, chat, message)
        return unless @attribute_provider.respond_to?(:generation_attributes)

        dynamic_attrs = @attribute_provider.generation_attributes(context_wrapper, chat, message)
        attributes.merge!(dynamic_attrs) if dynamic_attrs.is_a?(Hash)
      end

      def store_tracing_state(context_wrapper, **state)
        context_wrapper.context[:__otel_tracing] = state
      end

      def tracing_state(context_wrapper)
        context_wrapper&.context&.dig(:__otel_tracing)
      end

      # Lets callers find the trace after the run, including failed runs.
      # Unsampled runs, and tracers without an SDK, export no trace, so their ID is not stored.
      def store_trace_id(context_wrapper, root_span)
        span_context = root_span.context
        context_wrapper.context[:__otel_trace_id] = span_context.hex_trace_id if span_context.trace_flags.sampled?
      end

      def cleanup_tracing_state(context_wrapper)
        context_wrapper.context.delete(:__otel_tracing)
      end

      def multimodal_content?(value)
        value.respond_to?(:text) && value.respond_to?(:attachments)
      end

      def serialize_multimodal_content(content)
        append_attachment_summary(content.text.to_s, content.attachments)
      end

      def append_attachment_summary(text, attachments)
        return text unless attachments&.any?

        types = attachments.map do |attachment|
          type = attachment.mime_type if attachment.respond_to?(:mime_type)
          type.to_s.empty? ? "file" : type
        end
        [text, "Attachments: #{types.join(", ")}"].reject(&:empty?).join("\n")
      end
    end
  end
end
