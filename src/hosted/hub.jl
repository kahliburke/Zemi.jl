# A hosted project's Slate hub, in its container (hosted_containers.jl starts it). Bound to every
# interface of the container, whose port Docker publishes on the host's 127.0.0.1 alone, for the web
# server, which asks the knowledge base about every request first. Its port and project come from the
# container's environment. Kaimon is loaded so notebooks run on gated workers, which stay in the container.
# No notebook is opened at the start: each opens, and runs, when someone opens it.
ENV["KAIMONSLATE_HOSTED"] = "zemi"
using Kaimon, KaimonSlate
const S = KaimonSlate.NotebookServer
port = parse(Int, get(ENV, "HUB_PORT", "8795"))
h = S.start_hub(; host = "0.0.0.0", port)
@info "hosted hub up" port project = get(ENV, "HUB_PROJECT", "")
wait(Condition())
