# A small HTTP JSON API over the knowledge base, for the docs site's components in their live mode.
# The site and the API are served from one origin (under `zemi dev` too, through the development
# server's proxy), so no other site is invited to read the answers (there are no CORS headers), and a
# request naming another host is refused (see `local_host`). Writes (adding, reindexing, removing
# documents) are accepted only from pages served on this machine and only with an `X-Zemi` header,
# which a plain form post cannot send, so another web page open in the browser cannot change the
# knowledge base. Each endpoint is a route (see routes.jl), declared below with what it answers.

"""
Who added something through the site: in the shared service the person signed in; otherwise the
name given with it, else whoever runs the knowledge base.
"""
function adder(by, caller::Caller)
    caller.via == :local || return caller_name(caller)
    name = strip(string(something(by, "")))
    return isempty(name) ? caller_name(caller) : String(name)
end

"""
Whether `caller` may see conversation `chat`: their own, in the shared service; any, run for one person.
"""
chat_access(kb::KB, caller::Caller, chat::AbstractString) = caller.via == :local || chat_owner(kb, chat) == caller.user_id

"Who the caller is and what they may do, for the site to show what they can use."
function me_json(kb::KB, c::Caller)
    Dict("name" => caller_name(c), "id" => person_id(c), "email" => c.email, "via" => string(c.via), "permissions" => sort!(collect(c.permissions)),
         "quotas" => Dict(k => quota_left(kb, c, k) for k in ("tutor", "notebook")),
         "offer_notifications" => kb.config.shared.offer_notifications,
         # An admin viewing as this person: the admin, to go back to.
         "admin" => c.admin === nothing ? nothing : coalesce(scalar(kb, "SELECT email FROM users WHERE id = ?", (c.admin,)), ""))
end

# What of a change is kept in the audit log: what it was done to, never what someone wrote (a
# message to the tutor, a tutoring profile).
const AUDITED_FIELDS = ("paper", "id", "ids", "action", "anyway", "arxiv", "day", "source", "chat", "another", "again", "unread",
                        "project", "status", "key",
                        "email", "roles", "disabled", "who", "write", "revoke", "delete", "permissions", "quotas", "changes", "days")

const LOCAL_ORIGIN = r"^https?://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$"

"""
Whether a request to the knowledge base run for one person names this machine as its host: one that
names another (a site rebinding its own name to 127.0.0.1) is refused, as another site's page.
"""
local_host(req::HTTP.Request) = (h = HTTP.header(req, "Host", ""); isempty(h) || occursin(r"^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$", h))

"Whether a request may change the knowledge base: from a page on this machine, with the API's header."
function write_allowed(req::HTTP.Request)
    origin = HTTP.header(req, "Origin", "")
    return (isempty(origin) || occursin(LOCAL_ORIGIN, origin)) && HTTP.header(req, "X-Zemi", "") == "1"
end

"""
A file the tutor made, as served to the drawer. Pages and SVG run sandboxed, in an origin of their
own, so their scripts cannot reach this API (whose writes need a local origin; see `write_allowed`).
"""
function chat_file_response(path::AbstractString)
    ext = lowercase(splitext(path)[2])
    type = get(Dict(".svg" => "image/svg+xml", ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg",
                    ".gif" => "image/gif", ".html" => "text/html; charset=utf-8", ".json" => "application/json"),
               ext, "text/plain; charset=utf-8")
    headers = ["Content-Type" => type, "X-Content-Type-Options" => "nosniff"]
    ext in (".html", ".svg") && push!(headers, "Content-Security-Policy" => "sandbox allow-scripts")
    return HTTP.Response(200, headers, read(path))
end

evidence_json(c::Config, es) = [Dict("ranking" => e.ranking, "ranking_label" => ranking_label(c, e.ranking),
    "rank" => e.rank, "matched" => e.label, "contribution" => e.contribution) for e in es]

# Where a hit and its passages are on the site, relative to the knowledge base's pages: its kind's
# page (see `DocumentKind`), and each passage on its section's page for a kind whose sections have them;
# its page's whole address (`link`), for a client outside the site; and what a reader is told of where
# it came from (a record's label and date).
function hit_json(kb::KB, h::PaperHit)
    c = kb.config
    kind = something(document_kind(h.doc_id), PAPER)
    slug = page_slug(h.doc_id)
    r = record_row(kb, h.doc_id)
    Dict("id" => h.doc_id, "slug" => slug, "kind" => kind.name, "note" => document_note(kb, h.doc_id),
         "record" => r === nothing ? nothing : Dict("label" => r.label, "day" => record_day(r.happened), "source" => r.source),
         "page" => kind.page(slug), "link" => document_link(c, h.doc_id), "title" => h.title, "authors" => first(h.authors, 6),
         "published" => h.published, "category" => h.category, "score" => h.score, "max_score" => h.max_score,
         "evidence" => evidence_json(c, h.evidence),
         "passages" => [Dict("section" => p.section, "page_start" => p.page_start, "page_end" => p.page_end,
                             "page" => kind.section_page === nothing ? nothing : kind.section_page(slug, p.section),
                             "text" => p.text, "score" => p.score, "evidence" => evidence_json(c, p.evidence))
                        for p in h.passages])
end

