# The tools a hosted project's hub runs for agents, served as the hub describes them (`GET
# /api/hosted/tools`): Slate's own as `slate_<tool>`, each taking the project it acts in, and the
# tools the project's notebooks declare (`@agent_tool`) as `<project>_<tool>`, for the people of that
# project. The catalogs are kept in the data directory, so the tools are served while a hub sleeps,
# and a call wakes it (`hosted_tool`). A hub's catalog is read again when it starts, every minute
# while it runs, after an agent changes one of its notebooks, and when its Agent panel opens an agent.

"A tool a hosted hub runs for agents, as the knowledge base serves it."
struct HubTool
    "Its name as served: `slate_read`, `urs_fib_table`."
    name::String
    "The project whose notebook declares it; `\"\"` for Slate's own, whose calls name the project."
    project::String
    "Its name at the hub."
    tool::String
    "The notebook declaring it (`\"\"` for Slate's own)."
    notebook::String
    "How far its caller must reach the project: `VIEW` or `CONTRIBUTE`."
    level::Int
    description::String
    schema::Dict{String,Any}
end
Base.:(==)(a::HubTool, b::HubTool) = all(getfield(a, f) == getfield(b, f) for f in fieldnames(HubTool))

"The hub tools served now, by name."
const HUB_TOOLS = Ref(Dict{String,HubTool}())

"The latest catalogs: `slate`, Slate's tools as the latest hub described them, and `notebooks`, each project's notebooks' tools."
const HUB_CATALOGS = Dict{String,Any}("slate" => Any[], "notebooks" => Dict{String,Any}())
const HUB_TOOLS_LOCK = ReentrantLock()

hub_tools_file(c::Config) = joinpath(c.data_dir, "hosted", "tools.json")

"""
    hub_tools(catalogs) -> Vector{HubTool}

The tools to serve from `catalogs` (see `HUB_CATALOGS`). A notebook's tool is named for its project,
and for its notebook too when another of the project's notebooks declares one of the same name.
"""
function hub_tools(catalogs::AbstractDict)
    out = HubTool[]
    for t in get(catalogs, "slate", Any[])
        schema = Dict{String,Any}(string(k) => v for (k, v) in get(t, "schema", Dict()))
        props = Dict{String,Any}(string(k) => v for (k, v) in get(schema, "properties", Dict()))
        props["project"] = Dict{String,Any}("type" => "string", "description" => "The key of the project whose notebook it is.")
        schema["properties"] = props
        schema["required"] = unique!(["project"; String.(get(schema, "required", String[]))])
        push!(out, HubTool("slate_" * t["name"], "", t["name"], "", CONTRIBUTE,
                           string(get(t, "description", "")) * "\n\nRuns on the hub of `project`, on its notebooks.", schema))
    end
    taken = Set(t.name for t in TOOLS[])
    for (p, tools) in sort!(collect(get(catalogs, "notebooks", Dict())); by = first)
        names = [string(get(t, "name", "")) for t in tools]
        for t in tools
            name, nb = string(t["name"]), string(get(t, "notebook", ""))
            stem = replace(splitext(nb)[1], r"[^A-Za-z0-9_]" => "_")
            served = lowercase(p) * "_" * (count(==(name), names) > 1 ? stem * "_" : "") * name
            served in taken && continue
            push!(taken, served)
            about = strip(string(get(t, "description", "")))
            push!(out, HubTool(served, p, name, nb, get(t, "access", "") == "view" ? VIEW : CONTRIBUTE,
                               (isempty(about) ? "" : about * "\n\n") * "Offered by notebook `$nb` of project $p, and run in it on the project's server.",
                               Dict{String,Any}(string(k) => v for (k, v) in get(t, "schema", Dict("type" => "object", "properties" => Dict())))))
        end
    end
    return out
end

"Run hub tool `t` with `args` for the person the agent works for: its answer."
function call_hub_tool(t::HubTool, args::AbstractDict)
    a = Dict{String,Any}(string(k) => v for (k, v) in args)
    isempty(t.project) || return hosted_tool(t.project, t.notebook, t.tool, a; level = t.level, declared = true)
    project, notebook = string(pop!(a, "project", "")), string(pop!(a, "notebook", ""))
    isempty(project) && return "⛔ Name the project whose notebook it is"
    return hosted_tool(project, notebook, t.tool, a; level = t.level)
end

"Hub tool `t` built with KaimonGate's `GateTool` type: its schema as the hub gave it, its arguments passed on as they come."
gate_tool(GateTool, t::HubTool) =
    GateTool(t.name, args -> refusing(() -> call_hub_tool(t, args)); schema = t.schema, description = t.description,
             timeout_ms = 1000HUB_START_WAIT)

