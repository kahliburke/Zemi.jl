# The knowledge base as a notebook reads it, over HTTP and as it is now: the documents the reader may
# see (see document_access.jl), each with the projects it belongs to and those whose library keeps it,
# so the notebook picks what it uses or asks for less (a project's, a kind, a search). A document's
# data is exported the first time it is asked for, in the dataset's layout (see `export_document`),
# and kept until it changes, so nothing is exported up front. A long poll answers when what the reader
# is served changes. A person reads as themselves; a project's hosted hub reads as its project's
# members do (see `dataset_reader`), so no token goes into a notebook.

# ── What changed ─────────────────────────────────────────────────────────────────────────────────
# Anything that may change what a reader is served (a document read or changed, its access or its
# projects, a library, a finding) moves the epoch; a reader's listing is made again, and its version
# moves only when the listing did.

const DATASET_CHANGED = Threads.Condition()
const DATASET_EPOCH = Ref(0)

"Note that something the dataset serves may have changed: a document, its access or projects, a library, a finding."
dataset_touched!() = lock(() -> (DATASET_EPOCH[] += 1; notify(DATASET_CHANGED)), DATASET_CHANGED)

dataset_epoch() = lock(() -> DATASET_EPOCH[], DATASET_CHANGED)

"Wait until the epoch is no longer `since`, or for `timeout` seconds."
function wait_dataset_epoch(since::Integer, timeout::Real)
    lock(DATASET_CHANGED) do
        DATASET_EPOCH[] == since || return
        t = Timer(_ -> lock(() -> notify(DATASET_CHANGED), DATASET_CHANGED), timeout)
        try
            while DATASET_EPOCH[] == since && isopen(t)
                wait(DATASET_CHANGED)
            end
        finally
            close(t)
        end
    end
end

# ── Every document, as of an epoch ───────────────────────────────────────────────────────────────

"""
Every document of a knowledge base as of an epoch: each `(; id, kind, title, year, fingerprint)` (see
[`fingerprints`](@ref)), the projects each is linked to (see [`documents_projects`](@ref)), and the
projects whose library keeps each.
"""
struct DatasetState
    epoch::Int
    documents::Vector{NamedTuple{(:id, :kind, :title, :year, :fingerprint),NTuple{5,String}}}
    linked::Dict{String,Vector{String}}
    libraries::Dict{String,Vector{String}}
end

const DATASET_STATES = WeakKeyDict{KB,DatasetState}()
const DATASET_LOCK = ReentrantLock()

"Knowledge base `kb`'s documents as they are now (see [`DatasetState`](@ref)), made again only after a change."
function dataset_state(kb::KB)
    epoch = dataset_epoch()
    s = lock(() -> get(DATASET_STATES, kb, nothing), DATASET_LOCK)
    s !== nothing && s.epoch == epoch && return s
    rows = query(kb, "SELECT doc_id, title, published FROM papers ORDER BY doc_id")
    prints = fingerprints(kb, [String(r.doc_id) for r in rows])
    documents = [(; id = String(r.doc_id), kind = something(document_kind(r.doc_id), PAPER).name,
                    title = String(coalesce(r.title, r.doc_id)),
                    year = (p = string(coalesce(r.published, "")); length(p) >= 4 ? p[1:4] : ""),
                    fingerprint = get(prints, r.doc_id, "")) for r in rows]
    libraries = Dict{String,Vector{String}}()
    for r in query(kb, """SELECT l.target, p.key FROM library l JOIN projects p ON p.id = l.project_id
                          WHERE l.kind IN ('paper', 'codebase') AND l.status = 'kept' ORDER BY p.key""")
        push!(get!(Vector{String}, libraries, String(r.target)), String(r.key))
    end
    s = DatasetState(epoch, documents, documents_projects(kb), libraries)
    lock(() -> (DATASET_STATES[kb] = s), DATASET_LOCK)
    return s
end

# ── Who reads ────────────────────────────────────────────────────────────────────────────────────

"""
    dataset_reader(project) -> Caller

Project `project`'s hosted hub reading the dataset for its notebooks: it sees what the project's
members see (see [`project_membership`](@ref)) while the project is hosted, and nothing of others.
"""
dataset_reader(project::AbstractString) =
    Caller(nothing, "$(uppercase(project)) server", "", Set(["read"]), :hosted_hub, nothing, Set([uppercase(String(project))]))

"The projects whose documents `caller` is told belong to them, and whose findings they read."
dataset_projects(kb::KB, caller::Caller) =
    caller.via == :hosted_hub ? Set(k for k in caller.projects if project_membership(kb, caller, k) >= VIEW) : visible_projects(kb, caller)

