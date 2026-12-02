# Tools for agents to work in a hosted project's Slate notebooks (hosted_slate.jl), served with the
# knowledge base's own tools and over /mcp. The knowledge base checks that the person the agent works
# for contributes to the project, starts the project's hub when it is asleep, and calls the hub on its
# address on this machine with the secret the two share (`/api/hosted/tool`). The hub runs Slate's own
# notebook tools on the notebook, so cells run on the project's server, and people with the notebook
# open see the agent's changes.

"How long a tool waits for a sleeping hub to start, in seconds."
const HUB_START_WAIT = 300

"""
    hosted_tool(project, notebook, tool, args) -> String

Run Slate's notebook tool `tool` with `args` on `notebook` (a file of hosted project `project`, by its
name) for the person the agent works for, or `"list"` the project's notebooks; the tool's answer.
"""
function hosted_tool(project::AbstractString, notebook::AbstractString, tool::AbstractString, args::AbstractDict = Dict{String,Any}())
    key = tool_needs(project, CONTRIBUTE)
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
    r = HTTP.post(address * "/api/hosted/tool",
                  ["Content-Type" => "application/json", "X-Zemi-Hub-Secret" => slate_hub_secret(s, key),
                   "X-Zemi-User" => string(something(who.user_id, "")), "X-Zemi-Name" => tool_actor().name],
                  JSON.json(Dict("tool" => tool, "notebook" => notebook, "args" => args));
                  status_exception = false, retry = false, connect_timeout = 10, readtimeout = 900)
    body = try JSON.parse(String(r.body)) catch; Dict{String,Any}() end
    r.status == 200 || return "⛔ " * string(get(body, "error", "The hub answered $(r.status)"))
    tool == "list" && return notebooks_answer(key, get(body, "notebooks", Any[]))
    return string(get(body, "result", ""))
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
by its file name, with its title and who has it open. The notebook tools take a notebook by that name.
"""
notebooks_tool(project::String)::String = refusing(() -> hosted_tool(project, "", "list"))
tool!("notebooks", notebooks_tool; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_read(project::String, notebook::String; cells::String="") -> String

Read `notebook` (its file name) of project `project`: its outline, or with `cells` (ids, comma
separated) those cells in full with their outputs. Cells run on the project's server.
"""
notebook_read(project::String, notebook::String; cells::String = "")::String =
    refusing(() -> hosted_tool(project, notebook, "read", Dict("cells" => cells)))
tool!("notebook_read", notebook_read; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_add_cell(project::String, notebook::String, source::String; after::String="", kind::String="code",
                      id::String="", run::Bool=true) -> String

Add a cell to `notebook` of project `project`: `source` its text, after cell `after` (at the end when
empty), of `kind` code or md, named `id`. With `run`, it runs on the project's server. People with the
notebook open see it as it is added.
"""
notebook_add_cell(project::String, notebook::String, source::String; after::String = "", kind::String = "code",
                  id::String = "", run::Bool = true)::String =
    refusing(() -> hosted_tool(project, notebook, "add_cell",
                               Dict("source" => source, "after" => after, "kind" => kind, "id" => id, "run" => run)))
tool!("notebook_add_cell", notebook_add_cell; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_edit_cell(project::String, notebook::String, cell::String, source::String) -> String

Replace the text of cell `cell` in `notebook` of project `project` with `source`; the cell and those
reading it run again on the project's server.
"""
notebook_edit_cell(project::String, notebook::String, cell::String, source::String)::String =
    refusing(() -> hosted_tool(project, notebook, "edit_cell", Dict("cell" => cell, "source" => source)))
tool!("notebook_edit_cell", notebook_edit_cell; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_run(project::String, notebook::String, cell::String) -> String

Run cell `cell` of `notebook` in project `project` on the project's server, and the cells it makes stale.
"""
notebook_run(project::String, notebook::String, cell::String)::String =
    refusing(() -> hosted_tool(project, notebook, "run", Dict("cell" => cell)))
tool!("notebook_run", notebook_run; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_view(project::String, notebook::String, cell::String) -> String

What cell `cell` of `notebook` in project `project` shows: its output, with figures as images.
"""
notebook_view(project::String, notebook::String, cell::String)::String =
    refusing(() -> hosted_tool(project, notebook, "view", Dict("cell" => cell)))
tool!("notebook_view", notebook_view; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_inspect(project::String, notebook::String, cell::String) -> String

Cell `cell` of `notebook` in project `project` in detail: its state, what it reads and writes, its
errors and how long it ran.
"""
notebook_inspect(project::String, notebook::String, cell::String)::String =
    refusing(() -> hosted_tool(project, notebook, "inspect", Dict("cell" => cell)))
tool!("notebook_inspect", notebook_inspect; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_rename_cell(project::String, notebook::String, cell::String, newid::String) -> String

Rename cell `cell` of `notebook` in project `project` to `newid`.
"""
notebook_rename_cell(project::String, notebook::String, cell::String, newid::String)::String =
    refusing(() -> hosted_tool(project, notebook, "rename_cell", Dict("cell" => cell, "newid" => newid)))
tool!("notebook_rename_cell", notebook_rename_cell; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)

"""
    notebook_delete_cell(project::String, notebook::String, cell::String) -> String

Delete cell `cell` from `notebook` of project `project`.
"""
notebook_delete_cell(project::String, notebook::String, cell::String)::String =
    refusing(() -> hosted_tool(project, notebook, "delete_cell", Dict("cell" => cell)))
tool!("notebook_delete_cell", notebook_delete_cell; need = "tasks.edit", timeout_ms = 1000HUB_START_WAIT)
