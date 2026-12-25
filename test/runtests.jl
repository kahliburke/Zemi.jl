using Test
using Zemi
# Kaimon, so its extension loads: agents and tools are tested with it, through stand-ins.
import Kaimon
using Zemi: Span, TextLine, RawBlock, parse_blocks, keyword_query, point_id,
    parse_arxiv_feed, split_long, CHUNK_MAX, query, scalar, compose_accents

const K = Zemi
# The mutool Zemi carries, for making test PDFs.
const MUTOOL = K.mutool(K.Config())
# Nothing of the person running the tests is read: their config, its settings and the keys saved
# beside it, their OpenCode login (under XDG_DATA_HOME) and key, or the Kaimon they run. Testsets that
# need a config or Kaimon's folders set their own.
ENV["ZEMI_CONFIG"] = joinpath(mktempdir(), "config.toml")
ENV["KAIMON_CONFIG_DIR"] = joinpath(mktempdir(), "kaimon")
ENV["XDG_DATA_HOME"] = mktempdir()
delete!(ENV, "OPENCODE_API_KEY")
# Whoever runs a test's knowledge base for themselves (see `owner`): not the person running the tests.
ENV["ZEMI_OWNER_NAME"] = "Rowan"
ENV["ZEMI_OWNER_EMAIL"] = "rowan@example.org"
# Uploads are not looked up in OpenAlex here; the look-up is tested with a stand-in.
K.UPLOAD_LOOKUP[] = (p; contact = "") -> nothing
K.DOI_COPIES[] = (doi; contact = "") -> (; arxiv = nothing, pdfs = String[])
K.ARXIV_TITLE_SEARCH[] = (title, c) -> K.PaperMeta[]
# OpenCode is not asked what its models take in: a test that needs it says.
K.OPENCODE_MODELS[] = provider -> ""
# The Zotero prescreen leaves each item to its Zotero type, unless a test sorts them.
K.ZOTERO_PRESCREEN[] = (kb, items, notes) -> Dict(String(it["key"]) => (; as = "", type = "", sure = true, why = "") for it in items)
include("s3_standin.jl")

# A span of body text at the given position; widths are rough, which is all layout needs.
span(x, y, text; size = 10.0, font = "CMR10", bold = false, italic = false) =
    Span(x, y, x + 0.5 * size * length(text), y + size, font, size, bold, italic, text)
line(spans...) = TextLine(collect(spans))
block(page, lines...) = RawBlock(page, collect(lines))

temp_config(; kw...) = Config(; data_dir = mktempdir(), collection_prefix = "zemi_test", kw...)
# The jobs a test started, ended before it closes the knowledge base they write to.
settle_jobs(; seconds = 120) =
    timedwait(() -> all(j -> j.status != :running, lock(() -> collect(values(K.JOBS)), K.JOBS_LOCK)), seconds)

# The suite's testsets: all of them, or with names given as arguments (`run_tests(pattern = "dataset")`
# passes its pattern so) those whose names contain one, and those of an area (a file, as `task_notes`)
# named whole, each timed for the report at the end. One left out is left out as the file is read, so
# it is not even compiled.
const ONLY = lowercase.(ARGS)
const TIMES = Pair{String,Float64}[]
# The testsets by time, slowest first, when the run ends (pass or fail): zemi-test-times.txt in the temp folder.
atexit() do
    report = join(("$(rpad(n, 56)) $(round(t; digits = 1)) s" for (n, t) in sort(TIMES; by = last, rev = true)), "\n")
    write(joinpath(tempdir(), "zemi-test-times.txt"), report)
end
macro zset(name::String, body)
    area = lowercase(splitext(basename(String(__source__.file)))[1])
    isempty(ONLY) || area in ONLY || any(o -> occursin(o, lowercase(name)), ONLY) || return nothing
    run = esc(Expr(:macrocall, Symbol("@testset"), __source__, name, body))
    return quote
        let t0 = time()
            $run
            push!(TIMES, $name => time() - t0)
        end
    end
end
# Publishing and importing take the site's parts only where a test asks for them (see site_publish.jl).
Zemi.SITE_PARTS[] = false
# The tests' repositories are on this disk, in shared mode too (see `check_remote`).
Zemi.LOCAL_REPOSITORIES[] = true

"A stand-in Qdrant on a free port: collections of points kept in memory. Returns (server, collections, port)."
# Which Qdrant the client uses, to put back after a test points it elsewhere.
qdrant_state() = (K.Qdrant.ENDPOINT[], K.Qdrant.URL[], K.Qdrant.KEY[])
restore_qdrant!(s) = ((K.Qdrant.ENDPOINT[], K.Qdrant.URL[], K.Qdrant.KEY[]) = s; K.Qdrant.RESOLVED_AT[] = 0.0; nothing)

