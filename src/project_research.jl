# What a project researches, and how much each paper bears on it. A project has focus areas of its
# own beside its description, as the group has (see `Group`), and its active milestone is its present
# goal: together its brief, which papers are judged against for the project as `group_brief` is
# for the group. Each judgment, of a paper in the knowledge base or one the watch found, is kept per
# project with the brief it was made against, so a changed brief marks it out of date.

migration!(41, ["""CREATE TABLE project_focus_areas (
                       id INTEGER PRIMARY KEY,
                       project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                       position INTEGER NOT NULL,
                       name TEXT NOT NULL,
                       description TEXT NOT NULL DEFAULT '',
                       status TEXT NOT NULL DEFAULT 'kept' CHECK (status IN ('kept', 'proposed')),
                       added_by TEXT NOT NULL,
                       by_agent INTEGER NOT NULL DEFAULT 0,
                       added_at TEXT NOT NULL,
                       UNIQUE (project_id, name))""",
                # `score` is the document's placement against the project (its focus areas and its
                # library), NULL where it was not placed; `relevance` the judge's 0-3, NULL until
                # judged, against the brief whose hash is `basis`.
                """CREATE TABLE project_relevance (
                       project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                       doc_id TEXT NOT NULL,
                       score REAL,
                       relevance INTEGER,
                       note TEXT NOT NULL DEFAULT '',
                       judged_by TEXT NOT NULL DEFAULT '',
                       judged_at TEXT,
                       basis TEXT NOT NULL DEFAULT '',
                       PRIMARY KEY (project_id, doc_id))""",
                "CREATE INDEX project_relevance_doc ON project_relevance (doc_id)",
                # What a person took out of a project's library that an agent had proposed: not proposed again.
                """CREATE TABLE library_declined (
                       project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                       kind TEXT NOT NULL,
                       target TEXT NOT NULL,
                       declined_by TEXT NOT NULL,
                       declined_at TEXT NOT NULL,
                       PRIMARY KEY (project_id, kind, target))"""])

"""
    project_focus_areas(kb, key; proposed = true) -> Vector{NamedTuple}

Project `key`'s focus areas in their order, each `(; id, name, description, status, added_by,
by_agent)`: those its people keep, and with `proposed` those an agent proposed that wait for a person.
"""
function project_focus_areas(kb::KB, key::AbstractString; proposed::Bool = true)
    rows = query(kb, """SELECT id, name, description, status, added_by, by_agent FROM project_focus_areas
                        WHERE project_id = ? $(proposed ? "" : "AND status = 'kept'") ORDER BY position, id""",
                 (project_id(kb, key),))
    return [(; id = Int(r.id), name = String(r.name), description = String(r.description), status = String(r.status),
               added_by = String(r.added_by), by_agent = r.by_agent == 1) for r in rows]
end

"Focus area `id` of project `key`, or an error naming it."
function project_focus_area(kb::KB, key::AbstractString, id::Integer)
    r = query(kb, "SELECT status, by_agent FROM project_focus_areas WHERE id = ? AND project_id = ?", (id, project_id(kb, key)))
    isempty(r) && not_found("No focus area $id in $(uppercase(strip(key)))")
    return first(r)
end