function status_json(kb::KB)
    n(sql) = scalar(kb, sql)
    counts = Dict(r.layer => (; r.n, r.papers) for r in query(kb,
        "SELECT layer, count(*) AS n, count(DISTINCT paper_id) AS papers FROM embeddings GROUP BY layer"))
    dims = Dict(r.name => r.dim for r in query(kb, "SELECT name, dim FROM layers"))
    Dict("papers" => n("SELECT count(*) FROM papers"), "processed" => n("SELECT count(*) FROM parses"),
         "passages" => n("SELECT count(*) FROM chunks"),
         "keyword" => Dict("default" => kb.config.search_keyword,
                           "description" => ranking_description(kb.config, "keyword")),
         "layers" => [Dict("name" => l.name, "label" => ranking_label(kb.config, l.name),
                           "description" => ranking_description(kb.config, l.name),
                           "model" => model_name(l.model), "unit" => string(l.unit), "source" => l.source,
                           "dim" => get(dims, l.name, nothing),
                           "vectors" => get(counts, l.name, (; n = 0)).n,
                           "papers" => get(counts, l.name, (; papers = 0)).papers,
                           "default" => l.name in kb.config.search_layers, "trial" => l.trial)
                      for l in kb.config.layers if !l.trial || haskey(counts, l.name)],
         # The Manage actions this machine cannot run, with why, for each kind of document.
         "cannot" => Dict(a => Dict(k.name => cannot_run(kb, a, k; fresh = false) for k in DOCUMENT_KINDS)
                          for a in keys(ACTIONS)))
end

"Which of `ids` are read already, so adding them again adds nothing."
already_read(kb::KB, ids) = [id for id in ids if !ismissing(scalar(kb,
    "SELECT 1 FROM parses x JOIN papers p ON p.id = x.paper_id WHERE p.doc_id = ?", (id,)))]

"""
The action names `POST /api/actions` takes, with what each runs on its documents. Each is given who
asked (`by`) and why (`why`), which dropping keeps.
"""
const ACTIONS = Dict(
    "ingest" => (kb, ids, job; _...) -> ingest!(kb, ids; progress = m -> report!(job, m), cancelled = () -> cancelled(job)),
    "reindex" => (kb, ids, job; _...) -> reindex!(kb, ids; progress = m -> report!(job, m), cancelled = () -> cancelled(job)),
    "resummarize" => (kb, ids, job; _...) -> resummarize!(kb, ids; progress = m -> report!(job, m), cancelled = () -> cancelled(job)),
    "classify" => (kb, ids, job; _...) -> join([begin
            report!(job, "[$i/$(length(ids))] classifying $id")
            "$id\n" * format_classification(classify!(kb, id))
        end for (i, id) in enumerate(ids) if !cancelled(job)], "\n\n"),
    "refresh" => function (kb, ids, job; _...)
        uploads = filter(is_upload, ids)
        for (i, id) in enumerate(uploads)
            report!(job, "[$i/$(length(uploads))] reading $id's title again")
            reread_upload!(kb, id)
        end
        papers = filter(is_arxiv_id, ids)
        isempty(papers) && return length(uploads)
        report!(job, "fetching arXiv metadata")
        return refresh_metadata!(kb, papers; force = true) + length(uploads)
    end,
    "references" => (kb, ids, job; _...) -> begin
        references_report(fetch_references!(kb, filter(id -> something(document_kind(id), RECORD).name == PAPER.name, ids);
                                            progress = m -> report!(job, m), cancelled = () -> cancelled(job)))
    end,
    "share" => (kb, ids, job; _...) -> set_shared!(kb, ids, true),
    "unshare" => (kb, ids, job; _...) -> set_shared!(kb, ids, false),
    "drop" => (kb, ids, job; by = nothing, why = "") -> [begin
            report!(job, "dropping $id")
            drop!(kb, id; by = something(by, "someone"), why)
            id
        end for id in ids])

function start_action(kb::KB, action::AbstractString, ids::Vector{String}; by = nothing, why::AbstractString = "")
    haskey(ACTIONS, action) || error("No action \"$action\"; the actions are $(join(sort!(collect(keys(ACTIONS))), ", "))")
    isempty(ids) && error("No documents.")
    for id in ids
        ismissing(paper_id(kb, id)) && not_found("No document $id")
    end
    blocked = cannot_run(kb, action, ids)
    isempty(blocked) || error("Can't $action here: ", join(blocked, "; "))
    label = length(ids) == 1 ? "$action $(only(ids))" : "$action $(length(ids)) documents"
    return start_job(job -> ACTIONS[action](kb, ids, job; by, why), label; ids, changes = changes_stamp(kb.config))
end

"""
    start_record(kb, ids) -> Job

Fetch the arXiv records of papers just recorded and embed their titles and abstracts, as a job: they
are then found by search and placed in the landscape, without being read.
"""
function start_record(kb::KB, ids::Vector{String})
    return start_job(job -> record_papers!(kb, ids, job), "record $(length(ids)) paper(s)"; ids, changes = changes_stamp(kb.config))
end

"What [`start_record`](@ref)'s job does: fetch the arXiv records of papers `ids` and embed their abstracts, reporting to `job`."
function record_papers!(kb::KB, ids::Vector{String}, job)
    report!(job, "fetching arXiv records")
    fetched = refresh_metadata!(kb, ids)
    blocked = cannot_run(kb, "embed", ids)
    isempty(blocked) || return "Recorded $(length(ids)) paper(s), $fetched record(s) fetched; not embedded: $(join(blocked, "; "))"
    embedded = embed_records!(kb, ids; progress = m -> report!(job, m), cancelled = () -> cancelled(job))
    listed = fetch_references!(kb, ids; progress = m -> report!(job, m), cancelled = () -> cancelled(job))
    return "Recorded $(length(ids)) paper(s): $fetched arXiv record(s) fetched, $embedded abstract(s) embedded. " * references_report(listed)
