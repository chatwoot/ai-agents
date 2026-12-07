# frozen_string_literal: true

require_relative "../../lib/agents"

RSpec.describe Agents::HandoffTool do
  let(:target_agent) { instance_double(Agents::Agent, name: "Support Agent") }
  let(:handoff_tool) { described_class.new(target_agent) }
  let(:context) { {} }

  describe "#initialize" do
    it "creates handoff tool with target agent" do
      expect(handoff_tool.target_agent).to eq(target_agent)
    end

    it "sets tool name based on target agent" do
      expect(handoff_tool.name).to eq("handoff_to_support_agent")
    end

    context "with special characters in agent name" do
      it "strips special characters from tool name" do
        agent = instance_double(Agents::Agent, name: "Billing-Agent!")
        tool = described_class.new(agent)

        expect(tool.name).to eq("handoff_to_billingagent")
      end
    end

    it "uses the default transfer description" do
      expect(handoff_tool.description).to eq("Transfer conversation to Support Agent")
    end

    it "supports a custom string description" do
      tool = described_class.new(target_agent, description: "Route to Support")

      expect(tool.description).to eq("Route to Support")
    end

    it "supports a callable description receiving target and optional source agent" do
      source_agent = instance_double(Agents::Agent, name: "Triage Agent")
      one_arg = described_class.new(
        target_agent,
        source_agent: source_agent,
        description: ->(target) { "Pass to #{target.name}" }
      )
      two_arg = described_class.new(
        target_agent,
        source_agent: source_agent,
        description: ->(target, source) { "#{source.name} -> #{target.name}" }
      )

      expect(one_arg.description).to eq("Pass to Support Agent")
      expect(two_arg.description).to eq("Triage Agent -> Support Agent")
    end
  end

  describe "#perform" do
    let(:context_hash) { {} }
    let(:tool_context) do
      instance_double(Agents::ToolContext, run_context: instance_double(Agents::RunContext, context: context_hash))
    end

    it "records the pending handoff" do
      handoff_tool.perform(tool_context)

      expect(context_hash[:pending_handoff]).to include(target_agent: target_agent)
    end

    it "names the agent that handed over the conversation" do
      source_agent = instance_double(Agents::Agent, name: "Triage Agent")
      tool = described_class.new(target_agent, source_agent: source_agent)

      expect(tool.perform(tool_context)).to eq("Triage Agent handed this conversation to Support Agent.")
    end

    it "names only the target when no source agent is given" do
      expect(handoff_tool.perform(tool_context)).to eq("This conversation was handed to Support Agent.")
    end

    it "supports a custom string result message" do
      tool = described_class.new(target_agent, result_message: "Custom handoff result")

      expect(tool.perform(tool_context)).to eq("Custom handoff result")
    end

    it "supports a callable result message receiving source, target, and optional tool context" do
      source_agent = instance_double(Agents::Agent, name: "Triage Agent")
      two_arg = described_class.new(
        target_agent,
        source_agent: source_agent,
        result_message: ->(source, target) { "#{source.name} -> #{target.name}" }
      )
      three_arg = described_class.new(
        target_agent,
        source_agent: source_agent,
        result_message: lambda { |source, target, ctx|
          pending = ctx.run_context.context[:pending_handoff][:target_agent].name
          "#{source.name} -> #{target.name} (#{pending})"
        }
      )

      expect(two_arg.perform(tool_context)).to eq("Triage Agent -> Support Agent")
      expect(three_arg.perform(tool_context)).to eq("Triage Agent -> Support Agent (Support Agent)")
    end
  end

  describe "#target_agent" do
    it "returns the target agent" do
      expect(handoff_tool.target_agent).to be(target_agent)
    end
  end
end

# TODO: HandoffResult and AgentResponse classes need to be implemented
# These were referenced in the original design but aren't part of current implementation