"""
    set_project_focus_area!(kb, key, name, description; id = nothing, by) -> Int

Give project `key` a focus area, `name` with a sentence `description`, or with `id` change that one,
returning its id. A person's is kept; an agent's is proposed until a person keeps it, and an agent
changes only what an agent proposed. A person changing a proposed one keeps it.
"""
function set_project_focus_area!(kb::KB, key::AbstractString, name::AbstractString, description::AbstractString;
                                 id::Union{Integer,Nothing} = nothing, by::Actor)
    pid = project_id(kb, key)
    name, description = strip(name), strip(description)
    isempty(name) && error("A focus area needs a name")
    same = query(kb, "SELECT id FROM project_focus_areas WHERE project_id = ? AND name = ? AND id IS NOT ?", (pid, name, id))
    isempty(same) || error("$(uppercase(strip(key))) has a focus area named $name already")
    if id === nothing
        position = coalesce(scalar(kb, "SELECT max(position) FROM project_focus_areas WHERE project_id = ?", (pid,)), 0) + 1
        id = insert_row!(kb, """INSERT INTO project_focus_areas (project_id, position, name, description, status, added_by, by_agent, added_at)
                                VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
                         (pid, position, name, description, by.agent ? "proposed" : "kept", by.name, by.agent ? 1 : 0, now_iso()))
    else
        a = project_focus_area(kb, key, id)
        by.agent && !(a.status == "proposed" && a.by_agent == 1) && error("An agent changes only the focus areas an agent proposed")
        execute!(kb, "UPDATE project_focus_areas SET name = ?, description = ?, status = ? WHERE id = ?",
                 (name, description, by.agent ? a.status : "kept", id))
    end
    tasks_changed!()
    return Int(id)
end

"Keep focus area `id` an agent proposed for project `key`: only a person does."
function keep_project_focus_area!(kb::KB, key::AbstractString, id::Integer; by::Actor)
    by.agent && error("Only a person keeps a project's focus area")
    project_focus_area(kb, key, id)
    execute!(kb, "UPDATE project_focus_areas SET status = 'kept' WHERE id = ?", (id,))
    tasks_changed!()
end

"Take focus area `id` from project `key`. An agent takes out only what an agent proposed."
function remove_project_focus_area!(kb::KB, key::AbstractString, id::Integer; by::Actor)
    a = project_focus_area(kb, key, id)
    by.agent && !(a.status == "proposed" && a.by_agent == 1) && error("An agent takes out only the focus areas an agent proposed")
    execute!(kb, "DELETE FROM project_focus_areas WHERE id = ?", (id,))
    tasks_changed!()
end

"How much of a project's description its brief takes: the start of it, where the project is said to be about."
const BRIEF_DESCRIPTION_CHARS = 1500

"""
    project_brief(kb, key) -> String

What agents are told of project `key` before they judge papers for it, as [`group_brief`](@ref) tells
them of the group: its name, the start of its description, its kept focus areas and its active
milestone, each only when set, ending in a blank line.
"""
function project_brief(kb::KB, key::AbstractString)
    k = uppercase(strip(key))
    p = query(kb, """SELECT p.name, p.description, m.name AS milestone, m.description AS goal FROM projects p
                     LEFT JOIN milestones m ON m.id = p.active_milestone_id WHERE p.key = ?""", (k,))
    isempty(p) && not_found("No project $key")
    p = first(p)
    io = IOBuffer()
    println(io, "The project $(p.name) ($k).")
    d = strip(plain_at_references(String(p.description)))
    isempty(d) || println(io, "What it is about: ", length(d) > BRIEF_DESCRIPTION_CHARS ? first(d, BRIEF_DESCRIPTION_CHARS) * "…" : d)
    areas = project_focus_areas(kb, k; proposed = false)
    if !isempty(areas)
        println(io, "Its focus areas:")
        foreach(a -> println(io, "- ", a.name, isempty(a.description) ? "" : ": " * a.description), areas)
    end
    ismissing(p.milestone) || println(io, "Its present goal: ", p.milestone, ismissing(p.goal) || isempty(p.goal) ? "" : ": " * p.goal)
    return String(take!(io)) * "\n"
end

"What project `key`'s papers are judged against, as a hash of its brief: a judgment made against another is out of date."
project_basis(kb::KB, key::AbstractString) = bytes2hex(sha256(project_brief(kb, key)))

"Project `key`'s focus areas for the site: `(; id, name, description, status, added_by, by_agent)` as dictionaries."
focus_areas_json(kb::KB, key::AbstractString) = Any[Dict(pairs(a)) for a in project_focus_areas(kb, key)]

"""
    format_project_focus(kb, key) -> String

Project `key`'s focus areas as text for an agent, those proposed marked so, each with its id.
"""
function format_project_focus(kb::KB, key::AbstractString)
    areas = project_focus_areas(kb, key)
    k = uppercase(strip(key))
    isempty(areas) && return "$k has no focus areas. Propose them with `project_focus`."
    return join(("- $(a.name)$(isempty(a.description) ? "" : ": " * a.description)" *
                 (a.status == "proposed" ? " [proposed by $(a.added_by)]" : "") * " · area $(a.id)" for a in areas), "\n")
end

"Who a library item the judge included was added by (with `by_agent` set): the judge, not a person or an agent at work."
const LIBRARY_JUDGE = "judge"

"""
    include_in_library!(kb, key, doc_id; why) -> Union{Int,Nothing}

Put paper `doc_id` in project `key`'s library as the judge found it bears on the project, kept at once,
with `why`, returning the item's id. Nothing is done, and `nothing` returned, where it is in the library
already, a person declined it for the project (see [`library_remove!`](@ref)), or the knowledge base
does not have it.
"""
function include_in_library!(kb::KB, key::AbstractString, doc_id::AbstractString; why::AbstractString)
    pid = project_id(kb, key)
    held(sql) = !isempty(query(kb, sql, (pid, doc_id)))
    # A watched paper rated before it is taken in is included as it arrives (see `include_rated!`).
    ismissing(paper_id(kb, doc_id)) && return nothing
    (held("SELECT 1 FROM library WHERE project_id = ? AND kind = 'paper' AND target = ?") ||
     held("SELECT 1 FROM library_declined WHERE project_id = ? AND kind = 'paper' AND target = ?")) && return nothing
    id = insert_row!(kb, """INSERT INTO library (project_id, kind, target, why, status, added_by, by_agent, added_at)
                            VALUES (?, 'paper', ?, ?, 'kept', ?, 1, ?)""", (pid, doc_id, strip(why), LIBRARY_JUDGE, now_iso()))
    tasks_changed!()
    return Int(id)
end

# ── Placing a paper for the projects ─────────────────────────────────────────────────────────────────

"""
    paper_vectors(kb, ids) -> Dict{String,Vector{Float64}}

Documents' unit embeddings in the landscape layer (see [`landscape_layer`](@ref)) by id. Those without
one are left out, and all of them where there is no landscape layer or Qdrant does not answer.
"""
function paper_vectors(kb::KB, ids)
    ids = unique(String.(collect(ids)))
    out = Dict{String,Vector{Float64}}()
    isempty(ids) && return out
    l = try landscape_layer(kb.config) catch; return out end
    rows = query(kb, """SELECT p.doc_id, e.point_id FROM embeddings e JOIN papers p ON p.id = e.paper_id
                        WHERE e.layer = ? AND p.doc_id IN ($(in_marks(length(ids))))""", (l.name, ids...))
    isempty(rows) && return out
    got = try
        fetch_vectors(collection_name(kb.config, l), [String(r.point_id) for r in rows])
    catch e
        @warn "Could not read the papers' vectors to place them for the projects" exception = e
        return out
    end
    for r in rows
        v = get(got, String(r.point_id), nothing)
        v === nothing || (out[String(r.doc_id)] = Float64.(v[1]) ./ max(norm(v[1]), eps()))
    end
    return out
end

"""
    project_area_vectors(kb, key) -> Union{Matrix{Float64},Nothing}

What project `key` is placed by, embedded in the landscape layer as unit columns: its kept focus areas,
else the start of its description; `nothing` when it has neither, or there is no landscape layer.
"""
function project_area_vectors(kb::KB, key::AbstractString)
    l = try landscape_layer(kb.config) catch; return nothing end
    areas = project_focus_areas(kb, key; proposed = false)
    texts = if isempty(areas)
        d = strip(plain_at_references(String(coalesce(scalar(kb, "SELECT description FROM projects WHERE key = ?", (uppercase(strip(key)),)), ""))))
        isempty(d) ? String[] : [first(d, BRIEF_DESCRIPTION_CHARS)]
    else
        ["$(a.name): $(a.description)" for a in areas]
    end
    isempty(texts) && return nothing
    return unit_columns(reduce(hcat, [Float64.(query_vector(kb.config, l, t)) for t in texts]))
end

"""
    place_for_project(areas, library, u) -> (; score, nearest)

Where the document of unit embedding `u` lies for a project, as the watch places papers for the group
(see [`place_watched`](@ref)): `nearest`, the project's library papers nearest it, best first (up to
three, from `library`, their embeddings by id), and `score`, the mean of its nearness to the project's
nearest area (`areas`, see [`project_area_vectors`](@ref)) and to its nearest library paper, or the one
of the two the project has; `missing` with neither.
"""
function place_for_project(areas, library::AbstractDict, u::AbstractVector)
    near = sort!([(id, dot(v, u)) for (id, v) in library]; by = x -> -x[2])
    parts = Float64[]
    areas === nothing || push!(parts, maximum(areas' * u))
    isempty(near) || push!(parts, near[1][2])
    score = isempty(parts) ? missing : round(sum(parts) / length(parts); digits = 4)
    return (; score, nearest = [id for (id, _) in first(near, 3)])
end

"How many projects a paper is judged for as it is classified; past this, those holding it and those it is placed nearest."
const PROJECTS_JUDGED = Ref(8)

"""
    projects_to_judge(kb, id) -> Vector{NamedTuple}