end

"""
    start_adding(kb, refs; source = "added", by = nothing, anyway = false, read = true) -> (ids, job)

Add the papers `refs` name (see [`add_papers!`](@ref)) and read them, or with `read = false` record
them (see [`start_record`](@ref)), as a job. A work named by DOI is looked up in the job, as that
takes requests (see [`add_work!`](@ref)): `ids` are the documents added at once, and the job notes
the DOIs' as it finds them. One dropped here is refused at once unless `anyway`, as by hand. `then`
is given the documents as they are known, before they are read: to put them in a project's library.
"""
function start_adding(kb::KB, refs::Vector{String}; source::AbstractString = "added", by = nothing, anyway::Bool = false,
                      read::Bool = true, then = ids -> nothing)
    dois = filter(s -> work_doi(s) !== nothing, refs)
    if !anyway && source in BY_HAND
        for s in dois
            d = dropped_as(kb; doi = work_doi(s))
            d === nothing || throw(DroppedError(d))
        end
    end
    ids = add_papers!(kb, setdiff(refs, dois); source, by, anyway)
    then(ids)
    isempty(dois) && return (ids, read ? start_action(kb, "ingest", ids) : start_record(kb, ids))
    read && (blocked = cannot_run(kb, "ingest", String[]); isempty(blocked) || error("Can't ingest here: ", join(blocked, "; ")))
    job = start_job("add $(length(refs)) paper(s)"; ids, changes = changes_stamp(kb.config)) do job
        report!(job, "looking up $(length(dois)) DOI(s)")
        found = unique!([ids; add_papers!(kb, dois; source, by, anyway)])
        then(setdiff(found, ids))
        foreach(id -> id in job.ids || push!(job.ids, id), found)
        read ? ingest!(kb, found; progress = m -> report!(job, m), cancelled = () -> cancelled(job)) : record_papers!(kb, found, job)
    end
    return (ids, job)
end

"""
Paper `id`, for `caller` to have the tutor or an agent work from, which adds it when the knowledge
base does not have it: refused then unless they may add papers (`paper.add`), and refused as none
when it is a document they may not see (see [`document_visible`](@ref)).
"""
function addable_paper(kb::KB, caller::Caller, id::AbstractString)
    ismissing(paper_id(kb, id)) && !can(caller, "paper.add") &&
        not_permitted("Not permitted: $id is not in the knowledge base, and adding a paper needs paper.add")
    return seen_document(kb, caller, id)
end

# ── The routes ────────────────────────────────────────────────────────────────────────────────────

"""
`?k=` as an integer within `range`, else `default`.
"""
int_param(params, k, default::Integer, range = typemin(Int):typemax(Int)) =
    clamp(something(tryparse(Int, get(params, k, "")), default), first(range), last(range))

# Papers, layers and whether the services are up, with the caller, the site's build served and how
# long a new one has been building (seconds), for the top bar to offer a reload when it changes.
route!("GET", "/api/status") do c
    building = lock(() -> SITE.building && SITE.started !== nothing ? round(Int, Dates.value(now() - SITE.started) / 1000) : nothing, SITE_LOCK)
    merge(status_json(c.kb), Dict("me" => me_json(c.kb, c.caller), "build" => SITE.id, "building" => building))
end

# Hybrid search: papers with their best passages, and the findings of the projects the caller sees,
# with the address of the site's search page for the same query (`link`).
# `?layers=a,b`, `all` or `none` and `?keyword=0|1` default to the config's; `?kinds=paper,code,record`
# finds only those, and `finding` among them the findings (see `search_kinds`).
route!("GET", "/api/search") do c
    kb, params = c.kb, c.params
    q = strip(get(params, "q", ""))
    isempty(q) && error("No query.")
    limit = int_param(params, "limit", 10, 1:50)
    layers = let l = get(params, "layers", "")
        isempty(l) ? kb.config.search_layers : l == "all" ? nothing : l == "none" ? String[] : split_list(l)
    end
    keyword = get(params, "keyword", kb.config.search_keyword ? "1" : "0") in ("1", "true")
    kinds = get(params, "kinds", "")
    want = search_kinds(kinds)
    view = get(params, "view", "")
    quick = view == "suggestions"
    project = uppercase(named_project(c))
    scope = isempty(project) ? nothing : union(library_papers(kb, project),
        Set(id for (id, keys) in documents_projects(kb) if project in keys))
    excluded = unfound_documents(kb, c.caller)
    t = @elapsed hits = want.documents && kinds != "task" ? search(kb, q; limit, layers, keyword, want.kinds,
        only = scope, except = excluded) : []
    projects = !can(c.caller, "tasks.view") ? Set{String}() :
               isempty(project) ? visible_projects(kb, c.caller) : Set([project])
    no_meaning(kb, text) = Tuple{Int,String}[]
    found = want.findings && !isempty(projects) ? search_findings(kb, q; projects, limit = want.documents ? 5 : 3limit,
        meaning = quick ? no_meaning : finding_meaning_ranking) : NamedTuple[]
    page = site_link(kb.config, "kb/index")
    link = isempty(page) ? "" : page * "?q=" * HTTP.escapeuri(q)
    isempty(link) || isempty(project) || (link *= "&project=" * HTTP.escapeuri(project))
    isempty(link) || isempty(kinds) || (link *= "&kind=" * HTTP.escapeuri(kinds))
    result = Dict{String,Any}("query" => q, "seconds" => t, "k" => kb.config.rrf_k, "hits" => [hit_json(kb, h) for h in hits],
                              "link" => link, "findings" => Any[Dict(pairs(f)) for f in found])
    if view in ("suggestions", "results") && !isempty(projects) && (isempty(kinds) || "task" in split_list(kinds))
        tasks = search_tasks(kb, q; project, projects, limit, me = my_name(c), meaning = quick ? no_meaning : task_meaning_ranking)
        result["tasks"] = [(; t.ref, t.title, t.matches) for t in tasks]
    end
    if view in ("suggestions", "results") && can(c.caller, "tasks.view")
        refs = at_reference_matches(kb, q; limit, project, c.caller, projects, only = scope, except = excluded)
        selected = split_list(kinds)
        function include_ref(r)
            r.kind in ("person", "code") && return false
            kind = r.kind == "paper" ? something(document_kind(r.target), PAPER).name : r.kind
            return isempty(selected) || kind in selected
        end
        result["references"] = filter(include_ref, refs)
    end
    return result
