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
    def initialize(target_agent, source_agent: nil)
      @target_agent = target_agent
      @source_agent = source_agent

      # Set up the tool with a standardized name and description
      @tool_name = "handoff_to_#{Helpers::NameNormalizer.to_tool_name(target_agent.name)}"
      @tool_description = "Pass the conversation to the AI agent #{target_agent.name}. " \
                          "This is an internal step, and no person is involved."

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

      "#{handover_sentence} #{next_step_instructions}"
    end

    private

    # The next agent reads this result, so it says who handed over the conversation.
    # Without it, an agent that just received a conversation back can hand it straight back.
    def handover_sentence
      return "This conversation was handed to #{@target_agent.name}." unless @source_agent

      "#{@source_agent.name} handed this conversation to #{@target_agent.name}."
    end

    # Models read a bare handover as a transfer to a person and promise one in their reply,
    # so the result says that no person joined and what the receiving agent should do next.
    def next_step_instructions
      "No person has joined the conversation. #{@target_agent.name} must now reply to the customer, " \
        "or bring in a person with a tool if one is needed. " \
        "Pass the conversation to another AI agent only if the request clearly belongs to that agent's role."
    end

    # NOTE: RubyLLM will handle schema generation internally when needed
    # Handoff tools have no parameters, which RubyLLM will detect automatically
  end
end