The projects document `id` is judged for as it is classified (see [`classify!`](@ref)), each
`(; key, basis, score, text)`: `text` what the judge is told of it, its brief (see
[`project_brief`](@ref)) and the papers of its library nearest the document with why they matter, so
the document is judged against what the project works from; `basis` the hash of its brief and `score`
the document's placement (see [`place_for_project`](@ref)). Open literature only is judged, and for
the projects not archived: all of them up to [`PROJECTS_JUDGED`](@ref), past that those holding it in
their library and then those it is placed nearest.
"""
function projects_to_judge(kb::KB, id::AbstractString)
    is_literature(id) && isequal(scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,)), "open") || return NamedTuple[]
    keys_ = [String(p.key) for p in projects(kb)]
    isempty(keys_) && return NamedTuple[]
    shelves = Dict(k => String[] for k in keys_)
    whys = Dict{Tuple{String,String},String}()
    for r in query(kb, """SELECT p.key, l.target, l.why FROM library l JOIN projects p ON p.id = l.project_id
                          WHERE l.kind = 'paper' AND l.target != ? AND p.archived = 0""", (id,))
        haskey(shelves, r.key) || continue
        push!(shelves[r.key], String(r.target))
        whys[(String(r.key), String(r.target))] = String(r.why)
    end
    vectors = paper_vectors(kb, [id; reduce(vcat, values(shelves); init = String[])])
    u = get(vectors, id, nothing)
    placed = map(keys_) do k
        lib = Dict(t => vectors[t] for t in shelves[k] if haskey(vectors, t))
        u === nothing ? (; key = k, score = missing, nearest = first(reverse(shelves[k]), 3)) :
                        (; key = k, place_for_project(project_area_vectors(kb, k), lib, u)...)
    end
    if length(placed) > PROJECTS_JUDGED[]
        holding = Set(keys(library_holding(kb, "paper", id)))
        sort!(placed; by = p -> (!(p.key in holding), -coalesce(p.score, -Inf)))
        placed = first(placed, PROJECTS_JUDGED[])
    end
    shown = unique(String[x for p in placed for x in p.nearest])
    titles = isempty(shown) ? Dict{String,String}() :
        Dict(String(r.doc_id) => String(coalesce(r.title, r.doc_id))
             for r in query(kb, "SELECT doc_id, title FROM papers WHERE doc_id IN ($(in_marks(length(shown))))", Tuple(shown)))
    return map(placed) do p
        brief = project_brief(kb, p.key)
        io = IOBuffer()
        print(io, brief)
        if !isempty(p.nearest)
            println(io, "Papers in its library", u === nothing ? "" : " nearest this document", ":")
            for t in p.nearest
                w = get(whys, (p.key, t), "")
                println(io, "- ", get(titles, t, t), isempty(w) ? "" : " (why it matters to the project: $w)")
            end
        end
        (; key = p.key, basis = bytes2hex(sha256(brief)), score = p.score, text = String(take!(io)))
    end
end

"""
    note_project_ratings!(kb, id, asked, judged; by) -> Int