end

route!(c -> live_data_response(author_publications(c.kb, c.caller)), "GET", "/api/author-publications")

# A catalogue correction is scoped to one byline on one visible work.
route!("POST", "/api/author-orcid"; need = "paper.manage") do c
    d = json_body(c)
    id = String(get(d, "paper", ""))
    name = String(get(d, "name", ""))
    slot = get(d, "position", 0)
    input = get(d, "orcid", "")
    input isa AbstractString || error("Enter an ORCID iD")
    uri = orcid_uri(input)
    isempty(strip(input)) || uri !== nothing || error("Check the ORCID spelling and final check digit")
    transaction(c.kb) do
        seen_document(c.kb, c.caller, id)
        rows = query(c.kb, "SELECT authors, author_orcids FROM papers WHERE doc_id = ? AND $(literature_sql(closed = true))", (id,))
        isempty(rows) && not_found("No such paper")
        row = only(rows)
        names = json_list(row.authors)
        record = byline_record(names, row.author_orcids)
        ids = record.ids
        slot isa Int && 1 <= slot <= length(names) && byline_name(names[slot]) == name &&
            haskey(d, "previous") && ids[slot] == d["previous"] || throw(Refusal(409, "The byline changed. Reload the authors page."))
        ids[slot] = uri
        execute!(c.kb, "UPDATE papers SET author_orcids = ? WHERE doc_id = ?", (stored_orcids(names, ids; curated = union(record.curated, [slot])), id))
        audit!(c.kb, c.caller, "paper.author_orcid"; target = id, detail = Dict("position" => slot, "orcid" => uri))
    end
    documents_changed!(c.kb.config, [id])
    (; orcid = uri)
end

# One paper, as on its page.
route!("GET", "/api/paper/*paper") do c
    sp = site_paper(c.kb, seen_document(c.kb, c.caller, normalize_id(c[:paper])))
    Dict("id" => sp.doc_id, "title" => sp.title, "authors" => sp.authors, "published" => sp.published, "category" => sp.category,
         "abstract" => sp.abstract, "summary" => sp.summary, "topics" => sp.topics, "sections" => sp.sections, "related" => sp.related)
end

"Paper `id`, refused as none unless the knowledge base has it."
known_paper(kb::KB, id::AbstractString) = (ismissing(paper_id(kb, id)) && not_found("No paper $id."); id)

# A section's text (`?id=…&section=…`).
route!("GET", "/api/paper-text") do c
    id = known_paper(c.kb, seen_document(c.kb, c.caller, normalize_id(get(c.params, "id", ""))))
    section_text_json(c.kb, id, int_param(c.params, "section", -1))
end

# The size of a paper's pages (`?id=…&pages=3-5`), in PDF points.
route!("GET", "/api/paper-pages") do c
    id = known_paper(c.kb, seen_document(c.kb, c.caller, normalize_id(get(c.params, "id", ""))))
    m = match(r"^(\d+)-(\d+)$", get(c.params, "pages", ""))
    m === nothing && error("Name the pages as 3-5.")
    a, b = parse(Int, m[1]), parse(Int, m[2])
    b - a < 200 || error("Ask for at most 200 pages.")
    [Dict("page" => p.page, "width" => p.width, "height" => p.height) for p in paper_pages(c.kb, id, a, b)]
end

# A page of it, drawn (`?id=…&page=3&width=1200&theme=dark`).
route!("GET", "/api/page-image") do c
    id = known_paper(c.kb, seen_document(c.kb, c.caller, normalize_id(get(c.params, "id", ""))))
    file_response(page_file(c.kb, id, int_param(c.params, "page", 1, 1:100_000);
                             width = int_param(c.params, "width", 1200, 100:4000), theme = get(c.params, "theme", "")); c.req)
end