"Who reads, for telling their listings apart: a person, a hosted hub, or whoever runs the knowledge base."
reader_key(c::Caller) = c.via == :hosted_hub ? "hub:" * join(sort!(collect(c.projects)), ",") :
                        c.user_id === nothing ? string(c.via) : "user:$(c.user_id)"

# ── The listing ──────────────────────────────────────────────────────────────────────────────────

"""
What a reader asks to be listed: the documents of `project` (linked to it or kept in its library;
`""` for all), of `kinds` (any when empty), among `ids` (`nothing` for any), found by `q` (the best
`limit`; `""` for no search).
"""
Base.@kwdef struct DatasetAsk
    project::String = ""
    kinds::Vector{String} = String[]
    ids::Union{Set{String},Nothing} = nothing
    q::String = ""
    limit::Int = 100
end

"A request's query as a [`DatasetAsk`](@ref): `project`, `kind` (`paper,record`), `ids`, `q` and `limit`."
dataset_ask(params::AbstractDict) =
    DatasetAsk(; project = uppercase(strip(get(params, "project", ""))), kinds = split_list(get(params, "kind", "")),
               ids = (i = split_list(get(params, "ids", "")); isempty(i) ? nothing : Set(i)),
               q = strip(get(params, "q", "")), limit = int_param(params, "limit", 100, 1:1000))

"""
    dataset_listing(kb, caller, ask) -> (; version, entries)

The documents `caller` may see that `ask` names (see [`DatasetAsk`](@ref)), each a Dict of its `id`,
`kind`, `title`, `year`, `fingerprint`, and `projects` and `libraries`: the keys of the projects
`caller` sees that it is linked to, and whose library keeps it. Found by a search, they are in its
order, each with its `rank`. `version` changes whenever the listing does.
"""
function dataset_listing(kb::KB, caller::Caller, ask::DatasetAsk)
    s = dataset_state(kb)
    hidden = unfound_documents(kb, caller)
    mine = dataset_projects(kb, caller)
    isempty(ask.project) || ask.project in mine || not_found("No project $(ask.project)")
    tags(d, id) = [k for k in get(d, id, String[]) if k in mine]
    ranks = nothing
    if !isempty(ask.q)
        scope = isempty(ask.project) ? nothing :
            Set(id for id in union(keys(s.linked), keys(s.libraries)) if ask.project in get(s.linked, id, ()) || ask.project in get(s.libraries, id, ()))
        hits = search(kb, ask.q; limit = ask.limit, only = scope, except = hidden, kinds = isempty(ask.kinds) ? nothing : ask.kinds)
        ranks = Dict(h.doc_id => i for (i, h) in enumerate(hits))
    end
    entries = Dict{String,Any}[]
    for d in s.documents
        d.id in hidden && continue
        isempty(ask.kinds) || d.kind in ask.kinds || continue
        ask.ids === nothing || d.id in ask.ids || continue
        ranks === nothing || haskey(ranks, d.id) || continue
        projects, libraries = tags(s.linked, d.id), tags(s.libraries, d.id)
        isempty(ask.project) || ask.project in projects || ask.project in libraries || continue
        e = Dict{String,Any}("id" => d.id, "kind" => d.kind, "title" => d.title, "year" => d.year, "fingerprint" => d.fingerprint,
                             "projects" => projects, "libraries" => libraries)
        ranks === nothing || (e["rank"] = ranks[d.id])
        push!(entries, e)
    end
    ranks === nothing || sort!(entries; by = e -> e["rank"])
    version = bytes2hex(sha256(join((entry_line(e) for e in entries), '\n')))[1:24]
    remember_listing!(reader_key(caller), version, entries)
    return (; version, entries)
end

entry_line(e) = string(e["id"], ' ', e["fingerprint"], ' ', join(e["projects"], ','), ' ', join(e["libraries"], ','), ' ', get(e, "rank", ""))

# The listings readers were last given, by reader and version, so a reader that gives the version it
# has is told only what changed since. A reader is told only of its own.
const DATASET_LISTINGS = Dict{Tuple{String,String},Dict{String,String}}()
const DATASET_LISTINGS_ORDER = Tuple{String,String}[]
const DATASET_LISTINGS_KEPT = 256