Keep the judge's ratings of document `id` for the projects `asked` (see [`projects_to_judge`](@ref)):
`judged` as the judge replied, `[{"key", "relevance", "note"}]`, each with its project's placement and
the brief it was judged against. A paper rated related or central for a project is included in its
library (see [`include_in_library!`](@ref)), with the note as why. Returns how many were rated.
"""
function note_project_ratings!(kb::KB, id::AbstractString, asked, judged; by::AbstractString)
    judged isa AbstractVector || return 0
    n = 0
    for e in judged
        e isa AbstractDict || continue
        k = uppercase(strip(string(get(e, "key", ""))))
        a = findfirst(x -> x.key == k, asked)
        rel = get(e, "relevance", nothing)
        (a === nothing || !(rel isa Integer)) && continue
        rate_for_project!(kb, k, id, rel, string(something(get(e, "note", nothing), "")); score = asked[a].score,
                          basis = asked[a].basis, by)
        n += 1
    end
    return n
end

"""
    rate_for_project!(kb, key, id, relevance, note; score = missing, basis, by)

Keep the judge `by`'s rating of document `id` for project `key`, `relevance` 0-3 with a sentence
`note`, judged against the brief whose hash is `basis` (see [`project_basis`](@ref)), with its
placement `score` where it was placed. Rated related or central, it is included in the project's library
(see [`include_in_library!`](@ref)), with the note as why.
"""
function rate_for_project!(kb::KB, key::AbstractString, id::AbstractString, relevance::Integer, note::AbstractString;
                           score = missing, basis::AbstractString, by::AbstractString)
    rel, note = clamp(relevance, 0, 3), strip(note)
    execute!(kb, """INSERT INTO project_relevance (project_id, doc_id, score, relevance, note, judged_by, judged_at, basis)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (project_id, doc_id) DO UPDATE SET score = coalesce(excluded.score, score),
                        relevance = excluded.relevance, note = excluded.note, judged_by = excluded.judged_by,
                        judged_at = excluded.judged_at, basis = excluded.basis""",
             (project_id(kb, key), id, score, rel, note, by, now_iso(), basis))
    rel >= 2 && include_in_library!(kb, key, id; why = note)
    return nothing
end

"""
    project_ratings(kb, doc_id) -> Dict{String,NamedTuple}

