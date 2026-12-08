# A project's library: what it works from, gathered (papers, notebooks and codebases), each with a
# line on why it matters to the project. What a person, an agent or the judge puts in is in it at
# once; what a person takes out is declined for the project and not put back by the judge. The
# project's own codebase is always in it.

"""
    library_source(kb, source; caller = local_caller(kb)) -> (; kind, target)

What a library item names, written as it is mentioned anywhere: a paper (`@arXiv:2401.00001`, `@doc-…`,
an arXiv id alone, or the DOI of a work here, see [`document_with_doi`](@ref)), a notebook (`@[label](notebook:path)`), or a codebase (its id, `code-…`, or its
repository's address, which records it if it is new) that `caller` may see.
"""
function library_source(kb::KB, source::AbstractString; caller::Caller = local_caller(kb))
    s = String(strip(source))
    if is_codebase(lstrip(s, '@')) && occursin(r"^@?[A-Za-z0-9-]+$", s)
        id = lowercase(lstrip(s, '@'))
        ismissing(paper_id(kb, id)) && not_found("No codebase $id in the knowledge base")
        return (; kind = "codebase", target = seen_document(kb, caller, id))
    end
    d = work_doi(lstrip(s, '@'))
    if d !== nothing
        id = document_with_doi(kb, d)
        ismissing(id) && not_found("No work with DOI $d in the knowledge base: add it first")
        return (; kind = "paper", target = seen_document(kb, caller, id))
    end
    is_repository(s) && return (; kind = "codebase", target = seen_document(kb, caller, link_repository!(kb, s)))
    e = evidence_source(s)
    e.kind == "paper" && (e = (; e..., target = current_document(kb, e.target)))
    e.kind in ("paper", "notebook") || error("A library holds papers, notebooks and codebases, not a $(e.kind): $s")
    e.kind == "paper" && ismissing(paper_id(kb, e.target)) && not_found("No paper $(e.target) in the knowledge base")
    return (; kind = e.kind, target = e.target)
end

"""
    library_add!(kb, key, source; why = "", by, caller = local_caller(kb)) -> Int

Put `source` (see [`library_source`](@ref), for `caller`) in project `key`'s library, with `why` it
matters to the project, returning the item's id; adding an item already there gives it the new `why`.
A person adding what was declined for the project clears that (see [`library_remove!`](@ref)).
"""
function library_add!(kb::KB, key::AbstractString, source::AbstractString; why::AbstractString = "", by::Actor,
                      caller::Caller = local_caller(kb))
    pid = project_id(kb, key)
    src = library_source(kb, source; caller)
    rows = query(kb, "SELECT id FROM library WHERE project_id = ? AND kind = ? AND target = ?", (pid, src.kind, src.target))
    if isempty(rows)
        id = insert_row!(kb, """INSERT INTO library (project_id, kind, target, why, added_by, by_agent, added_at)
                                VALUES (?, ?, ?, ?, ?, ?, ?)""",
                         (pid, src.kind, src.target, strip(why), by.name, by.agent ? 1 : 0, now_iso()))
    else
        id = Int(first(rows).id)
        isempty(strip(why)) || execute!(kb, "UPDATE library SET why = ? WHERE id = ?", (strip(why), id))
    end
    by.agent || execute!(kb, "DELETE FROM library_declined WHERE project_id = ? AND kind = ? AND target = ?", (pid, src.kind, src.target))
    tasks_changed!()
    return id
end

"Item `id` in project `key`'s library, `(; by_agent, added_by)`, or an error naming it."
function library_item(kb::KB, key::AbstractString, id::Integer)
    row = query(kb, "SELECT by_agent, added_by FROM library WHERE id = ? AND project_id = ?", (id, project_id(kb, key)))
    isempty(row) && not_found("No item $id in $(uppercase(strip(key)))'s library")
    return first(row)
end

"""
Take item `id` out of project `key`'s library. An agent takes out only what an agent at work put in,
not a person's nor the judge's. What a person takes out is declined for the project: the judge does
not include it again (see [`include_in_library!`](@ref)) until a person adds it.
"""
function library_remove!(kb::KB, key::AbstractString, id::Integer; by::Actor)
    item = library_item(kb, key, id)
    by.agent && !(item.by_agent == 1 && item.added_by != LIBRARY_JUDGE) && error("An agent takes out only what an agent put in")
    transaction(kb) do
        by.agent || execute!(kb, """INSERT OR REPLACE INTO library_declined (project_id, kind, target, declined_by, declined_at)
                                    SELECT project_id, kind, target, ?, ? FROM library WHERE id = ?""", (by.name, now_iso(), id))
        execute!(kb, "DELETE FROM library WHERE id = ?", (id,))
    end
    tasks_changed!()
end

