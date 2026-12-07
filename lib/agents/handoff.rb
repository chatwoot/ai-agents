# frozen_string_literal: true

module Agents
  # A special tool that enables agents to transfer conversations to other specialized agents.
  # Handoffs are implemented as tools (following OpenAI's pattern) because this allows
  # the LLM to naturally decide when to transfer based on the conversation context.
  #
  # ## How Handoffs Work
  # 1. Agent A is configured with handoff_agents: [Agent B, Agent C]
  # 2. This automatically creates HandoffTool instances for B and C
  # 3. The LLM can call these tools like any other tool
  # 4. The tool signals the handoff through context
  # 5. The Runner detects this and switches to the new agent
  #
  # ## Loop Prevention
  # The library prevents infinite handoff loops by processing only the first handoff
  # tool call in any LLM response. This is handled automatically by the Chat class
  # which detects handoff tools and processes them separately from regular tools.
  #
  # ## Why Tools Instead of Instructions
  # Using tools for handoffs has several advantages:
  # - LLMs reliably use tools when appropriate
  # - Clear schema tells the LLM when each handoff is suitable
  # - No parsing of free text needed
  # - Works consistently across different LLM providers
  #
  # @example Basic handoff setup
  #   billing_agent = Agent.new(name: "Billing", instructions: "Handle payments")
  #   support_agent = Agent.new(name: "Support", instructions: "Technical help")
  #
  #   triage = Agent.new(
  #     name: "Triage",
  #     instructions: "Route users to the right team",
  #     handoff_agents: [billing_agent, support_agent]
  #   )
  #   # Creates tools: handoff_to_billing, handoff_to_support
  #
  # @example How the LLM sees it
  #   # User: "I can't pay my bill"
  #   # LLM thinks: "This is a payment issue, I should transfer to billing"
  #   # LLM calls: handoff_to_billing()
  #   # Runner switches to billing_agent for the next turn
  #
  # @example Multiple handoff handling
  #   # Single LLM response with multiple handoff calls:
  #   # Call 1: handoff_to_support() -> Processed and executed
  #   # Call 2: handoff_to_billing() -> Ignored (only first handoff processed)
  #   # Result: Only transfers to Support Agent
  class HandoffTool < Tool
    attr_reader :target_agent, :source_agent

    # @param target_agent [Agents::Agent] The agent that takes over the conversation
    # @param source_agent [Agents::Agent, nil] The agent handing the conversation over
    # @param description [String, Proc, nil] Custom description (String or callable taking target, source)
    # @param result_message [String, Proc, nil] Custom result (String or callable taking source, target, tool_context)
    def initialize(target_agent, source_agent: nil, description: nil, result_message: nil)
      @target_agent = target_agent
      @source_agent = source_agent
      @result_message = result_message

      # Set up the tool with a standardized name and description
      @tool_name = "handoff_to_#{Helpers::NameNormalizer.to_tool_name(target_agent.name)}"
      @tool_description = resolve_description(description)

      super()
    end

    # Override the auto-generated name to use our specific name
    def name
      @tool_name
    end

    # Override the description
    def description
      @tool_description
    end

    # The runner switches agents after this tool records the handoff.
    # Store handoff info in context for Runner to detect and process
    def perform(tool_context)
      # Store handoff information in context for Runner to detect
      tool_context.run_context.context[:pending_handoff] = {
        target_agent: @target_agent,
        timestamp: Time.now
      }

      build_result_message(tool_context)
    end

    private

    def resolve_description(custom_description)
      return "Transfer conversation to #{@target_agent.name}" if custom_description.nil?
      return call_with_arity(custom_description, @target_agent, @source_agent) if custom_description.respond_to?(:call)

      custom_description
    end

    def build_result_message(tool_context)
      if @result_message.respond_to?(:call)
        return call_with_arity(@result_message, @source_agent, @target_agent, tool_context)
      end
      return @result_message if @result_message
      return "This conversation was handed to #{@target_agent.name}." unless @source_agent

      "#{@source_agent.name} handed this conversation to #{@target_agent.name}."
    end

    def call_with_arity(callable, *args)
      if callable.lambda? && callable.parameters.none? { |type, _| type == :rest }
        max = callable.parameters.count { |type, _| %i[req opt].include?(type) }
        args = args.first(max)
      end
      callable.call(*args)
    end

    # NOTE: RubyLLM will handle schema generation internally when needed
    # Handoff tools have no parameters, which RubyLLM will detect automatically
  end
end