The judge's ratings of document `doc_id` for the projects, by project key, each
`(; relevance, note, current)`, `current` whether it was judged against the project's brief as it is
now. Who may see each project's is for the caller to decide.
"""
function project_ratings(kb::KB, doc_id::AbstractString)
    rows = query(kb, """SELECT p.key, r.relevance, r.note, r.basis FROM project_relevance r JOIN projects p ON p.id = r.project_id
                        WHERE r.doc_id = ? AND r.relevance IS NOT NULL""", (doc_id,))
    return Dict(String(r.key) => (; relevance = Int(r.relevance), note = String(r.note), current = r.basis == project_basis(kb, r.key))
                for r in rows)
end

# ── Judging a project's papers ───────────────────────────────────────────────────────────────────────

"Whether document `id` is judged for the projects: literature open to every reader, whose ratings any project's members may see."
judged_for_projects(kb::KB, id::AbstractString) =
    is_literature(id) && isequal(scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,)), "open")

"How many papers from elsewhere in the knowledge base one judging of a project weighs, of those placed nearest it."
const PROJECT_CANDIDATES = Ref(40)

"How many papers the judge rates for a project in one request."
const PROJECT_BATCH = 10

const PROJECT_JUDGE_SYSTEM = "You judge which research papers matter to a research group's project. Reply with a JSON object only."

"""
    project_candidates(kb, key; limit = PROJECT_CANDIDATES[]) -> Vector{NamedTuple}