"Whether gate `g` serves tools with schemas of their own, and can take tools back."
gate_takes_schemas(g::Module) = isdefined(g, :remove_tools!)

"""
    serve_hub_tools!(tools)

Serve `tools` as the hub tools, through the gate serving the knowledge base's tools when it runs:
those no longer among them are taken back, and new or changed ones served.
"""
function serve_hub_tools!(tools::Vector{HubTool})
    new = Dict(t.name => t for t in tools)
    old = lock(HUB_TOOLS_LOCK) do
        o = HUB_TOOLS[]
        HUB_TOOLS[] = new
        o
    end
    g = GATE[]
    (g === nothing || !gate_takes_schemas(g) || !Base.invokelatest(g._running)) && return nothing
    gone = [n for n in keys(old) if !haskey(new, n)]
    changed = [t for t in tools if get(old, t.name, nothing) != t]
    isempty(gone) || Base.invokelatest(g.remove_tools!, gone)
    isempty(changed) || Base.invokelatest(g.serve; tools = [gate_tool(g.GateTool, t) for t in changed], force = true)
    return nothing
end

"""
    load_hub_tools!(kb) -> Vector{HubTool}

Take up the catalogs kept in `kb`'s data directory; the hub tools they give, to serve (`serve_hub_tools!`).
"""
function load_hub_tools!(kb::KB)
    f = hub_tools_file(kb.config)
    saved = isfile(f) ? (try JSON.parsefile(f) catch; nothing end) : nothing
    return lock(HUB_TOOLS_LOCK) do
        if saved isa AbstractDict
            HUB_CATALOGS["slate"] = get(saved, "slate", Any[])
            HUB_CATALOGS["notebooks"] = Dict{String,Any}(get(saved, "notebooks", Dict()))
        end
        hub_tools(HUB_CATALOGS)
    end
end

"""
    refresh_hub_tools!(kb, project) -> Bool

Read `project`'s hub's catalog of tools, keep it, and serve the tools it changes. Whether the hub
answered with one (a hub from before catalogs does not).
"""
function refresh_hub_tools!(kb::KB, project::AbstractString)
    s = hosted_slate(kb)
    p = uppercase(String(project))
    (s === nothing || !(p in s.projects)) && return false
    address, secret = get(s.hubs, p, ""), slate_hub_secret(s, p)
    (isempty(address) || isempty(secret)) && return false
    r = try
        HTTP.get(address * "/api/hosted/tools", ["X-Zemi-Hub-Secret" => secret];
                 connect_timeout = 3, readtimeout = 30, retry = false, status_exception = false)
    catch
        nothing
    end
    (r === nothing || r.status != 200) && return false
    c = try JSON.parse(String(r.body)) catch; nothing end
    c isa AbstractDict || return false
    tools = lock(HUB_TOOLS_LOCK) do
        slate = get(c, "tools", Any[])
        isempty(slate) || (HUB_CATALOGS["slate"] = slate)
        HUB_CATALOGS["notebooks"][p] = get(c, "notebook_tools", Any[])
        write_private(hub_tools_file(kb.config), JSON.json(HUB_CATALOGS))
        hub_tools(HUB_CATALOGS)
    end
    serve_hub_tools!(tools)
    return true
end

"Read the catalogs of the hosted hubs that answer, in the background."
refresh_running_hub_tools!(kb::KB) =
    (s = hosted_slate(kb); s === nothing ? String[] :
     [p for p in s.projects if hub_answer(s, p) !== nothing && refresh_hub_tools!(kb, p)])

"""
    hub_mcp_tools(caller) -> Vector{String}

The hub tools `caller` may use over `/mcp`, by their full names: Slate's to those who change work in
projects, and a notebook's to those who reach its project as far as the tool asks.
"""
function hub_mcp_tools(caller::Caller)
    tools = lock(() -> collect(values(HUB_TOOLS[])), HUB_TOOLS_LOCK)
    k = isempty(tools) ? nothing : kb()
    return ["$MCP_NAMESPACE.$(t.name)" for t in tools
            if isempty(t.project) ? can(caller, "tasks.edit") : project_access(k, caller, t.project) >= t.level]
end

"The hub tools served for project `project`: Slate's, then those its notebooks declare."
project_hub_tools(project::AbstractString) =
    sort!(filter(t -> isempty(t.project) || t.project == uppercase(String(project)),
                 lock(() -> collect(values(HUB_TOOLS[])), HUB_TOOLS_LOCK)); by = t -> (!isempty(t.project), t.name))
