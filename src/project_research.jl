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
already or a person declined it for the project (see [`library_remove!`](@ref)).
"""
function include_in_library!(kb::KB, key::AbstractString, doc_id::AbstractString; why::AbstractString)
    pid = project_id(kb, key)
    held(sql) = !isempty(query(kb, sql, (pid, doc_id)))
    (held("SELECT 1 FROM library WHERE project_id = ? AND kind = 'paper' AND target = ?") ||
     held("SELECT 1 FROM library_declined WHERE project_id = ? AND kind = 'paper' AND target = ?")) && return nothing
    id = insert_row!(kb, """INSERT INTO library (project_id, kind, target, why, status, added_by, by_agent, added_at)
                            VALUES (?, 'paper', ?, ?, 'kept', ?, 1, ?)""", (pid, doc_id, strip(why), LIBRARY_JUDGE, now_iso()))
    tasks_changed!()
    return Int(id)
end