The papers of the knowledge base placed nearest project `key` that it has not weighed: searched by its
focus areas (or description) and by the papers of its library, as `(; id, score)`, nearest first. Left
out are those in its library, those a person declined for it, those judged for it against its brief as
it is now, and those not judged for projects (see [`judged_for_projects`](@ref)). Empty where there is
no landscape layer or Qdrant does not answer.
"""
function project_candidates(kb::KB, key::AbstractString; limit::Integer = PROJECT_CANDIDATES[])
    k = uppercase(strip(key))
    pid = project_id(kb, k)
    l = try landscape_layer(kb.config) catch; return NamedTuple[] end
    coll = collection_name(kb.config, l)
    shelf = [String(r.target) for r in query(kb, "SELECT target FROM library WHERE project_id = ? AND kind = 'paper' ORDER BY added_at DESC", (pid,))]
    areas = project_area_vectors(kb, k)
    probes = Vector{Float64}[]
    areas === nothing || append!(probes, collect(eachcol(areas)))
    append!(probes, collect(values(paper_vectors(kb, first(shelf, 10)))))
    isempty(probes) && return NamedTuple[]
    best = Dict{String,Float64}()
    for u in probes
        hits = try vector_search(coll, u; limit = limit) catch e
            @warn "Could not search for papers near the project" project = k exception = e
            return NamedTuple[]
        end
        for h in hits
            id = String(split(h.key, ':'; limit = 2)[end])
            best[id] = max(get(best, id, -Inf), h.score)
        end
    end
    basis = project_basis(kb, k)
    weighed = Set(String(r.doc_id) for r in query(kb, """SELECT doc_id FROM project_relevance WHERE project_id = ? AND basis = ?
                                                       UNION SELECT target FROM library_declined WHERE project_id = ? AND kind = 'paper'""",
                                                  (pid, basis, pid)))
    union!(weighed, shelf)
    found = [(; id, score = round(s; digits = 4)) for (id, s) in best if !(id in weighed) && judged_for_projects(kb, id)]
    return first(sort!(found; by = x -> -x.score), limit)
end

"""
    judge_project!(kb, key; progress, cancelled) -> (; rated, included)

