# Records on the site: a record's page, made from its kind's template (see `TEMPLATED`) and drawn
# from its data, and the page listing them. No record is built into the site, open or not: the
# service answers at the addresses a built page would have, to those who may see it (see
# `record_site_response`), in the shared service and run for one person alike.

"""
    record_page_json(kb, p, caller) -> Dict

The data of record `p`'s page for `caller` (KBRecordPage.vue lays it out): what it is and where it came
from (its date, people, label, source and address, and for a vault's note held for `caller` the link
opening it in their Obsidian), its
projects and access, its summary and topics, its text with its figures in place and captioned, its
transcript, and how it is cited (see [`cite_json`](@ref)).
"""
function record_page_json(kb::KB, p, caller::Caller)
    id, slug = String(p.doc_id), page_slug(p.doc_id)
    r = record_row(kb, id)
    doc = record_document(kb, id)
    summary, topics = split_topics(coalesce(scalar(kb,
        "SELECT text FROM summaries WHERE paper_id = ? AND unit_key LIKE 'p:%' AND summarizer = ?",
        (p.id, something(shown_summarizer(kb, id), ""))), ""))
    src(f) = "/api/figures/$slug/$(f["file"])"
    figures = Dict(String(f["name"]) => f for f in doc["figures"])
    placed = Set{String}()
    # A figure's image, as the text names it, becomes the figure with its caption beneath it.
    function shown(text)
        replace(text, FIGURE_IMAGE => function (m)
            name = String(match(FIGURE_IMAGE, m)[1])
            haskey(figures, name) || return m
            push!(placed, name)
            f = figures[name]
            caption = md_escape(String(f["caption"]))
            return "\n\n![$caption]($(src(f)))\n\n" * (isempty(caption) ? "" : "*$caption*\n\n")
        end)
    end
    sections = [Dict("heading" => String(s["heading"]), "text" => shown(String(s["text"]))) for s in doc["sections"]]
    titles = Dict(String(x.key) => String(x.name) for x in query(kb, "SELECT key, name FROM projects"))
    return Dict{String,Any}(
        "id" => id, "slug" => slug, "title" => String(p.title), "date" => r.happened, "day" => record_day(r.happened), "cite" => cite_json(kb, id),
        "people" => json_list(p.authors), "label" => r.label, "source" => r.source, "url" => r.url, "access" => p.access,
        "note" => record_note(kb, id), "updated" => r.updated_at, "obsidian" => r.source == "obsidian" && holds(kb, caller, id) ? obsidian_link(kb, id) : "",
        "projects" => [Dict("key" => k, "name" => get(titles, k, k)) for k in document_projects(kb, id)],
        "summary" => summary, "topics" => topics, "read" => !ismissing(scalar(kb, "SELECT 1 FROM parses WHERE paper_id = ?", (p.id,))),
        "sections" => sections,
        "figures" => [Dict("name" => n, "caption" => f["caption"], "src" => src(f), "placed" => n in placed)
                      for (n, f) in ((String(f["name"]), f) for f in doc["figures"])],
        "transcript" => [Dict("speaker" => t["speaker"], "start" => t["start"], "end" => t["end"], "text" => t["text"])
                         for t in doc["transcript"]])
end

"""
The addresses of a record's page, its script (a copy of its kind's template's, see
[`stamp_templates!`](@ref)) and its data on the site, each with the record's slug (its id, which
[`page_slug`](@ref) leaves as it is).
"""
const RECORD_ADDRESSES = [
    r"^(?:generated/)?kb/records/(?<slug>rec-[a-z0-9-]+)(?:\.html)?$" => :page,
    r"^assets/(?:generated_)?kb_records_(?<slug>rec-[a-z0-9-]+)\.md(?<tail>\..+\.js)$" => :page_script,
    r"^kb-data/records/(?<slug>rec-[a-z0-9-]+)\.json$" => :page_data]

"""
    record_site_response(kb, caller, path; req = nothing) -> Union{HTTP.Response,Nothing}

The answer to a request for the site's `path` when it names a record's page, script or data (see
`RECORD_ADDRESSES`): to a caller who may see the record (see [`document_visible`](@ref)), what a
built page would have there, its page a copy of the records' built template and its data from the
knowledge base; for a record not here, or to anyone else, the site's 404 page. `nothing` for any
other path, and for a page whose template the site served lacks.
"""
function record_site_response(kb::KB, caller::Caller, path::AbstractString; req::Union{HTTP.Request,Nothing} = nothing)
    rel = lstrip(path, '/')
    i = findfirst(((re, _),) -> occursin(re, rel), RECORD_ADDRESSES)
    i === nothing && return nothing
    re, what = RECORD_ADDRESSES[i]
    m = match(re, rel)
    rows = query(kb, "SELECT * FROM papers WHERE doc_id = ? AND $(kind_in(RECORD))", (m[:slug],))
    (isempty(rows) || !document_visible(kb, caller, first(rows).doc_id)) && return not_found_page(kb.config)
    p = first(rows)
    what == :page_data && return live_data_response(record_page_json(kb, p, caller))
    return live_page_response(kb, "records", "kb/records/$(p.doc_id)", what, m; req)