# Its PDF, for the browser's own viewer: an arXiv paper's fetched and kept when not here.
route!("GET", "/api/pdf/*paper") do c
    id = known_paper(c.kb, normalize_id(c[:paper]))
    r = file_response(paper_pdf(c.kb, id); c.req)
    HTTP.setheader(r, "Content-Disposition" => "inline; filename=\"$(page_slug(id)).pdf\"")
    r
end

# The papers nearest by their paper-level vectors, each with the address of its page.
route!("GET", "/api/similar/*paper") do c
    near = related_papers(c.kb, seen_document(c.kb, c.caller, normalize_id(c[:paper])); limit = int_param(c.params, "limit", 8, 1:50),
                          except = unfound_documents(c.kb, c.caller))
    [Dict("doc_id" => h.doc_id, "title" => h.title, "score" => h.score, "page" => document_link(c.kb.config, h.doc_id)) for h in near]
end

# A paper's figures and tables (`?id=…`), and one of them, cut when it was read: sent as it is looked
# at, never built into the site. A document added here is named by its id (its slug), and its figures
# are sent only to those who may see it (a record's).
route!(c -> figures_json(c.kb, seen_document(c.kb, c.caller, normalize_id(get(c.params, "id", "")))), "GET", "/api/figures")
route!("GET", "/api/figures/:paper/:file") do c
    local_kind(c[:paper]) === nothing || seen_document(c.kb, c.caller, c[:paper])
    f = figure_file(c.kb, c[:paper], c[:file]; theme = get(c.params, "theme", ""))
    isfile(f) ? file_response(f; c.req) : not_found("No such figure.")
end

# The clients the person who runs a knowledge base for one person connected (see oauth.jl), and
# revoking one: theirs alone, from its pages, not a client's token.
owner_only(c) = c.caller.via == :local || not_permitted("Not permitted: the connections are those of the person who runs this knowledge base")
route!("GET", "/api/connections"; need = "config.edit") do c
    owner_only(c)
    Any[Dict(pairs(t)) for t in owner_tokens(c.kb)]
end
route!("POST", "/api/connections/:id/revoke"; need = "config.edit") do c
    owner_only(c)
    id = tryparse(Int, c[:id])
    (id === nothing || !any(t -> t.id == id, owner_tokens(c.kb))) && not_found("No connection $(c[:id])")
    revoke_token!(c.kb, id)
    Dict("id" => id, "revoked" => true)
end

# The documents of one kind most recently posted or added (`?kind=paper|code|record|resource&limit=…`),
# of those the caller may find: the Knowledge base page's list, while its search is set to that kind.
route!("GET", "/api/recent") do c
    kind = get(c.params, "kind", "")
    any(k -> k.name == kind, DOCUMENT_KINDS) || error("No kind of document named $(repr(kind))")
    found = list_documents(c.kb; state = kind, except = unfound_documents(c.kb, c.caller), limit = int_param(c.params, "limit", 15, 1:100))
    Any[Dict("id" => d.id, "page" => d.page, "title" => d.title, "authors" => d.authors, "kind" => d.kind, "posted" => d.posted)
        for d in found.documents]
end

# Documents, for managing them (`?q=…&state=…&limit=…&offset=…`): every one, for those who manage them;
# for anyone else, their own (`state=mine`).
route!("GET", "/api/documents"; need = "library") do c
    state = get(c.params, "state", "")
    can(c.caller, "paper.manage") || state == "mine" || not_permitted("Not permitted (paper.manage): ask for state=mine, your own documents")
    held = c.caller.user_id === nothing ? Set{String}() : held_documents(c.kb, c.caller.user_id)
    list_documents(c.kb; q = get(c.params, "q", ""), state, except = others_private(c.kb, c.caller), held,
                   limit = int_param(c.params, "limit", 50, 1:500), offset = int_param(c.params, "offset", 0, 0:typemax(Int)))
end

# Add a document and start reading it: a PDF as the body (`?name=…&title=…&by=…`), or JSON with
# `arxiv` (ids or URLs) or `codebase` (a repository, or a folder on this machine). With `"read": false` papers are only
# recorded, to be read in full later; `source` is how they came (see ARRIVALS), `by` who added them.
# A resource's PDF, uploaded to read it in full (see `promote_resource!`): the paper it becomes, being read.
route!("POST", "/api/resources/:id/pdf"; need = "paper.add") do c
    kb = c.kb
    blocked = cannot_run(kb, "ingest", PAPER)
    isempty(blocked) || error("Can't read documents here: ", join(blocked, "; "))
    path = tempname() * ".pdf"
    write(path, body_bytes(c))
    id = try
        promote_resource!(kb, c[:id], path; by = adder(nothing, c.caller))
    finally
        rm(path; force = true)
    end
    Dict("id" => id, "page" => document_page(id), "job" => start_action(kb, "ingest", [id]).id)
end