function remember_listing!(reader::AbstractString, version::AbstractString, entries)
    lock(DATASET_LOCK) do
        k = (String(reader), String(version))
        haskey(DATASET_LISTINGS, k) && return
        DATASET_LISTINGS[k] = Dict(e["id"] => entry_line(e) for e in entries)
        push!(DATASET_LISTINGS_ORDER, k)
        length(DATASET_LISTINGS_ORDER) > DATASET_LISTINGS_KEPT && delete!(DATASET_LISTINGS, popfirst!(DATASET_LISTINGS_ORDER))
    end
end

"""
    listing_changes(caller, since, entries) -> Union{NamedTuple,Nothing}

What changed in `caller`'s listing since they were given version `since`: `(; changed, removed)`,
the entries new or different and the ids no longer listed; `nothing` when that version is not known
here (too old, or from before a restart), and the whole listing is what they need.
"""
function listing_changes(caller::Caller, since::AbstractString, entries)
    was = lock(() -> get(DATASET_LISTINGS, (reader_key(caller), String(since)), nothing), DATASET_LOCK)
    was === nothing && return nothing
    now_ids = Set(e["id"] for e in entries)
    return (; changed = [e for e in entries if get(was, e["id"], nothing) != entry_line(e)],
              removed = sort!([id for id in keys(was) if !(id in now_ids)]))
end

"The layers' dimensions, of those ingesting keeps."
function dataset_dims(kb::KB)
    dims = Dict(r.name => r.dim for r in query(kb, "SELECT name, dim FROM layers"))
    return Dict(l.name => dims[l.name] for l in ingest_layers(kb.config) if haskey(dims, l.name))
end

"""
    dataset_manifest(kb, caller, ask; since = "") -> Dict

The listing `caller` asked for (see [`dataset_listing`](@ref)), with the dataset's `format`, its
`profile` and the layers' `dims`. Given the `since` version they have, only the `documents` new or
changed since, with the ids `removed`, unless that version is not known here: `full` says which.
"""
function dataset_manifest(kb::KB, caller::Caller, ask::DatasetAsk; since::AbstractString = "")
    l = dataset_listing(kb, caller, ask)
    d = isempty(since) ? nothing : listing_changes(caller, since, l.entries)
    return Dict{String,Any}("format" => DATASET_FORMAT, "version" => l.version, "profile" => dataset_profile(kb.config),
                            "dims" => dataset_dims(kb), "full" => d === nothing,
                            "documents" => d === nothing ? l.entries : d.changed, "removed" => d === nothing ? String[] : d.removed)
end

"""
    wait_dataset(kb, caller, ask, since; timeout = 25) -> Dict

Once `caller`'s listing (see [`dataset_listing`](@ref)) is no longer version `since`, or after
`timeout` seconds: its `version`, and the ids `changed` (new or different) and `removed` since
(`full` when `since` is not known here, and every id listed is in `changed`).
"""
function wait_dataset(kb::KB, caller::Caller, ask::DatasetAsk, since::AbstractString; timeout::Real = 25)
    deadline = time() + timeout
    while true
        epoch = dataset_epoch()
        l = dataset_listing(kb, caller, ask)
        left = deadline - time()
        if l.version != since || left <= 0
            d = l.version == since ? (; changed = Dict{String,Any}[], removed = String[]) : listing_changes(caller, since, l.entries)
            return Dict{String,Any}("version" => l.version, "full" => d === nothing,
                                    "changed" => [e["id"] for e in (d === nothing ? l.entries : d.changed)],
                                    "removed" => d === nothing ? String[] : d.removed)
        end
        wait_dataset_epoch(epoch, left)
    end
end

# ── A document's data ────────────────────────────────────────────────────────────────────────────

"Where documents' exports are kept, each until it changes."
dataset_cache_dir(c::Config) = joinpath(c.data_dir, "dataset-cache")

# A document's exports in the cache: by its id (an old arXiv id's slash made safe) and fingerprint.
cache_stem(id::AbstractString) = replace(id, '/' => '_') * "@"

const DATASET_EXPORT_LOCK = ReentrantLock()