"""
    library(kb, key; caller = local_caller(kb)) -> Vector{NamedTuple}

Project `key`'s library: its codebase first, then its items, papers, notebooks
and codebases, each `(; id, kind, target, label, why, added_by, by_agent, added_at, tasks,
findings, rating)`, `tasks` and `findings` the references of the project's tasks that link to it and of its
findings that rest on it, `rating` the judge's for the project (`(; relevance, note, current)`,
`current` whether it was judged against the project's brief as it is now) or `nothing`. The codebase linked to the project has id 0. A document `caller` may not
see (see [`document_visible`](@ref)) is left out.
"""
function library(kb::KB, key::AbstractString; caller::Caller = local_caller(kb))
    pid = project_id(kb, key)
    items = query(kb, """SELECT l.*, r.relevance, r.note AS rating_note, r.basis FROM library l
                         LEFT JOIN project_relevance r ON r.project_id = l.project_id AND r.doc_id = l.target AND l.kind = 'paper'
                         WHERE l.project_id = ?
                         ORDER BY CASE l.kind WHEN 'paper' THEN 0 WHEN 'notebook' THEN 1 ELSE 2 END, l.added_at""", (pid,))
    basis = project_basis(kb, key)
    # What cites each source, and the documents' titles, each in one query for the whole library.
    citing(sql) = (d = Dict{Tuple{String,String},Vector{String}}();
                   for r in query(kb, sql, (pid,)); push!(get!(Vector{String}, d, (String(r.kind), String(r.target))), String(r.ref)); end; d)
    tasks = citing("""SELECT DISTINCT l.kind, l.target, p.key || '-' || t.number AS ref, t.number FROM task_links l
                      JOIN tasks t ON t.id = l.task_id JOIN projects p ON p.id = t.project_id
                      WHERE t.project_id = ? AND t.archived_at IS NULL ORDER BY t.number""")
    findings = citing("""SELECT DISTINCT e.kind, e.target, p.key || '-F' || f.number AS ref, f.number FROM finding_evidence e
                         JOIN findings f ON f.id = e.finding_id JOIN projects p ON p.id = f.project_id
                         WHERE f.project_id = ? AND f.archived_at IS NULL ORDER BY f.number""")
    code = [c.id for c in project_codebases(kb, key)]
    documents = unique([[String(r.target) for r in items if r.kind in ("paper", "codebase")]; code])
    titles = isempty(documents) ? Dict{String,String}() :
        Dict(String(r.doc_id) => String(coalesce(r.title, r.doc_id))
             for r in query(kb, "SELECT doc_id, title FROM papers WHERE doc_id IN ($(in_marks(length(documents))))", Tuple(documents)))
    label(kind, target) = kind in ("paper", "codebase") ? get(titles, target, target) : source_label(kb, kind, target)
    hidden = hidden_documents(kb, caller)
    out = NamedTuple[]
    for c in code
        push!(out, (; id = 0, kind = "codebase", target = c, label = label("codebase", c), why = "One of the project's codebases",
                      added_by = "", by_agent = false, added_at = "", tasks = String[], findings = String[],
                      rating = nothing))
    end
    for r in items
        kind, target = String(r.kind), String(r.target)
        kind == "codebase" && target in code && continue
        kind in ("paper", "codebase") && target in hidden && continue
        push!(out, (; id = Int(r.id), kind, target, label = label(kind, target),
                      why = String(r.why), added_by = String(r.added_by), by_agent = r.by_agent == 1,
                      added_at = String(r.added_at), tasks = get(tasks, (kind, target), String[]),
                      findings = get(findings, (kind, target), String[]),
                      rating = ismissing(r.relevance) ? nothing :
                               (; relevance = Int(r.relevance), note = String(r.rating_note), current = r.basis == basis)))
    end
    return out
end

"""
    library_holding(kb, kind, target) -> Dict{String,NamedTuple}

The libraries holding `kind` `target`, by project key, each its item `(; id, why)`. A
project holds its own codebases as item 0.
"""
function library_holding(kb::KB, kind::AbstractString, target::AbstractString)
    out = Dict{String,NamedTuple}()
    kind == "codebase" && for r in query(kb, """SELECT p.key FROM project_codebases pc JOIN projects p ON p.id = pc.project_id
                                                JOIN papers c ON c.id = pc.codebase_id WHERE c.doc_id = ?""", (target,))
        out[String(r.key)] = (; id = 0, why = "One of the project's codebases")
    end
    for r in query(kb, """SELECT p.key, l.id, l.why FROM library l JOIN projects p ON p.id = l.project_id
                          WHERE l.kind = ? AND l.target = ?""", (kind, target))
        get!(out, String(r.key), (; id = Int(r.id), why = String(r.why)))
    end
    return out
end

"The papers project `key`'s library keeps, by their ids, to search within (see [`search`](@ref))."
library_papers(kb::KB, key::AbstractString) =
    Set(String(r.target) for r in query(kb, "SELECT target FROM library WHERE project_id = ? AND kind = 'paper'",
                                        (project_id(kb, key),)))

"What library item `x` is, in a word: its document's kind (a paper, a resource, a record) or the item's kind."
library_noun(x) = x.kind == "paper" ? something(document_kind(x.target), PAPER).noun : x.kind

"""
    format_library(kb, key; caller = local_caller(kb)) -> String

Project `key`'s library as text for an agent working for `caller` (see [`library`](@ref)): each item
with why it matters to the project and what cites it, and who put in what a person did not.
"""
function format_library(kb::KB, key::AbstractString; caller::Caller = local_caller(kb))
    items = library(kb, key; caller)
    k = uppercase(strip(key))
    isempty(items) && return "$k's library is empty. Propose what the project works from with `library_add`."
    io = IOBuffer()
    for x in items
        name = x.kind == "paper" ? cited_as(x.target) : x.target
        print(io, "- ", library_noun(x), " ", name, x.label == x.target || isempty(x.label) ? "" : " ($(x.label))")
        x.by_agent && print(io, x.added_by == LIBRARY_JUDGE ? " [included by the judge]" : " [added by $(x.added_by)]")
        isempty(x.why) || print(io, ": ", x.why)
        x.rating === nothing || print(io, " · rated $(RELEVANCE[x.rating.relevance+1]) for the project",
                                      x.rating.current ? "" : " (before its brief changed)")
        cites = [x.tasks; x.findings]
        isempty(cites) || print(io, " · cited by ", join(cites, ", "))
        x.id > 0 && print(io, " · item $(x.id)")
        println(io)
    end
    return String(take!(io))
end
