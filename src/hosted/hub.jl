# A hosted project's Slate hub, in its container (hosted_containers.jl starts it). Bound to every
# interface of the container, whose port Docker publishes on the host's 127.0.0.1 alone, for the web
# server, which asks the knowledge base about every request first. Its port and project come from the
# container's environment. Kaimon is loaded so notebooks run on gated workers, which stay in the container.
# No notebook is opened at the start: each opens, and runs, when someone opens it.
#
# Agents reach the project's notebooks through the knowledge base's MCP service, which calls the hub's
# `/api/hosted/tool`: the tools are Slate's own, built here with KaimonGate's GateTool and run with its
# argument handling, against this hub.
ENV["KAIMONSLATE_HOSTED"] = "zemi"
using Kaimon, KaimonSlate, KaimonGate
const S = KaimonSlate.NotebookServer
port = parse(Int, get(ENV, "HUB_PORT", "8795"))
h = S.start_hub(; host = "0.0.0.0", port)
KaimonSlate._LIVE_PORT[] = port                      # the tools talk to this hub
const TOOLS = Dict(t.name => t for t in KaimonSlate.create_tools(KaimonGate.GateTool))
# (A Slate from before agents' tools has no route for them: the hub runs without.)
isdefined(S, :HOSTED_TOOLS) &&
    (S.HOSTED_TOOLS[] = (tool, args) -> KaimonGate._dispatch_tool_call(TOOLS[tool].handler, args; tool_name = tool))
@info "hosted hub up" port project = get(ENV, "HUB_PROJECT", "")
wait(Condition())