Have the judge rate papers for project `key` against its brief and what it works from: its library's
papers whose rating is missing or was made against another brief (see [`project_basis`](@ref)), then
the papers placed nearest it that it has not weighed (see [`project_candidates`](@ref)). Those rated
related or central are included in its library. Returns how many were rated and how many included.
"""
function judge_project!(kb::KB, key::AbstractString; progress = msg -> nothing, cancelled = () -> false)
    k = uppercase(strip(key))
    pid = project_id(kb, k)
    basis = project_basis(kb, k)
    stale = [String(r.target) for r in query(kb, """SELECT l.target FROM library l
                                                    LEFT JOIN project_relevance r ON r.project_id = l.project_id AND r.doc_id = l.target
                                                    WHERE l.project_id = ? AND l.kind = 'paper'
                                                      AND (r.basis IS NULL OR r.basis != ?)""", (pid, basis))
             if judged_for_projects(kb, String(r.target))]
    progress("looking for papers near $k")
    found = project_candidates(kb, k)
    todo = [[(; id, score = missing) for id in stale]; found]
    held = Set(String(r.target) for r in query(kb, "SELECT target FROM library WHERE project_id = ? AND kind = 'paper'", (pid,)))
    rated, included = 0, 0
    for (i, batch) in enumerate(Iterators.partition(todo, PROJECT_BATCH))
        cancelled() && break
        progress("rating papers for $k: $(min(i * PROJECT_BATCH, length(todo))) of $(length(todo))")
        for (id, rel) in rate_batch_for_project!(kb, k, collect(batch); basis)
            rated += 1
            rel >= 2 && !(id in held) && (included += 1; push!(held, id))
        end
    end
    return (; rated, included)
end

"""
Rate `batch` (`(; id, score)`s) for project `k` in one request to the judge, each paper by its title,
abstract and one line, with the papers of the project's library nearest it. Returns the ratings kept,
`id => relevance`.
"""
function rate_batch_for_project!(kb::KB, k::AbstractString, batch; basis::AbstractString)
    s = judge(kb.config)
    ids = [x.id for x in batch]
    rows = Dict(String(r.doc_id) => r for r in query(kb, "SELECT p.id, p.doc_id, p.title, p.abstract FROM papers p WHERE p.doc_id IN ($(in_marks(length(ids))))",
                                                    Tuple(ids)))
    shelf = Dict(String(r.target) => (String(coalesce(r.title, r.target)), String(r.why)) for r in
                 query(kb, """SELECT l.target, l.why, p.title FROM library l LEFT JOIN papers p ON p.doc_id = l.target
                              WHERE l.project_id = ? AND l.kind = 'paper'""", (project_id(kb, k),)))
    vectors = paper_vectors(kb, [ids; collect(keys(shelf))])
    io = IOBuffer()
    print(io, project_brief(kb, k), "Papers to judge for it:\n\n")
    for id in ids
        r = get(rows, id, nothing)
        r === nothing && continue
        c = classification(kb, id)
        println(io, "[$id] ", coalesce(r.title, ""))
        println(io, first(coalesce(r.abstract, ""), 1200))
        c === nothing || isempty(string(get(c, "one_line", ""))) || println(io, "In one line: ", c["one_line"])
        u = get(vectors, id, nothing)
        near = u === nothing ? String[] :
               place_for_project(nothing, Dict(t => vectors[t] for t in keys(shelf) if t != id && haskey(vectors, t)), u).nearest
        isempty(near) || println(io, "Nearest in the project's library: ",
                                 join(("$(shelf[t][1])$(isempty(shelf[t][2]) ? "" : " ($(shelf[t][2]))")" for t in near), "; "))
        println(io)
    end
    print(io, """
        For each paper, judge how relevant it is to this project's research and to the papers it works from:
        0 unrelated, 1 peripheral, 2 related, 3 central, with one sentence on how it bears on the project's work,
        or why it does not. Reply as JSON: {"papers": [{"id": "...", "relevance": 0, "note": "..."}]}, one entry per paper.""")
    d = reply_json(ask(s, PROJECT_JUDGE_SYSTEM, String(take!(io))), "The judge")
    scores = Dict(x.id => x.score for x in batch)
    out = Pair{String,Int}[]
    for p in get(d, "papers", [])
        p isa AbstractDict || continue
        id = replace(String(string(get(p, "id", ""))), r"^arXiv:"i => "", r"v\d+$" => "")
        rel = get(p, "relevance", nothing)
        (haskey(scores, id) && rel isa Integer) || continue
        rate_for_project!(kb, k, id, rel, string(something(get(p, "note", nothing), "")); score = scores[id], basis, by = s.name)
        push!(out, id => clamp(rel, 0, 3))
    end
    return out
end

# Each project's judging running now, by key: one at a time for a project.
const PROJECT_JUDGING = Dict{String,Any}()
const PROJECT_JUDGING_LOCK = ReentrantLock()

"""
    start_judging_project(kb, key) -> Union{Job,Nothing}