end

"A page's data, answered for one caller: not kept by the browser."
live_data_response(data) = (r = json_response(data); HTTP.setheader(r, "Cache-Control" => "no-store"); r)

"""
    live_page_response(kb, kind, page, what, m; req = nothing) -> Union{HTTP.Response,Nothing}

A page of templated `kind` (see `TEMPLATED`) the service answers rather than the site (`page`, its
address without `.html`): for `what` `:page`, the kind's built template; for `:page_script`, the copy of
its script that names `page`, its tail `m[:tail]`. `nothing` when the site served lacks the template.
"""
function live_page_response(kb::KB, kind::AbstractString, page::AbstractString, what::Symbol, m; req = nothing)
    root = current_site(kb.config)
    root === nothing && return nothing
    template = Dict(TEMPLATED)[kind].template
    if what == :page
        f = joinpath(root, template * ".html")
        return isfile(f) ? file_response(f; req) : nothing
    end
    scripts = template_scripts(root, template)
    j = findfirst(((tail, _),) -> copy_tail(tail) == m[:tail], scripts)
    j === nothing && return nothing
    return HTTP.Response(200, ["Content-Type" => CONTENT_TYPES[".js"], "Cache-Control" => "no-cache"],
                         own_script(last(scripts[j]), template, page))
end

"The addresses of a paper's page, its script and its data on the site, each with the paper's slug (see [`page_slug`](@ref))."
const PAPER_ADDRESSES = [
    r"^(?:generated/)?kb/papers/(?<slug>[^/]+?)(?:\.html)?$" => :page,
    r"^assets/(?:generated_)?kb_papers_(?<slug>[^/]+?)\.md(?<tail>\..+\.js)$" => :page_script,
    r"^kb-data/papers/(?<slug>[^/]+)\.json$" => :page_data]

"""
    closed_paper_response(kb, caller, path; req = nothing) -> Union{HTTP.Response,Nothing}

The answer to a request for the site's `path` when it names the page, script or data (see
`PAPER_ADDRESSES`) of a paper not open to every reader, which the site is built without (see
document_access.jl): to one who may see it, what a built page would have there, its data from the
knowledge base; to anyone else, the site's 404 page. `nothing` for any other path, which the site answers.
"""
function closed_paper_response(kb::KB, caller::Caller, path::AbstractString; req::Union{HTTP.Request,Nothing} = nothing)
    rel = lstrip(path, '/')
    i = findfirst(((re, _),) -> occursin(re, rel), PAPER_ADDRESSES)
    i === nothing && return nothing
    re, what = PAPER_ADDRESSES[i]
    m = match(re, rel)
    rows = query(kb, """SELECT doc_id FROM papers WHERE access != 'open' AND $(literature_sql(closed = true))
                        AND replace(replace(doc_id, '.', '-'), '/', '-') = ?""", (m[:slug],))
    isempty(rows) && return nothing
    id = String(first(rows).doc_id)
    document_visible(kb, caller, id) || return not_found_page(kb.config)
    what == :page_data && return live_data_response(paper_json(site_paper(kb, id); notebooks = paper_notebooks(kb, id), cite = cite_json(kb, id)))
    return live_page_response(kb, "papers", "kb/papers/$(m[:slug])", what, m; req)
end

"""
    write_records_page(kb, dir; write) -> Bool

The page listing the records (`records.md` under `dir`), which the reader's are drawn into as it is
read (KBRecords.vue); it says when there are none at all. Returns whether there are any, for the
site's sidebar to link to it.
"""
function write_records_page(kb::KB, dir::AbstractString; write = write_if_changed)
    any = !ismissing(scalar(kb, "SELECT 1 FROM papers WHERE $(kind_in(RECORD)) LIMIT 1"))
    write(joinpath(dir, "records.md"), """
        # Records

        ```@raw html
        <KBRecords$(any ? "" : " none") />
        ```
        """)
    return any
end

# The records the caller may see, newest first: `?project=KEY` for a project's, `?source=…` for one
# source's.
route!("GET", "/api/records") do c
    Any[merge(Dict(pairs(r)), Dict(:slug => page_slug(r.id), :page => document_page(r.id), :day => record_day(r.date)))
        for r in visible_records(c.kb, c.caller; project = get(c.params, "project", ""), source = get(c.params, "source", ""))]
end

# Link a document to a project, or undo it: `{"project": KEY, "remove": true}`. Someone's private
# document is, to anyone else, none.
route!("POST", "/api/documents/:id/projects"; need = "paper.manage") do c
    b, id = json_body(c), managed_document(c.kb, c.caller, c[:id])
    key = String(get(b, "project", ""))
    get(b, "remove", false) === true ? unlink_document!(c.kb, id, key) : link_document!(c.kb, id, key)
    Dict("id" => id, "projects" => document_projects(c.kb, id))
end