"""
    dataset_document(kb, caller, id) -> (; fingerprint, sha, json, vectors)

Document `id`'s data for `caller`, who may see it, as the dataset carries it (see
[`export_document`](@ref)): the paths of its gzipped JSON and vectors (`nothing` when it has none),
the fingerprint it was exported at and the SHA-256 of its JSON. Exported the first time it is asked
for as it now is, and kept until it changes.
"""
function dataset_document(kb::KB, caller::Caller, id::AbstractString)
    (ismissing(paper_id(kb, id)) || id in unfound_documents(kb, caller)) && not_found("No document $id in the knowledge base")
    fp = fingerprints(kb, [id])[id]
    dir = dataset_cache_dir(kb.config)
    stem = joinpath(dir, cache_stem(id) * fp)
    # The `.sha` file is written last: with it, the rest is there.
    isfile(stem * ".sha") || lock(DATASET_EXPORT_LOCK) do
        isfile(stem * ".sha") && return
        doc, vectors, _ = export_document(kb, id; forget = false)
        json = Vector{UInt8}(JSON.json(doc))
        mkpath(dir)
        for f in readdir(dir)
            startswith(f, cache_stem(id)) && rm(joinpath(dir, f); force = true)
        end
        write(stem * ".json.gz", gzip(json))
        isempty(vectors) || write(stem * ".vec.gz", gzip(vectors))
        write(stem * ".sha", bytes2hex(sha256(json)))
    end
    return (; fingerprint = fp, sha = read(stem * ".sha", String), json = stem * ".json.gz",
              vectors = isfile(stem * ".vec.gz") ? stem * ".vec.gz" : nothing)
end

"""
    dataset_links(kb, caller, ask) -> Vector{Dict}

The links Zemi has read between the documents `caller` is listed (see [`dataset_listing`](@ref)) and
those they may see (see [`document_links`](@ref)).
"""
function dataset_links(kb::KB, caller::Caller, ask::DatasetAsk)
    ids = [e["id"] for e in dataset_listing(kb, caller, ask).entries]
    hidden = unfound_documents(kb, caller)
    return [l for l in document_links(kb, ids) if !(l["to"] in hidden)]
end

"""
    dataset_findings(kb, caller; project = "") -> Vector{Dict}

The findings (see [`export_findings`](@ref)) of project `project`, or of every project `caller` sees.
"""
function dataset_findings(kb::KB, caller::Caller; project::AbstractString = "")
    mine = dataset_projects(kb, caller)
    key = uppercase(strip(project))
    isempty(key) || key in mine || not_found("No project $key")
    return export_findings(kb, isempty(key) ? sort!(collect(mine)) : [key])
end

# ── Routes ───────────────────────────────────────────────────────────────────────────────────────
# A project's hosted hub asks the same of `/.zemi/dataset/…` on its own host, with the secret it shares
# with the knowledge base (see `hosted_response`).

gz_response(path::AbstractString, headers...) =
    HTTP.Response(200, ["Content-Type" => "application/gzip", "Cache-Control" => "no-store", headers...], read(path))

# The documents the caller may see, or those of `?project=`, `?kind=`, `?ids=` and found by `?q=`
# (see `dataset_ask`); with `?since=<version>`, only what changed since.
route!("GET", "/api/dataset") do c
    dataset_manifest(c.kb, c.caller, dataset_ask(c.params); since = get(c.params, "since", ""))
end

# A document's data, gzipped JSON, with the fingerprint it was exported at and its SHA-256.
route!("GET", "/api/dataset/doc/*id") do c
    d = dataset_document(c.kb, c.caller, c[:id])
    gz_response(d.json, "X-Zemi-Fingerprint" => d.fingerprint, "X-Zemi-Sha256" => d.sha)
end

# A document's vectors, gzipped half-precision floats in the order its data lists them.
route!("GET", "/api/dataset/vectors/*id") do c
    d = dataset_document(c.kb, c.caller, c[:id])
    d.vectors === nothing && not_found("$(c[:id]) has no vectors")
    gz_response(d.vectors, "X-Zemi-Fingerprint" => d.fingerprint)
end

route!("GET", "/api/dataset/links") do c
    Dict("links" => dataset_links(c.kb, c.caller, dataset_ask(c.params)))
end

route!("GET", "/api/dataset/findings") do c
    Dict("findings" => dataset_findings(c.kb, c.caller; project = get(c.params, "project", "")))
end

# Held until the listing asked for changes from `?since=<version>`, or 25 seconds.
route!("GET", "/api/dataset/wait"; waits = true) do c
    wait_dataset(c.kb, c.caller, dataset_ask(c.params), get(c.params, "since", ""))
end

"""
    hosted_dataset_response(kb, req, project) -> HTTP.Response

`GET /.zemi/dataset/…` on project `project`'s hub host, from the hub: the dataset routes above, read
as the project's members (see [`dataset_reader`](@ref)).
"""
function hosted_dataset_response(kb::KB, req::HTTP.Request, project::AbstractString)
    target = replace(req.target, r"^/\.zemi/dataset" => "/api/dataset"; count = 1)
    return handle(kb, HTTP.Request("GET", target, req.headers), dataset_reader(project))
end
