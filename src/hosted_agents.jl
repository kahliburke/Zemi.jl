# The Agent panel of a hosted project's notebook pages. Its hub has no Kaimon service of its own: it
# asks the knowledge base's, at `/.zemi/agent` on its host, with the secret the two share, naming the
# person who asked and the notebook (see hosted_slate.jl). The knowledge base opens the agent in its
# own Kaimon, for that person and with their access (`act_for!`), in a folder of its own, with the
# tools the project's hub runs (hub_tools.jl) and the reading tools alone. It passes the agent's events on to
# the hub, which shows them in the panel.

"The Kaimon agent tools a hosted hub's Agent panel calls."
const HOSTED_AGENT_CALLS = ("agent_open", "agent_send", "agent_status", "agent_interrupt", "agent_close", "agent_set_model")

"The agents opened for hosted hubs, by id: `(; project, notebook)`."
const HOSTED_AGENTS = Dict{String,NamedTuple}()
const HOSTED_AGENTS_LOCK = ReentrantLock()

"How often an agent's new events are sent to its hub, in seconds."
const AGENT_EVENTS_EVERY = 0.5

"How long an agent is kept while its hub does not take its events, in seconds."
const AGENT_HUB_GONE = 300

"The reading tools an agent working in a hosted project's notebook has beside the notebook tools."
const HOSTED_READING_TOOLS = ("search", "read", "paper", "similar", "papers", "records")

"""
    hosted_agent_tools(project) -> Vector{String}

The tools of an agent working in a notebook of hosted project `project`, as its MCP client names
them: `notebooks`, the tools the project's hub runs (Slate's, and those its notebooks declare; see
hub_tools.jl), and the reading tools.
"""
hosted_agent_tools(project::AbstractString) =
    ["mcp__kaimon__$(MCP_NAMESPACE)_" * t for t in
     ["notebooks"; [t.name for t in project_hub_tools(project)]; collect(HOSTED_READING_TOOLS)]]

"Whether a docstring's paragraph `x` is a signature, `f(x::Int) -> String`, or a code fence, rather than prose."
is_signature(x::AbstractString) =
    occursin(r"^\s*```", x) || occursin(r"^\s*[A-Za-z_][\w!.]*\(.*\)(\s*(->|::)\s*.+)?\s*$", x)