function standin_qdrant()
    HTTP, JSON = K.HTTP, K.JSON
    colls = Dict{String,Dict{String,Any}}()
    snapshots = Dict{Tuple{String,String},Vector{UInt8}}()      # (collection, name) => its points, as Qdrant would write them
    qport = 18000 + rand(0:999)
    ok(result) = HTTP.Response(200, JSON.json(Dict("status" => "ok", "result" => result)))
    qdrant = HTTP.serve!("127.0.0.1", qport) do req
        parts = split(strip(HTTP.URI(req.target).path, '/'), '/')
        raw = req.method == "GET" ? UInt8[] : Vector{UInt8}(req.body)     # (a GET's empty body is not bytes)
        multipart = occursin("multipart/form-data", HTTP.header(req, "Content-Type", ""))
        body = isempty(raw) || multipart ? Dict() : JSON.parse(String(raw))
        # Snapshots of a collection: written, downloaded, deleted, and a collection put back from one.
        if length(parts) >= 3 && parts[1] == "collections" && parts[3] == "snapshots"
            c = String(parts[2])
            if req.method == "POST" && length(parts) == 3
                haskey(colls, c) || return HTTP.Response(404, "{}")
                name = "$c-$(length(snapshots) + 1).snapshot"
                snapshots[(c, name)] = Vector{UInt8}(JSON.json(Dict(k => Dict("vector" => v, "payload" => p) for (k, (v, p)) in colls[c])))
                return ok(Dict("name" => name, "size" => length(snapshots[(c, name)])))
            elseif req.method == "GET" && length(parts) == 4
                return haskey(snapshots, (c, parts[4])) ? HTTP.Response(200, snapshots[(c, parts[4])]) : HTTP.Response(404, "{}")
            elseif req.method == "DELETE" && length(parts) == 4
                delete!(snapshots, (c, String(parts[4]))); return ok(true)
            elseif req.method == "POST" && length(parts) == 4 && parts[4] == "upload"
                file = only(HTTP.parse_multipart_form(req))
                points = JSON.parse(String(read(file.data)))
                colls[c] = Dict{String,Any}(k => (p["vector"], p["payload"]) for (k, p) in points)
                return ok(true)
            end
        end
        if req.method == "GET" && length(parts) == 2 && parts[1] == "collections"
            haskey(colls, parts[2]) || return HTTP.Response(404, "{}")
            return ok(Dict("points_count" => length(colls[parts[2]])))
        end
        if req.method == "GET" && parts == ["healthz"]
            HTTP.Response(200, "healthz check passed")
        elseif req.method == "GET" && parts == ["collections"]
            ok(Dict("collections" => [Dict("name" => c) for c in keys(colls)]))
        elseif req.method == "PUT" && length(parts) == 2
            get!(colls, parts[2], Dict{String,Any}()); ok(true)
        elseif req.method == "PUT" && length(parts) == 3
            for p in body["points"]; colls[parts[2]][string(p["id"])] = (p["vector"], p["payload"]); end
            ok(Dict("status" => "completed"))
        elseif req.method == "POST" && length(parts) == 4 && parts[4] == "search"
            haskey(colls, parts[2]) || return HTTP.Response(404, "{}")          # as Qdrant answers for one not made
            q = Float64.(body["vector"])
            cosine(v) = sum(q .* v) / max(sqrt(sum(abs2, q) * sum(abs2, v)), eps())
            hits = sort([(id, cosine(Float64.(v)), p) for (id, (v, p)) in colls[parts[2]]]; by = h -> -h[2])
            ok([Dict("id" => id, "score" => s, "payload" => p) for (id, s, p) in first(hits, body["limit"])])
        elseif req.method == "POST" && length(parts) == 4 && parts[4] == "delete"
            for id in body["points"]; delete!(colls[parts[2]], string(id)); end
            ok(Dict("status" => "completed"))
        elseif req.method == "POST" && length(parts) == 3
            ok([Dict("id" => id, "vector" => colls[parts[2]][id][1], "payload" => colls[parts[2]][id][2])
                for id in body["ids"] if haskey(colls[parts[2]], id)])
        else
            HTTP.Response(404, "{}")
        end
    end
    return qdrant, colls, qport
end

# A shared service's config, as the tests that sign people in use it.
shared_config(; kw...) = K.SharedConfig(; base_url = "http://127.0.0.1:8800", admins = ["boss@example.org"], kw...)

