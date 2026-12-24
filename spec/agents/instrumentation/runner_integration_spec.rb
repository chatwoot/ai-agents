# frozen_string_literal: true

require "webmock/rspec"
require "opentelemetry-sdk"
require_relative "../../../lib/agents"
require_relative "../../../lib/agents/instrumentation"

RSpec.describe Agents::Instrumentation do
  include OpenAITestHelper

  let(:exporter) { OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new }
  let(:provider) do
    OpenTelemetry::SDK::Trace::TracerProvider.new.tap do |tracer_provider|
      tracer_provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(exporter))
    end
  end
  let(:runner) do
    specialist = Agents::Agent.new(name: "Specialist", model: "gpt-4o")
    triage = Agents::Agent.new(name: "Triage", model: "gpt-4o", handoff_agents: [specialist])
    Agents::Runner.with_agents(triage, specialist)
  end

  before do
    setup_openai_test_config
    disable_net_connect!
    stub_chat_sequence(
      { tool_calls: [{ name: "handoff_to_specialist", arguments: "{}" }] },
      "The specialist is ready."
    )

    described_class.install(
      runner, tracer: provider.tracer("runner-integration"), trace_name: "test.run",
              span_attributes: { "langfuse.trace.tags" => '["captain_v2"]' },
              attribute_provider: ->(_ctx) { { "langfuse.user.id" => "account_1" } }
    )
  end

  after { allow_net_connect! }

  it "maps a handoff run to one root, two generations, and one tool observation" do
    result = runner.run("Please help", context: { session_id: "conversation_2" })
    spans = exporter.finished_spans
    root = spans.find { |span| span.name == "test.run" }
    generations = spans.select { |span| span.name == "test.run.generation" }
    tool = spans.find { |span| span.name == "test.run.tool.handoff_to_specialist" }

    expect(result.error).to be_nil
    expect(root.attributes).to include("langfuse.observation.input" => "Please help",
                                       "langfuse.observation.output" => "The specialist is ready.")
    expect(generations.size).to eq(2)
    expect(generations.map { |span| span.attributes["gen_ai.usage.input_tokens"] }).to all(be > 0)
    expect(generations.last.attributes).to include("langfuse.user.id" => "account_1",
                                                   "langfuse.session.id" => "conversation_2")
    expect(tool.attributes).to include("langfuse.observation.type" => "tool")
    expect(root.events.map(&:name)).to include("test.run.handoff")
  end

  it "gives both agents the same span name and records which agent ran in filterable metadata" do
    runner.run("Please help")
    agents = exporter.finished_spans.select { |span| span.name == "test.run.agent" }

    expect(agents.map { |span| span.attributes["langfuse.observation.type"] }).to eq(%w[agent agent])
    expect(agents.map { |span| span.attributes["langfuse.observation.metadata.agent_name"] })
      .to eq(%w[Triage Specialist])
  end

  it "links the tool call in the first output to the tool result in the second input" do
    runner.run("Please help")
    first, second = exporter.finished_spans.select { |span| span.name == "test.run.generation" }
    output = JSON.parse(first.attributes["langfuse.observation.output"])
    tool_call = output["tool_calls"].first
    input = JSON.parse(second.attributes["langfuse.observation.input"])

    expect(tool_call["function"]).to eq("name" => "handoff_to_specialist", "arguments" => "{}")
    expect(input).to include(output)
    expect(input).to include(hash_including("role" => "tool", "tool_call_id" => tool_call["id"],
                                            "name" => "handoff_to_specialist"))
  end

  it "exposes the trace ID on the result of a successful run" do
    result = runner.run("Please help")

    expect(result.context[:__otel_trace_id]).to eq(exporter.finished_spans.first.hex_trace_id)
  end

  it "does not expose a trace ID when the sampler drops the run" do
    provider.sampler = OpenTelemetry::SDK::Trace::Samplers::ALWAYS_OFF

    result = runner.run("Please help")

    expect(result.error).to be_nil
    expect(exporter.finished_spans).to be_empty
    expect(result.context).not_to have_key(:__otel_trace_id)
  end

  it "exposes the trace ID on the result of a failed run" do
    stub_request(:post, "https://api.openai.com/v1/chat/completions").to_return(status: 400, body: "{}")

    result = runner.run("Please help")

    expect(result.error).not_to be_nil
    expect(result.context[:__otel_trace_id]).to eq(exporter.finished_spans.first.hex_trace_id)
  end
end