Start judging project `key`'s papers as a job (see [`judge_project!`](@ref)), unless one is running for
it or nothing can judge here; returns the job, or `nothing`.
"""
function start_judging_project(kb::KB, key::AbstractString; fresh::Bool = true)
    k = uppercase(strip(key))
    isempty(cannot_run(kb, "classify", String[]; fresh)) || return nothing
    return lock(PROJECT_JUDGING_LOCK) do
        j = get(PROJECT_JUDGING, k, nothing)
        j === nothing || j.status != :running || return nothing
        PROJECT_JUDGING[k] = start_job("judge papers for $k"; changes = changes_stamp(kb.config)) do job
            r = judge_project!(kb, k; progress = m -> report!(job, m), cancelled = () -> cancelled(job))
            report!(job, "rated $(r.rated) paper(s) for $k, $(r.included) included in its library")
            r
        end
    end
end

"Whether project `key`'s library holds a paper not judged for it against its brief as it is now (see [`judge_project!`](@ref))."
function library_out_of_date(kb::KB, key::AbstractString)
    pid, basis = project_id(kb, key), project_basis(kb, key)
    return any(r -> judged_for_projects(kb, String(r.target)),
               query(kb, """SELECT l.target FROM library l
                            LEFT JOIN project_relevance r ON r.project_id = l.project_id AND r.doc_id = l.target
                            WHERE l.project_id = ? AND l.kind = 'paper' AND (r.basis IS NULL OR r.basis != ?)""",
                     (pid, basis)))
end

# ── The watch, for the projects ──────────────────────────────────────────────────────────────────────

"""
    watch_projects(kb, ids) -> Vector{NamedTuple}

The projects the watched papers `ids` are judged for with the group (see [`judge_watched!`](@ref)), each
`(; key, basis, score, text)`, `text` its brief and `score` missing: the projects not archived, and past [`PROJECTS_JUDGED`](@ref)
those whose focus areas (or description) the papers lie nearest on average, by their stored embeddings.
"""
function watch_projects(kb::KB, ids)
    keys_ = [String(p.key) for p in projects(kb)]
    if length(keys_) > PROJECTS_JUDGED[]
        us = [blob_vector(r.vector) for r in query(kb, "SELECT vector FROM watch WHERE doc_id IN ($(in_marks(length(ids)))) AND vector IS NOT NULL",
                                                    Tuple(ids))]
        near(k) = (a = project_area_vectors(kb, k); a === nothing || isempty(us) ? -Inf : sum(maximum(a' * u) for u in us) / length(us))
        keys_ = first(sort(keys_; by = k -> -near(k)), PROJECTS_JUDGED[])
    end
    return [(brief = project_brief(kb, k); (; key = k, basis = bytes2hex(sha256(brief)), score = missing, text = brief)) for k in keys_]
end

"""
    include_rated!(kb, id) -> Int

Include document `id`, now in the knowledge base, in the library of each project that rated it related
or central against its brief as it is now (a watched paper is rated before it is taken in, see
[`take_watched!`](@ref)). Returns how many libraries took it.
"""
function include_rated!(kb::KB, id::AbstractString)
    n = 0
    for r in query(kb, """SELECT p.key, r.note, r.basis FROM project_relevance r JOIN projects p ON p.id = r.project_id
                          WHERE r.doc_id = ? AND r.relevance >= 2 AND p.archived = 0""", (id,))
        r.basis == project_basis(kb, r.key) || continue
        include_in_library!(kb, r.key, id; why = r.note) === nothing || (n += 1)
    end
    return n
end

"""
    project_watch(kb, key; limit = 8) -> Vector{NamedTuple}

The new papers the watch found that the judge rated related or central for project `key`, latest
first: `(; id, slug, title, relevance, note, taken)`, `taken` how the knowledge base took it ("read",
"recorded") or `""`.
"""
project_watch(kb::KB, key::AbstractString; limit::Integer = 8) =
    [(; id = String(r.doc_id), slug = page_slug(String(r.doc_id)), title = String(r.title), relevance = Int(r.relevance),
        note = String(r.note), taken = String(coalesce(r.taken, "")))
     for r in query(kb, """SELECT w.doc_id, w.title, r.relevance, r.note, w.taken FROM watch w
                           JOIN project_relevance r ON r.doc_id = w.doc_id
                           WHERE r.project_id = ? AND r.relevance >= 2
                             AND w.doc_id NOT IN (SELECT target FROM library_declined WHERE project_id = r.project_id)
                           ORDER BY w.published DESC, r.relevance DESC LIMIT ?""", (project_id(kb, key), limit))]

# What agents put in a library is in it at once, as the judge's is: the proposals waiting are kept.
migration!(42, ["UPDATE library SET status = 'kept' WHERE status = 'proposed'"])