route!("POST", "/api/documents"; need = "paper.add") do c
    kb, caller = c.kb, c.caller
    # Documents are added to be read, so nothing is added where they cannot be.
    blocked = cannot_run(kb, "ingest", PAPER)
    isempty(blocked) || error("Can't read documents here: ", join(blocked, "; "))
    pdf = occursin("pdf", lowercase(HTTP.header(c.req, "Content-Type", "")))
    b = pdf ? Dict{String,Any}() : json_body(c)
    # A project the papers go in the library of, as the caller's: they reach it as a contributor.
    project = strip(String(pdf ? get(c.params, "project", "") : get(b, "project", "")))
    why = strip(String(pdf ? get(c.params, "why", "") : get(b, "why", "")))
    isempty(project) || project_access(kb, caller, project) >= CONTRIBUTE ||
        not_permitted("Not permitted: adding to $(uppercase(project))'s library needs contributing to the project")
    shelve(ids) = isempty(project) || foreach(id -> library_add!(kb, project, "@" * id; why, by = person_of(c), caller), ids)
    if pdf
        path = tempname() * ".pdf"
        write(path, body_bytes(c))
        title = get(c.params, "title", "")
        id = try
            add_pdf!(kb, path; title = isempty(title) ? nothing : title, added_by = adder(get(c.params, "by", nothing), caller),
                     anyway = get(c.params, "anyway", "") == "true")
        finally
            rm(path; force = true)
        end
        shelve([id])
        return Dict("ids" => [id], "already" => already_read(kb, [id]), "job" => start_action(kb, "ingest", [id]).id)
    end
    # A document dropped here is added only `anyway`, which restores it.
    anyway = get(b, "anyway", false) === true
    # Codebases, one or several apart by commas or lines: read together. An organization's are chosen
    # from with /api/code-orgs.
    named = named_codebases(String(get(b, "codebase", "")))
    if !isempty(named)
        any(n -> named_org(n) !== nothing, named) && error("An organization is listed, to choose its repositories from, with /api/code-orgs")
        ids = [add_codebase_from!(kb, n; by = adder(get(b, "by", nothing), caller), anyway, caller) for n in named]
        shelve(ids)
        job = start_codebases_reading(kb, ids)
        return Dict("ids" => ids, "already" => already_read(kb, ids), "job" => job === nothing ? nothing : job.id)
    end
    read = get(b, "read", true) !== false
    ids, job = start_adding(kb, split_list(String(get(b, "arxiv", ""))); source = String(get(b, "source", "added")),
                            by = adder(get(b, "by", nothing), caller), anyway, read, then = shelve)
    read || return Dict("ids" => ids, "job" => job.id)
    Dict("ids" => ids, "already" => already_read(kb, ids), "job" => job.id)
end

# `{"action": …, "ids": […]}`: one of ACTIONS on documents, as a job.
route!("POST", "/api/actions"; need = "paper.manage") do c
    b = json_body(c)
    Dict("job" => start_action(c.kb, String(get(b, "action", "")), [normalize_id(String(x)) for x in get(b, "ids", [])];
                               by = adder(nothing, c.caller), why = String(get(b, "why", ""))).id)
end

# What was dropped and is kept out (see dropped.jl), latest first; restoring some (`{"ids": […]}`).
route!(c -> Dict("dropped" => [drop_json(d) for d in dropped_documents(c.kb)]), "GET", "/api/dropped"; need = "paper.manage")
route!("POST", "/api/dropped/restore"; need = "paper.manage") do c
    ids = [String(x) for x in get(json_body(c), "ids", [])]
    isempty(ids) && error("No documents.")
    foreach(id -> restore!(c.kb, id; by = adder(nothing, c.caller)), ids)
    Dict("restored" => ids)
end

# Background jobs and their progress: the list, and one (its starter's, see `job_visible`).
route!(c -> [job_json(j) for j in list_jobs()], "GET", "/api/jobs"; need = "jobs.view")
route!("GET", "/api/jobs/:id") do c
    j = get_job(c[:id])
    j === nothing || !job_visible(j, c.caller) ? not_found("No job $(c[:id])") : job_json(j)
end

# New arXiv papers in the watched categories, best placed first; checking arXiv now, as a job.
route!("GET", "/api/watch") do c
    kb = c.kb
    last = scalar(kb, "SELECT value FROM kv WHERE key = 'watch_checked_at'")
    Dict("checked" => coalesce(last, nothing), "categories" => kb.config.watch_categories, "days" => kb.config.watch_days,
         "papers" => watch_json(kb), "taken" => watch_taken_json(kb))
end
route!(c -> Dict("job" => start_watch(c.kb).id), "POST", "/api/watch/check"; need = "watch")

# The papers of the day, latest first.
route!("GET", "/api/daily") do c
    [Dict("day" => d.day, "id" => d.id, "title" => d.title, "status" => d.status, "error" => d.error,
          "computable" => get(d.computable, "tractable", false) === true, "notebook" => d.notebook_status) for d in dailies(c.kb)]
end

# A figure cut from a day's paper, at an address that stays: the site's copy is renamed with each build.
route!("GET", "/api/daily/:day/:file") do c
    occursin(r"^\d{4}-\d{2}-\d{2}$", c[:day]) && occursin(r"^[A-Za-z0-9._-]+\.(webp|png)$", c[:file]) || not_found("No such figure.")
    id = scalar(c.kb, "SELECT doc_id FROM daily WHERE day = ? ORDER BY picked_at DESC LIMIT 1", (c[:day],))
    f = ismissing(id) ? "" : joinpath(figures_dir(c.kb.config, id), c[:file])
    isfile(f) ? file_response(f; c.req) : not_found("No such figure.")
end

# Pick and analyse today's paper, as a job: `{"another": true}` for a new one, `{"again": true}` to
# analyse today's again.
route!("POST", "/api/daily"; need = "daily") do c
    b = json_body(c)
    Dict("job" => start_daily(c.kb; another = get(b, "another", false) === true, again = get(b, "again", false) === true,
                              day = string(get(b, "day", ""))).id)
