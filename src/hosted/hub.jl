# A hosted project's Slate hub, in its container (hosted_containers.jl starts it). Bound to every
# interface of the container, whose port Docker publishes on the host's 127.0.0.1 alone, for the web
# server, which asks the knowledge base about every request first. Its port and project come from the
# container's environment. Kaimon is loaded so notebooks run on gated workers, which stay in the container.
# No notebook is opened at the start: each opens, and runs, when someone opens it.
#
# Agents reach the project's notebooks through the knowledge base's MCP service, which calls the hub's
# `/api/hosted/tool`: the tools are Slate's own, run with KaimonGate's argument handling, against this
# hub. They are built with a stand-in for KaimonGate's tool type: built with the real one, Slate takes
# Kaimon to be hosting it and starts a hub of its own.
ENV["KAIMONSLATE_HOSTED"] = "zemi"
ENV["KAIMONSLATE_NO_AUTOINDEX"] = "1"      # indexing packages' docs needs a Kaimon service of its own
# The project's depot's scratch spaces, where an image that carries the hub's environment points its own
# (Slate fixes their paths when it is compiled, there: see setup.jl).
mkpath(joinpath(first(DEPOT_PATH), "scratchspaces"))
using Kaimon, KaimonSlate, KaimonGate
const S = KaimonSlate.NotebookServer

module HostedTools
struct GateTool
    name::String
    handler::Function
end
GateTool(name, handler; timeout_ms = nothing) = GateTool(String(name), handler)
# What Slate's tools ask of the gate serving them: no MCP session here, nor progress to pass on.
current_caller() = nothing
current_agent_id() = nothing
progress(msg) = nothing
is_cancelled() = false
stash(key, val) = nothing
end

port = parse(Int, get(ENV, "HUB_PORT", "8795"))
h = S.start_hub(; host = "0.0.0.0", port)
KaimonSlate._HUB[] = h                               # the tools work on this hub's notebooks
KaimonSlate._LIVE_PORT[] = port
const TOOLS = Dict(t.name => t for t in KaimonSlate.create_tools(HostedTools.GateTool))
# (A Slate from before agents' tools has no route for them: the hub runs without.)
isdefined(S, :HOSTED_TOOLS) &&
    (S.HOSTED_TOOLS[] = (tool, args) -> KaimonGate._dispatch_tool_call(TOOLS[tool].handler, args; tool_name = tool))
# What the knowledge base serves them as: their descriptions and schemas, reflected as Kaimon does.
isdefined(S, :HOSTED_TOOL_INFO) && (S.HOSTED_TOOL_INFO[] = function (tool)
    meta = KaimonGate._reflect_tool(KaimonGate.GateTool(tool, TOOLS[tool].handler))
    (; description = string(get(meta, "description", "")), schema = Kaimon._reflect_to_schema(meta))
end)
# The Agent panel's agents run at the knowledge base (hosted_agents.jl), which has the Kaimon service.
isdefined(S, :hosted_agent_call) && (S._AGENT_SERVICE[] = (tool, args) -> S.hosted_agent_call(h, tool, args))
@info "hosted hub up" port project = get(ENV, "HUB_PROJECT", "")
wait(Condition())