"What an agent working in notebook `notebook` of hosted project `project` is told of its work."
function hosted_agent_system(project::AbstractString, notebook::AbstractString)
    offered = filter(t -> !isempty(t.project), project_hub_tools(project))
    io = IOBuffer()
    print(io, """
        You build and edit a live, reactive Julia notebook with the people of project $project, in their
        notebook `$notebook`, kept on the project's server. People with it open see your changes as you make
        them, and cells run on the project's server.

        Work on it through Slate's notebook tools, `slate_…`, each naming project "$project" and notebook
        "$notebook": `slate_read` for its outline, or with `cells` those cells in full with their outputs;
        `slate_add_cell`, `slate_edit_cell`, `slate_rename_cell` and `slate_delete_cell` to change it;
        `slate_run` to run a cell; `slate_view` for what a cell shows, figures included; `slate_inspect` for
        a cell's state, what it reads and writes, and its errors; `slate_eval` to try code in the notebook's
        worker without making a cell; `slate_pkg` for the notebook's packages; and `slate_api` for Slate's
        own helpers (charts, controls, tables), which package docs do not cover. Where Slate's answers name
        a tool `slate_<x>` or `slate.<x>`, it is yours of that name.

        Orient with the outline, then read the cells you need. Add or edit one cell at a time and look at
        what it returns; fix errors before going on. Cells are reactive: a cell runs again when a value it
        reads changes, so define a value once and read it elsewhere. Give cells meaningful ids. Plot with
        CairoMakie.
        """)
    if any(t -> t.name == "slate_spec_ask", project_hub_tools(project))
        print(io, """

            When what to do turns on something only the person you work with can tell you, a value a tool
            needs that they did not give or a choice between approaches, ask them with `slate_spec_ask`
            rather than guessing: it shows the question in their Agent panel and waits for the answer. Give
            the alternatives as `options` when you know them, and they pick one.
            """)
    end
    if !isempty(offered)
        println(io, "
The project's notebooks offer these tools of their own, each run in its notebook:")
        for t in offered
            about = first(filter(x -> !isempty(strip(x)) && !is_signature(x), split(t.description, "\n\n")))
            println(io, "- `", t.name, "` (", t.notebook, "): ", strip(about))
        end
    end
    print(io, """

        The knowledge base's search and reading tools find the group's papers and records, to cite or draw
        on. Your folder is for notes of your own; the notebook is changed only through the notebook tools.
        """)
    return String(take!(io))
end

"""
    hosted_agent_response(kb, req, project) -> HTTP.Response

`POST /.zemi/agent` `{tool, args, user, notebook}` on hosted project `project`'s hub host, from its hub
with the secret the two share: Kaimon's agent tool `tool` for the hub's Agent panel, as `{reply}`,
Kaimon's answer. An agent is opened and sent to only for `user`, a contributor to the project, and
acts for them; the others are for an agent opened for the project's hub.
"""
function hosted_agent_response(kb::KB, req::HTTP.Request, project::AbstractString)
    hosted_hub_secret(kb, req, project) || return json_response(Dict("error" => "Not this project's hub"); status = 403)
    body = try JSON.parse(String(req.body)) catch; nothing end
    body isa AbstractDict || return json_response(Dict("error" => "Send JSON"); status = 400)
    tool = string(get(body, "tool", ""))
    tool in HOSTED_AGENT_CALLS || return json_response(Dict("error" => "Not an agent tool here: $tool"); status = 400)
    args = Dict{String,Any}(string(k) => v for (k, v) in something(get(body, "args", nothing), Dict{String,Any}()))
    uid = tryparse(Int, string(get(body, "user", "")))
    who = (uid === nothing || ismissing(scalar(kb, "SELECT id FROM users WHERE id = ?", (uid,)))) ? ANONYMOUS :
          account_caller(kb, uid, :session)
    contributes = who.via != :anonymous && project_access(kb, who, project) >= CONTRIBUTE
    try
        if tool == "agent_open"
            contributes || return json_response(Dict("error" => "Agents work here for the project's contributors"); status = 403)
            notebook = string(get(body, "notebook", ""))
            occursin(r"^[^/\\.][^/\\]*\.jl$", notebook) || return json_response(Dict("error" => "Name the notebook"); status = 400)
            aid = open_hosted_agent!(kb, project, notebook, who; hub_id = string(get(args, "id", "")),
                                     model = string(get(args, "model", "")))
            return json_response(Dict("reply" => JSON.json(Dict("agent_id" => aid))))
        end
        aid = string(get(args, "agent_id", ""))
        a = lock(() -> get(HOSTED_AGENTS, aid, nothing), HOSTED_AGENTS_LOCK)
        (a === nothing || a.project != project) && return json_response(Dict("error" => "No agent $aid for $(project)'s hub"); status = 404)
        if tool == "agent_send"
            contributes || return json_response(Dict("error" => "Agents work here for the project's contributors"); status = 403)
            act_for!(aid, who)                   # it works for whoever asked it last
        end
        reply = AGENT_CALL[](Symbol(tool), args)
        tool == "agent_close" && forget_hosted_agent!(aid)
        return json_response(Dict("reply" => reply isa AbstractString ? String(reply) : JSON.json(reply)))
    catch e
        e isa InterruptException && rethrow()
        @warn "A hosted hub's agent call failed" project tool exception = e
        return json_response(Dict("error" => first(client_message(e), 400)); status = 500)
    end
end

"""
    open_hosted_agent!(kb, project, notebook, who; hub_id, model) -> String

Open the agent for the Agent panel of `notebook` on hosted project `project`'s hub, `hub_id` its id
there, working for `who`; its id. One open already is closed first. Its events go to the hub.
"""
function open_hosted_agent!(kb::KB, project::AbstractString, notebook::AbstractString, who::Caller;
                            hub_id::AbstractString, model::AbstractString)
    slug = replace(hub_id, r"[^A-Za-z0-9_-]" => "")
    isempty(slug) && error("The hub gave the agent no id")
    aid = "zemi-hosted-" * lowercase(project) * "-" * slug
    if lock(() -> haskey(HOSTED_AGENTS, aid), HOSTED_AGENTS_LOCK)
        try AGENT_CALL[](:agent_close, Dict{String,Any}("agent_id" => aid)) catch end
        forget_hosted_agent!(aid)
    end
    # The hub has the notebook open, so it answers: its tools as they are now.
    try
        refresh_hub_tools!(kb, project)
    catch e
        @warn "A hosted hub's tools were not read for its agent" project exception = e
    end
    dir = agents_dir("hosted", project, slug)
    mkpath(dir)
    log = joinpath(kaimon_cache(), "agents", "$aid.events.jsonl")
    act_for!(aid, who)
    aid = open_agent(dir; id = aid, model = isempty(model) ? "sonnet" : model, tools = hosted_agent_tools(project),
                     system = hosted_agent_system(project, notebook))
    lock(() -> (HOSTED_AGENTS[aid] = (; project = String(project), notebook = String(notebook))), HOSTED_AGENTS_LOCK)
    # Kaimon starts the agent's event log afresh when it opens it.
    follow_hosted_agent!(kb, project, aid, log, 0)
    return aid
end

"Forget hosted agent `aid`: it no longer acts for anyone, and its events are no longer sent."
forget_hosted_agent!(aid::AbstractString) =
    (lock(() -> delete!(HOSTED_AGENTS, String(aid)), HOSTED_AGENTS_LOCK); stop_acting!(aid); nothing)

"""
    follow_hosted_agent!(kb, project, aid, log, from)

Send hosted agent `aid`'s events, as Kaimon logs them to `log` from byte `from` on, to project
`project`'s hub (`/api/hosted/agent-events`), while the agent is open. One whose hub has not taken its
events for [`AGENT_HUB_GONE`](@ref) seconds, the hub having stopped, is closed.
"""
function follow_hosted_agent!(kb::KB, project::AbstractString, aid::AbstractString, log::AbstractString, from::Integer)
    s = hosted_slate(kb)
    address, secret = get(s.hubs, project, ""), slate_hub_secret(s, project)
    (isempty(address) || isempty(secret)) && return nothing
    Threads.@spawn begin
        pos, failing = Int(from), 0.0
        while lock(() -> haskey(HOSTED_AGENTS, aid), HOSTED_AGENTS_LOCK)
            sleep(AGENT_EVENTS_EVERY)
            try
                isfile(log) || continue
                filesize(log) < pos && (pos = 0)          # started afresh: the agent was opened again
                filesize(log) > pos || continue
                chunk = open(io -> (seek(io, pos); read(io, String)), log)
                cut = findlast(==('\n'), chunk)
                cut === nothing && continue
                events = Any[]
                for line in eachsplit(chunk[1:cut], '\n'; keepempty = false)
                    e = try JSON.parse(line) catch; nothing end
                    e isa AbstractDict && push!(events, e)
                end
                r = HTTP.post(address * "/api/hosted/agent-events", ["Content-Type" => "application/json", "X-Zemi-Hub-Secret" => secret],
                              JSON.json(Dict("agent_id" => aid, "events" => events)); status_exception = false, retry = false,
                              connect_timeout = 5, readtimeout = 30)
                r.status == 200 || error("the hub answered $(r.status)")
                pos += cut
                failing = 0.0
            catch e
                e isa InterruptException && rethrow()
                failing == 0 && (failing = time())
                if time() - failing > AGENT_HUB_GONE
                    @warn "Closing a hosted hub's agent: its hub has not taken its events" project aid exception = e
                    try AGENT_CALL[](:agent_close, Dict{String,Any}("agent_id" => aid)) catch end
                    forget_hosted_agent!(aid)
                end
            end
        end
    end
    return nothing
end