end

# Make a notebook from a day's paper (`{"day": "yyyy-mm-dd"}`), as a job.
route!("POST", "/api/daily/notebook"; need = "notebook.create") do c
    day = String(get(json_body(c), "day", utc_today()))
    d = findfirst(r -> r.day == day, dailies(c.kb))
    d === nothing && not_found("No paper of the day for $day")
    spend!(c.kb, c.caller, "notebook")
    Dict("job" => start_notebook(c.kb, dailies(c.kb)[d].id).id)
end

# The conversations with the tutor about a paper: the caller's own, in the shared service (see `chat_access`).
route!("GET", "/api/chats/*paper"; need = "tutor") do c
    [Dict("id" => x.id, "title" => x.title, "updated_at" => x.updated_at, "messages" => x.messages)
     for x in chats(c.kb, normalize_id(c[:paper]); user = c.caller.via == :local ? nothing : c.caller.user_id)]
end

"Conversation `c[:chat]`, refused as none unless the caller may see it."
seen_chat(c::APICall) = (chat_access(c.kb, c.caller, c[:chat]) || not_found("Not found."); c[:chat])

# A conversation's messages, the tutor's latest as written so far.
route!("GET", "/api/chat/:chat"; need = "tutor") do c
    x = chat_messages(c.kb, seen_chat(c))
    Dict("id" => x.id, "paper" => x.paper, "title" => x.title, "doing" => x.doing, "notebook" => x.notebook,
         "messages" => [Dict("role" => m.role, "text" => m.text, "status" => m.status) for m in x.messages])
end

# A figure, page or file the tutor made in the conversation.
route!("GET", "/api/chat/:chat/files/:file"; need = "tutor") do c
    path = chat_file(c.kb, seen_chat(c), HTTP.unescapeuri(c[:file]))
    path === nothing ? not_found("Not found.") : chat_file_response(path)
end

# Ask the tutor about a paper: `{"paper": …, "message": …, "chat": … to go on, "profile": the
# student's tutoring profile}`. The profile comes from the student's browser with each message, and
# is not stored.
route!("POST", "/api/chat"; need = "tutor") do c
    b = json_body(c)
    chat = get(b, "chat", nothing)
    profile = first(String(something(get(b, "profile", nothing), "")), 4000)
    chat === nothing || chat_access(c.kb, c.caller, String(chat)) || not_found("Not found.")
    id = addable_paper(c.kb, c.caller, normalize_id(String(b["paper"])))
    spend!(c.kb, c.caller, "tutor")
    Dict("chat" => ask_chat!(c.kb, id, String(b["message"]); chat = chat === nothing ? nothing : String(chat),
                             profile, user = c.caller.user_id, c.caller))
end

# A paper's notebooks, with how each stands.
route!("GET", "/api/notebooks/*paper") do c
    [Dict("path" => n.path, "title" => n.title, "kind" => n.kind, "status" => n.status, "idea" => n.idea, "summary" => n.summary,
          "added_by" => n.added_by, "live" => get(NOTEBOOK_LIVE, n.path, nothing))
     for n in notebook_states(c.kb, normalize_id(c[:paper]))]
end

# Make a notebook from a paper (`{"id": …, "idea": "what to compute"}`), as a job.
route!("POST", "/api/notebook"; need = "notebook.create") do c
    b = json_body(c)
    id = addable_paper(c.kb, c.caller, normalize_id(String(b["id"])))
    spend!(c.kb, c.caller, "notebook")
    Dict("job" => start_notebook(c.kb, id; idea = String(get(b, "idea", ""))).id)
end

# Attach a notebook to a paper: its .jl source as the body (`?id=…&name=…&title=…&by=…`).
route!("POST", "/api/notebooks/upload"; need = "notebook.upload") do c
    p = c.params
    Dict("path" => add_notebook!(c.kb, normalize_id(get(p, "id", "")), String(body_bytes(c)); name = get(p, "name", "notebook.jl"),
                                 title = get(p, "title", ""), added_by = something(adder(get(p, "by", nothing), c.caller), "")))
end

# Works the papers cite and the knowledge base lacks; looking up on arXiv those cited only by DOI, as
# a job. The list takes the answers as they are stored, so the site is not rebuilt.
route!(c -> works_json(c.kb, missing_works(c.kb)), "GET", "/api/missing")
route!("POST", "/api/missing/find"; need = "paper.add") do c
    kb = c.kb
    job = start_job("find missing works on arXiv") do job
        report!(job, "gathering the works cited and missing")
        dois = [w.doi for w in missing_works(kb) if w.arxiv === nothing && w.doi !== nothing]
        n = find_on_arxiv!(kb, dois; progress = m -> report!(job, m))
        "Of $(length(dois)) works cited by DOI, $n newly found on arXiv."
    end
    Dict("job" => job.id)
end

# What a sync would do, the dataset's state, and the sync running; syncing and publishing, as jobs.
route!("GET", "/api/sync"; need = "sync") do c
    kb = c.kb
    plan = sync_plan(kb; unread = true)
    tasks = [Dict("id" => t.id, "title" => t.title, "action" => string(t.action), "reason" => t.reason,
                  "page" => document_page(t.id))
             for t in plan if t.reason != UNREAD]
    running = running_sync()
    kv(k) = (v = scalar(kb, "SELECT value FROM kv WHERE key = ?", (k,)); ismissing(v) ? nothing : v)
    dataset = Dict("role" => string(kb.config.dataset.role), "published_at" => kv("dataset_published_at"),
                   "stream" => kb.config.dataset.role == :publish ? stream_name(kb.config) : nothing,
                   "pulled" => kv("dataset_pulled"), "checked" => kv("dataset_checked"))
    Dict("tasks" => tasks, "unread" => count(t -> t.reason == UNREAD, plan), "dataset" => dataset,
         "job" => running === nothing ? nothing : running.id)