# Projects and tasks, run for one person, Rowan (whom work and questions go to), with an agent working
# for them: (kb, Rowan's account, Rowan, the agent).
function for_rowan(config = temp_config())
    kb = open_kb(config)
    R = K.owner(kb).email
    return kb, R, K.person("Rowan"; id = R), K.agent("Claude for Rowan"; id = R)
end
# An agent's plan with two steps, approved by its person and under way: (the plan, step one, step two).
function started_plan!(kb, key, me, bot; milestone = "")
    plan = K.create_task!(kb, key, "Plan the work"; body = "1. a\n2. b", milestone, subtasks = ["Step one", "Step two"], status = "ready", by = bot)
    K.update_task!(kb, plan; status = "ready", by = me)
    K.update_task!(kb, plan; status = "in_progress", by = bot)
    steps = K.task(kb, plan).subtasks_list
    return plan, steps[1].ref, steps[2].ref
end
# An agent's plan, proposed, with a step and a task under the step: (top, middle, bottom).
function nested_plan!(kb, key, bot)
    top = K.create_task!(kb, key, "Top"; subtasks = ["Middle"], by = bot)
    middle = K.task(kb, top).subtasks_list[1].ref
    return top, middle, K.create_task!(kb, key, "Bottom"; parent = middle, by = bot)
end
# Rowan's project DM, whose work is in a codebase (an empty folder, returned with its id), with its
# milestone First and a plan under way in it: (root, codebase, plan, step one, step two).
function demo_project!(kb, me, bot)
    root = mktempdir()
    id = K.add_codebase!(kb, root; name = "demo")
    K.create_project!(kb, "Demo"; key = "DM", codebase = id, by = me)
    K.create_milestone!(kb, "DM", "First"; due = "2026-11-01")
    return root, id, started_plan!(kb, "DM", me, bot; milestone = "First")...
end
# The knowledge base's MCP tools by name, with `kb` the one served, and two agent sessions: Ada's, with
# every permission, and Bea's, with the tasks' alone. Calls outside either act for whoever runs it.
function with_tools(f, kb)
    K._KB[] = kb
    callers = ("s-ada" => ("Ada", Set(K.PERMISSION_NAMES)), "s-bea" => ("Bea", Set(["tasks.view", "tasks.edit"])))
    for (s, (name, permissions)) in callers
        K.MCP_CALLERS[s] = (K.Caller(nothing, name, "", permissions, :token, nothing), K.Dates.now())
    end
    as(session) = f -> task_local_storage(f, :gate_caller, session)
    try
        f(Dict(t.name => t.f for t in K.TOOLS[]), as("s-ada"), as("s-bea"))
    finally
        K._KB[] = nothing
        foreach(c -> delete!(K.MCP_CALLERS, first(c)), callers)
    end
end
# A request to `kb`'s API as whoever runs it: (status, the answer parsed).
api_call(kb, method, path, body = nothing) =
    (r = K.handle(kb, K.HTTP.Request(method, path, ["Content-Type" => "application/json"], body === nothing ? "" : K.JSON.json(body)));
     (r.status, K.JSON.parse(String(r.body))))

# The text of a tool's answer, also one that carries images (as JSON after Kaimon's sentinel).
function mcp_text(r)
    sentinel = K.kaimon().KaimonGate.MCP_CONTENT_SENTINEL
    return startswith(r, sentinel) ? K.JSON.parse(r[ncodeunits(sentinel)+1:end])["content"][1]["text"] : r
end
# A PDF with a page for each text given, its bytes.
function test_pdf(texts...)
    dir = mktempdir()
    pages = map(enumerate(texts)) do (n, text)
        f = joinpath(dir, "p$n.txt")
        write(f, "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 10 Tf 72 700 Td ($text) Tj ET\n")
        f
    end
    run(`$MUTOOL create -o $(joinpath(dir, "doc.pdf")) $pages`)
    return read(joinpath(dir, "doc.pdf"))
end
# A task's reference in a tool's answer ("DM-6 proposed, …").
ref_in(text) = String(match(r"\b([A-Z][A-Z0-9]*-\d+)\b", text)[1])
# Searching tasks by their words alone.
nomeaning(kb, text) = Tuple{Int,String}[]

# The suite, a file for each area, included in its testset: each testset in them is a statement of its
# own, compiled when it runs. As one block, the whole suite would be compiled as a single function
# before its first test ran, which takes many minutes.
const AREAS = ["documents", "ingest", "library", "records", "codebases", "search", "explore", "agents",
               "dataset", "projects", "tasks", "task_notes", "task_search", "task_commits", "milestones",
               "findings", "project_files", "project_stream", "project_api", "agent_tools", "schema",
               "service", "site", "backups", "running", "collab", "integration"]
@testset "Zemi" begin
    for area in AREAS
        include(area * ".jl")
    end
end
