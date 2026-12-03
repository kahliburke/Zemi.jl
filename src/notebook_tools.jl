# Agents work in a hosted project's Slate notebooks (hosted_slate.jl) through the tools its hub runs,
# served with the knowledge base's own tools and over /mcp (hub_tools.jl), and `notebooks` lists them.
# The knowledge base checks that the person the agent works for reaches the project, starts the
# project's hub when it is asleep, and calls the hub on its address on this machine with the secret
# the two share (`/api/hosted/tool`). The hub runs the tool on the notebook, so cells run on the
# project's server, and people with the notebook open see the agent's changes.

"How long a tool waits for a sleeping hub to start, in seconds."
const HUB_START_WAIT = 300

"How long a hub's tool may take, in seconds: longer than a question the agent asks waits for its person (Slate's `ASK_TIMEOUT`)."
const HUB_TOOL_WAIT = 1200

"How often a tool says it is still waiting on its hub, in seconds, so a long one is not taken for a silent one."
const HUB_TOOL_PROGRESS = 30

"Slate's tools that change a notebook's cells, and so may change the tools it declares."
const NOTEBOOK_CHANGES = ("add_cell", "edit_cell", "delete_cell", "rename_cell")

"""
    hosted_tool(project, notebook, tool, args; level = CONTRIBUTE, declared = false) -> String

Run Slate's notebook tool `tool` with `args` on `notebook` (a file of hosted project `project`, by its
name) for the person the agent works for, who must reach the project at `level`, or `"list"` the
project's notebooks; the tool's answer. With `declared`, `tool` is one the notebook declares
(hub_tools.jl). A tool that changes a notebook has the hub's catalog of tools read again after it.
"""
function hosted_tool(project::AbstractString, notebook::AbstractString, tool::AbstractString, args::AbstractDict = Dict{String,Any}();
                     level::Integer = CONTRIBUTE, declared::Bool = false)
    key = tool_needs(project, level)
    s = hosted_slate(kb())
    (s === nothing || !(key in s.projects)) && return "⛔ $(key)'s notebooks are not kept on a hub of this knowledge base"
    address = get(s.hubs, key, "")
    isempty(address) && return "⛔ $(key)'s hub has no address on this machine in the configuration"
    if hub_answer(s, key) === nothing
        s.containers === nothing && return "⛔ $(key)'s hub does not answer"
        start_hub!(kb(), key)
        tool_progress("Starting $(key)'s hub")
        t0 = time()
        while hub_answer(s, key) === nothing
            st = hub_state(key)
            st.state === :failed && return "⛔ $(key)'s hub did not start: $(st.error)"
            time() - t0 > HUB_START_WAIT && return "⛔ $(key)'s hub has not started after $(HUB_START_WAIT) s"
            pause(2)
        end
    end
    hub_active!(key)
    who = tool_caller()
    headers = ["Content-Type" => "application/json", "X-Zemi-Hub-Secret" => slate_hub_secret(s, key),
               "X-Zemi-User" => string(something(who.user_id, "")), "X-Zemi-Name" => tool_actor().name]
    call = Threads.@spawn HTTP.post(address * "/api/hosted/tool", headers,
                                    JSON.json(Dict("tool" => tool, "notebook" => notebook, "args" => args, "declared" => declared));
                                    status_exception = false, retry = false, connect_timeout = 10, readtimeout = HUB_TOOL_WAIT)
    # A cell that runs long, or a question waiting for its person, says nothing for minutes.
    r = await_saying(s -> tool_progress("Waiting on $(key)'s hub: $s s"), call, HUB_TOOL_PROGRESS)
    body = try JSON.parse(String(r.body)) catch; Dict{String,Any}() end
    r.status == 200 || return "⛔ " * string(get(body, "error", "The hub answered $(r.status)"))
    tool == "list" && return notebooks_answer(key, get(body, "notebooks", Any[]))
    !declared && tool in NOTEBOOK_CHANGES && Threads.@spawn try
        refresh_hub_tools!(kb(), key)
    catch e
        @warn "Reading a hub's tools after a change failed" project = key exception = e
    end
    return string(get(body, "result", ""))
end

"Wait for task `t`, calling `say(seconds)` every `every` seconds while it runs; what it returns, or what it threw."
function await_saying(say, t::Task, every::Real)
    t0 = time()
    while timedwait(() -> istaskdone(t), every) === :timed_out
        say(round(Int, time() - t0))
    end
    try
        return fetch(t)
    catch e
        throw(e isa TaskFailedException ? e.task.exception : e)
    end
end

function notebooks_answer(key, nbs)
    isempty(nbs) && return "$(key) keeps no notebooks on its hub yet."
    lines = ["$(key)'s notebooks, the latest changed first. Name one by its file name in the notebook tools."]
    for n in nbs
        people = get(n, "people", Any[])
        push!(lines, "- $(get(n, "name", ""))" * (isempty(get(n, "title", "")) ? "" : ": $(n["title"])") *
                     (isempty(people) ? "" : " (open now: $(join(people, ", ")))"))
    end
    return join(lines, "\n")
end

"""
    notebooks(project::String) -> String

The Slate notebooks project `project` (its key) keeps on its hub on the knowledge base's server, each
by its file name, with its title and who has it open. Slate's tools (`slate_read`, `slate_add_cell`,
…) take a notebook by that name.
"""
notebooks_tool(project::String)::String = refusing(() -> hosted_tool(project, "", "list"))
tool!("notebooks", notebooks_tool; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)