end
# How a document is cited (see `cite_json`), for a client inserting a citation.
route!("GET", "/api/cite/*paper") do c
    id = known_paper(c.kb, seen_document(c.kb, c.caller, normalize_id(c[:paper])))
    merge(cite_json(c.kb, id; space = cite_space(c.caller)), Dict("page" => document_link(c.kb.config, id)))
end

# The documents citation keys name (`?keys=a,b`, as notes cite them, see `cite_key`), for a client
# making a note's citations into links: each key's document, or `nothing` where it names none the
# caller may see.
route!("GET", "/api/cited") do c
    keys = unique([String(strip(k)) for k in split(get(c.params, "keys", ""), ',') if !isempty(strip(k))])
    length(keys) <= 200 || error("At most 200 keys at once")
    Dict{String,Any}(k => cited_json(c.kb, c.caller, k) for k in keys)
end

# The bibliography the caller may see, as BibTeX: `?keys=k1,k2` for only the documents cited by those
# keys (any not here are left out). Its ETag is its content's, so a client asks again cheaply.
route!("GET", "/api/bib") do c
    keys = isempty(get(c.params, "keys", "")) ? nothing : [String(strip(k)) for k in split(c.params["keys"], ',') if !isempty(strip(k))]
    text = bibliography(c.kb; caller = c.caller, keys)
    tag = "\"" * bytes2hex(sha256(text))[1:32] * "\""
    headers = ["Content-Type" => "text/plain; charset=utf-8", "ETag" => tag, "Cache-Control" => "private, no-cache"]
    tag in strip.(split(HTTP.header(c.req, "If-None-Match", ""), ',')) && return HTTP.Response(304, headers)
    return HTTP.Response(200, headers, text)
end

route!("POST", "/api/sync"; need = "sync") do c
    b = json_body(c)
    Dict("job" => start_sync(c.kb; unread = get(b, "unread", false) === true, resummarize = get(b, "resummarize", false) === true).id)
end
route!(c -> Dict("job" => start_publish(c.kb).id), "POST", "/api/publish"; need = "sync")

function job_json(j::Job)
    result = j.result === nothing ? nothing :
             j.result isa AbstractVector && !isempty(j.result) && first(j.result) isa NamedTuple && haskey(first(j.result), :ok) ?
                 format_ingest(j.result) : string(j.result)
    Dict("id" => j.id, "name" => j.name, "status" => string(j.status), "message" => j.message,
         "started" => iso(j.started), "finished" => j.finished === nothing ? nothing : iso(j.finished), "elapsed" => elapsed(j), "share" => j.share, "ids" => j.ids, "result" => result, "error" => j.error === nothing ? nothing : first(j.error, 1500))
end

"""
Apply changes to the package's code, and any migration they add to the open knowledge base, where
Revise is loaded (`zemi`, and `zemi --shared` unless `ZEMI_REVISE=0`), so the next request and
the jobs it starts run them. A change Revise cannot apply in place is reported once; it needs a
restart.
"""
function revise_code()
    isdefined(Main, :Revise) || return
    R = Main.Revise
    isempty(R.revision_queue) && return
    try
        # Revise runs its own code in the world it pinned when it loaded. Loaded after the packages it
        # tracks, as the zemi app loads it, its `revise` in that world leaves the queued changes
        # unapplied, so the pin is moved to the current world first.
        Base.invokelatest(R.advance_world!)
        Base.invokelatest(R.revise)
        # A change that adds a migration arrives with the code that needs it.
        Base.invokelatest(migrate_open!)
    catch e
        @warn "Revise could not apply a code change; restart to pick it up" exception = e maxlog = 1
    end
end

"""
    respond_local(kb, req) -> HTTP.Response

Answer a request to the knowledge base run for one person: from whoever runs it, with every
permission, and changes only from this machine's pages (see [`write_allowed`](@ref)).
"""
function respond_local(kb::KB, req::HTTP.Request; caller::Caller = local_caller(kb))
    # A page's request is its owner's, and changes only from this machine's pages; a client's token
    # (see `bearer_owner_token`) does what its permissions allow.
    caller.via == :owner || req.method != "POST" || write_allowed(req) ||
        return json_response(Dict("error" => "Only from this machine's pages."); status = 403)
    return handle(kb, req, caller)
end

"""
    bearer_owner_token(kb, req) -> Union{Caller,Nothing}

Run for one person, the caller a request's `Authorization: Bearer` token is: a client the person who
runs it connected (see oauth.jl), or `nothing` for none (the knowledge base's own key among them,
which `local_key_response` takes).
"""
function bearer_owner_token(kb::KB, req::HTTP.Request)
    auth = HTTP.header(req, "Authorization", "")
    startswith(auth, "Bearer ") || return nothing
    c = token_caller(kb, String(strip(auth[8:end])))
    return c.via == :owner ? c : nothing
end

