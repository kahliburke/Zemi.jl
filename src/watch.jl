# Watching arXiv for new papers the group would want: recent submissions in the watched categories,
# each placed against the focus areas and the library as the landscape places papers, and kept with
# the library papers nearest it, so a reader sees why it was picked.

# A group without focus areas places papers by the library alone: their area and its score are NULL.
migration!(21, ["""CREATE TABLE watch_new (
                       doc_id TEXT PRIMARY KEY,
                       title TEXT NOT NULL,
                       authors TEXT NOT NULL,
                       abstract TEXT NOT NULL,
                       published TEXT NOT NULL,
                       category TEXT NOT NULL,
                       score REAL NOT NULL,
                       area TEXT,
                       area_score REAL,
                       nearest TEXT NOT NULL,
                       found_at TEXT NOT NULL,
                       relevance INTEGER,
                       reason TEXT,
                       judged_by TEXT,
                       taken TEXT,
                       taken_at TEXT)""",
                "INSERT INTO watch_new SELECT * FROM watch",
                "DROP TABLE watch",
                "ALTER TABLE watch_new RENAME TO watch"])

# Each watched paper's embedding by title and abstract, unit length, as `Float32`s: placed again
# against changed focus areas without embedding it again.
migration!(22, ["ALTER TABLE watch ADD COLUMN vector BLOB"])

"""
    watch!(kb; list = list_new_papers, now = now(UTC), progress, cancelled) -> Int

Ask arXiv for the new papers in each of the config's `watch_categories` (`list(category, since,
config)`, by default from OAI-PMH, see [`list_new_papers`](@ref)), and place those posted within
`watch_days` that are neither in the knowledge base nor already watched: embedded by title
and abstract in the landscape layer (see [`landscape_layer`](@ref)), each is scored by its nearest
focus area and by its nearest paper of the library, its score the mean of the two. They are kept in
the `watch` table, and entries older than four times `watch_days` are let go. Those watched already
are placed again first when the group has changed (see [`replace_watched!`](@ref)). Returns how many
new papers were placed.
"""
function watch!(kb::KB; list = (cat, since, c) -> list_new_papers(cat, since, c; patience = WATCH_PATIENCE), now::DateTime = Dates.now(UTC),
                progress = msg -> nothing, cancelled = () -> false)
    c = kb.config
    l = landscape_layer(c)
    since = Date(now) - Day(c.watch_days)
    execute!(kb, "DELETE FROM watch WHERE published < ? AND coalesce(taken, '') <> 'deferred'", (string(Date(now) - Day(4 * c.watch_days)),))
    replace_watched!(kb; progress)
    seen = Set{String}(r.id for r in query(kb, "SELECT doc_id AS id FROM papers UNION SELECT doc_id FROM watch"))
    found = []
    for cat in c.watch_categories
        cancelled() && return 0
        progress("asking arXiv for new papers in $cat")
        for m in list(cat, since, c)
            (m.doc_id in seen || isempty(m.published) || Date(m.published) < since) && continue
            push!(seen, m.doc_id)
            push!(found, m)
        end
    end
    # Asked of every category: checked, whether or not there was anything new.
    checked() = execute!(kb, "INSERT OR REPLACE INTO kv VALUES ('watch_checked_at', ?)", (now_iso(),))
    isempty(found) && (checked(); return 0)
    progress("placing $(length(found)) new papers against the focus areas and the library")
    vectors = watch_vectors(c, l, [(m.title, m.abstract) for m in found])
    areas = focus_vectors(c, l)
    coll = collection_name(c, l)
    # Placed first, then written in one short transaction: the searches are not made holding the lock.
    placed = map(zip(found, vectors)) do (m, u)
        near = [(id = String(split(h.key, ':'; limit = 2)[2]), score = round(h.score; digits = 4))
                for h in vector_search(coll, u; limit = 3)]
        (; m, near, u, place_watched(c, areas, u, isempty(near) ? 0.0 : first(near).score)...)
    end
    transaction(kb) do
        for (; m, near, u, area, fit, score) in placed
            execute!(kb, """INSERT OR REPLACE INTO watch (doc_id, title, authors, abstract, published, category,
                                score, area, area_score, nearest, found_at, vector) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                (m.doc_id, m.title, JSON.json(m.authors), m.abstract, m.published, m.primary_category,
                 score, area, fit, JSON.json(near), now_iso(), vector_blob(u)))
        end
    end
    checked()
    return length(found)
end

"What the watched papers are placed and judged against: the group as agents are told of it (see [`group_brief`](@ref))."
watch_basis(c::Config) = bytes2hex(sha256(group_brief(c)))

"Papers' embeddings by title and abstract in layer `l`, each of unit length."
function watch_vectors(c::Config, l::Layer, papers::AbstractVector)
    prep(title, abstract) = first(l.doc_prefix * "$title\n\n$abstract", l.max_chars)
    vs = reduce(vcat, (embed(c, l, [prep(p...) for p in batch]) for batch in Iterators.partition(papers, 32)); init = Vector{Float64}[])
    return [Float64.(v) ./ max(norm(v), eps()) for v in vs]
end

"The focus areas' embeddings in layer `l` as unit columns; `nothing` when the group has none."
focus_vectors(c::Config, l::Layer) = isempty(c.group.focus_areas) ? nothing :
    unit_columns(reduce(hcat, [Float64.(query_vector(c, l, f.description)) for f in c.group.focus_areas]))

"""
A watched paper's place, from its unit embedding `u` and the score of its nearest library paper:
`(; area, fit, score)`, its nearest focus area and how near, and its score, the mean of the two
nearnesses. Without focus areas a paper is placed by the library alone, its area `missing`.
"""
function place_watched(c::Config, areas, u::AbstractVector, library::Real)
    areas === nothing && return (; area = missing, fit = missing, score = round(library; digits = 4))
    f = areas' * u
    a = argmax(f)
    fit = round(f[a]; digits = 4)
    return (; area = c.group.focus_areas[a].name, fit, score = round((fit + library) / 2; digits = 4))
end

vector_blob(u::AbstractVector) = collect(reinterpret(UInt8, Float32.(u)))
blob_vector(b::AbstractVector{UInt8}) = Float64.(reinterpret(Float32, b))

"""
    note_watch_basis!(kb)

Record the group as it is now as what the watched papers were placed and judged against, where no
basis is recorded yet (see [`replace_watched!`](@ref)): before a change to the group, so the change
is seen as one.
"""
note_watch_basis!(kb::KB) = execute!(kb, "INSERT OR IGNORE INTO kv VALUES ('watch_basis', ?)", (watch_basis(kb.config),))

"""
    replace_watched!(kb; progress) -> Int

When the group has changed since the watched papers were placed and judged (see [`watch_basis`](@ref)),
place those not in the knowledge base again against its focus areas, from their stored embeddings (embedding any
stored without one), and clear their ratings for the judge to rate them again (see
[`judge_watched!`](@ref)). A knowledge base that recorded no basis yet takes the group as it is now
as what its papers were judged against. Returns how many were placed again.
"""
function replace_watched!(kb::KB; progress = msg -> nothing)
    c = kb.config
    basis = watch_basis(c)
    stored = scalar(kb, "SELECT value FROM kv WHERE key = 'watch_basis'")
    record() = execute!(kb, "INSERT OR REPLACE INTO kv VALUES ('watch_basis', ?)", (basis,))
    ismissing(stored) && (record(); return 0)
    stored == basis && return 0
    rows = query(kb, """SELECT doc_id, title, abstract, nearest, vector FROM watch
                        WHERE taken IS NULL AND doc_id NOT IN (SELECT doc_id FROM papers)""")
    isempty(rows) && (record(); return 0)
    progress("placing the $(length(rows)) watched papers again for the group as it is now")
    l = landscape_layer(c)
    areas = focus_vectors(c, l)
    vectors = Dict(r.doc_id => blob_vector(r.vector) for r in rows if !ismissing(r.vector))
    if areas !== nothing
        bare = [r for r in rows if !haskey(vectors, r.doc_id)]
        for (r, u) in zip(bare, watch_vectors(c, l, [(r.title, r.abstract) for r in bare]))
            vectors[r.doc_id] = u
        end
    end
    placed = map(rows) do r
        near = JSON.parse(r.nearest)
        library = isempty(near) ? 0.0 : Float64(first(near)["score"])
        u = get(vectors, r.doc_id, nothing)
        (; id = r.doc_id, u, (u === nothing ? place_watched(c, nothing, Float64[], library) : place_watched(c, areas, u, library))...)
    end
    transaction(kb) do
        for (; id, u, area, fit, score) in placed
            execute!(kb, """UPDATE watch SET area = ?, area_score = ?, score = ?, vector = ?, relevance = NULL, reason = NULL,
                                judged_by = NULL WHERE doc_id = ?""", (area, fit, score, u === nothing ? missing : vector_blob(u), id))
        end
        record()
    end
    return length(placed)
end

"""
    fill_from_watch!(kb, ids = nothing) -> Int

Give papers without their arXiv record yet (of `ids`, or all) the title, authors, abstract, date and
category the watch found them with, where they lack them, so a paper is never known by its id alone
while arXiv is asked. The record, once fetched, replaces them. Returns the number of papers filled.
"""
function fill_from_watch!(kb::KB, ids::Union{AbstractVector{<:AbstractString},Nothing} = nothing)
    ids !== nothing && isempty(ids) && return 0
    w(col) = "(SELECT nullif(w.$col, '') FROM watch w WHERE w.doc_id = papers.doc_id)"
    only_these = ids === nothing ? "" : "AND doc_id IN ($(join(fill("?", length(ids)), ", ")))"
    sql = """
        UPDATE papers SET title = coalesce(title, $(w("title"))), abstract = coalesce(nullif(abstract, ''), $(w("abstract"))),
                          authors = coalesce(authors, $(w("authors"))), published = coalesce(published, $(w("published"))),
                          primary_category = coalesce(primary_category, $(w("category")))
        WHERE metadata_at IS NULL AND (title IS NULL OR coalesce(abstract, '') = '')
          AND doc_id IN (SELECT doc_id FROM watch) $only_these"""
    return lock(kb.lock) do
        DBInterface.close!(DBInterface.execute(kb.db, sql, ids === nothing ? () : Tuple(ids)))
        c = DBInterface.execute(kb.db, "SELECT changes() AS n")
        n = Int(first(c).n)
        DBInterface.close!(c)
        n
    end
end

# One small counter per UTC date and source. Write before checking so competing
# connections cannot both reserve the last slot. Only this ISO week's rows survive.
function reserve_watch_read!(kb, source; day = Date(now(UTC)))
    monday = day - Day(dayofweek(day) - 1)
    prefix = "watch_reads/"
    key = "$prefix$day/$source"
    return transaction(kb) do
        execute!(kb, "DELETE FROM kv WHERE key >= ? AND key < ?", (prefix, prefix * string(monday)))
        counts = query(kb, """SELECT key, CAST(value AS INTEGER) AS n FROM kv
                              WHERE key >= ? AND key < ?""", (prefix * string(monday), prefix * string(day + Day(1))))
        c = kb.config
        today = sum((r.n for r in counts if startswith(r.key, "$prefix$day/")); init = 0)
        week = sum((r.n for r in counts); init = 0)
        (c.watch_daily_reads >= 0 && today >= c.watch_daily_reads) && return false
        (c.watch_weekly_reads >= 0 && week >= c.watch_weekly_reads) && return false
        execute!(kb, """INSERT INTO kv VALUES (?, '1') ON CONFLICT(key)
                        DO UPDATE SET value = CAST(value AS INTEGER) + 1""", (key,))
        return true
    end
end

function read_watched!(kb, ids, step, cancelled)
    results = ingest!(kb, ids; progress = step, cancelled, source = "watch")
    isempty(results) && return false
    r = only(results)
    r.ok || error("Reading $(r.id) failed: $(r.error)")
    return true
end

"""
    take_watched!(kb; progress, cancelled, read_in_full, record) -> (; read, recorded)

Take the judged watched papers into the knowledge base by their rating: those rated at least
`watch_read_from` read in full (see [`ingest!`](@ref)) one by one, until `cancelled()` leaves the
rest to the next watch, and those rated at least `watch_record_from` recorded (the arXiv record
fetched, the title and abstract embedded, see [`embed_records!`](@ref)).
Each arrives as "added from the arXiv watch", with its rating and the judge's sentence. Where papers
cannot be read here they are recorded instead. Returns the ids taken each way. `read_in_full(ids, progress)`
and `record(ids)` do the reading and recording (stand-ins in tests, which reach no arXiv).
"""
function take_watched!(kb::KB; progress = msg -> nothing, cancelled = () -> false,
                       read_in_full = (ids, step) -> read_watched!(kb, ids, step, cancelled),
                       today = () -> Date(now(UTC)),
                       record = ids -> (refresh_metadata!(kb, ids);
                                        isempty(cannot_run(kb, "embed", ids)) && embed_records!(kb, ids; progress, cancelled)))
    c = kb.config
    rows = query(kb, """SELECT doc_id AS id, relevance, coalesce(reason, '') AS reason, taken FROM watch
                        WHERE relevance IS NOT NULL AND ((taken IS NULL AND doc_id NOT IN (SELECT doc_id FROM papers))
                            OR (taken = 'deferred' AND doc_id IN (SELECT doc_id FROM papers WHERE access = 'open')))
                          AND doc_id NOT IN (SELECT doc_id FROM dropped WHERE restored_at IS NULL)
                        ORDER BY relevance DESC, score DESC, found_at, doc_id""")
    read = [String(r.id) for r in rows if r.relevance >= c.watch_read_from]
    recorded = [String(r.id) for r in rows if c.watch_record_from <= r.relevance < c.watch_read_from]
    if !isempty(read) && !isempty(cannot_run(kb, "ingest", read))
        newly_recorded = [r.id for r in rows if r.id in read && ismissing(r.taken)]
        recorded, read = [newly_recorded; recorded], String[]
    end
    why = Dict(String(r.id) => "$(RELEVANCE[r.relevance+1]): $(r.reason)" for r in rows)
    at = now_iso()                                   # one pass's papers taken together, listed by their rating
    function arrived!(ids, how)
        transaction(kb) do
            add_papers!(kb, ids; source = "watch")
            for id in ids
                execute!(kb, "UPDATE mentions SET message = ? WHERE paper_id = ? AND source = 'watch'", (why[id], paper_id(kb, id)))
                execute!(kb, "UPDATE watch SET taken = ?, taken_at = ? WHERE doc_id = ?", (how, at, id))
            end
        end
    end
    if !isempty(recorded)
        progress("recording $(length(recorded)) new paper(s)")
        arrived!(recorded, "recorded")
        record(recorded)
    end
    # One at a time, so that a cancelled watch leaves the rest to be taken by the next.
    deferred = Set(r.id for r in rows if isequal(r.taken, "deferred"))
    done = String[]
    for (i, id) in enumerate(read)
        cancelled() && break
        id in deferred || arrived!([id], "deferred")
        if !reserve_watch_read!(kb, "watch"; day = today())
            if !(id in deferred)
                record([id])
                push!(recorded, id)
            end
            continue
        end
        read_in_full([id], m -> progress("reading new paper $i of $(length(read)) in full: $m")) === false && break
        execute!(kb, "UPDATE watch SET taken = 'read', taken_at = ? WHERE doc_id = ?", (at, id))
        push!(done, id)
    end
    return (; read = done, recorded)
end

"""
    watch_taken(kb) -> Vector{NamedTuple}

The watched papers taken into the knowledge base and still in it, latest first: `(; id, title,
relevance, reason, taken, taken_at, read)`, `taken` how ("read" or "recorded") and `read` whether it
is read in full now.
"""
watch_taken(kb::KB) =
    [(; id = String(r.id), title = String(coalesce(r.title, r.id)), relevance = Int(r.relevance), reason = coalesce(r.reason, ""),
        taken = String(r.taken), taken_at = String(r.taken_at), read = r.read == 1)
     for r in query(kb, """SELECT w.doc_id AS id, coalesce(p.title, w.title) AS title, w.relevance, w.reason, w.taken, w.taken_at,
                                  EXISTS (SELECT 1 FROM parses x WHERE x.paper_id = p.id) AS read
                           FROM watch w JOIN papers p ON p.doc_id = w.doc_id WHERE w.taken IS NOT NULL
                           ORDER BY w.taken_at DESC, w.relevance DESC""")]

"The watched papers taken in, as the New on arXiv page lists them (see [`watch_taken`](@ref))."
watch_taken_json(kb::KB) = [Dict("id" => t.id, "slug" => page_slug(t.id), "title" => t.title, "relevance" => t.relevance,
                                 "reason" => t.reason, "taken" => t.taken, "taken_at" => t.taken_at, "read" => t.read)
                            for t in watch_taken(kb)]

"""
    watched(kb) -> Vector{NamedTuple}

The watched papers not in the knowledge base, best placed first: `(; id, title, authors, abstract,
published, category, score, area, area_score, nearest, relevance, reason)`, `nearest` the library
papers nearest each (`(; id, title, score)`), `area` and `area_score` `missing` where the group has
no focus areas, `relevance` the judge's 0–3 (`missing` until judged).
"""
function watched(kb::KB)
    rows = query(kb, """SELECT * FROM watch WHERE doc_id NOT IN (SELECT doc_id FROM papers) ORDER BY score DESC""")
    titles = Dict(r.id => coalesce(r.title, r.id) for r in query(kb, "SELECT doc_id AS id, title FROM papers"))
    return map(rows) do r
        near = [(id = String(n["id"]), title = get(titles, n["id"], n["id"]), score = Float64(n["score"]))
                for n in JSON.parse(r.nearest)]
        (; id = r.doc_id, r.title, authors = json_list(r.authors), r.abstract, r.published, r.category,
           r.score, r.area, r.area_score, nearest = near, relevance = r.relevance, reason = coalesce(r.reason, ""))
    end
end

"The watched papers as the site's list shows them (see [`watched`](@ref))."
watch_json(kb::KB) = [Dict("id" => w.id, "title" => w.title, "authors" => first(w.authors, 6), "abstract" => w.abstract,
                           "published" => w.published, "category" => w.category, "score" => w.score, "area" => coalesce(w.area, nothing),
                           "area_score" => coalesce(w.area_score, nothing), "relevance" => coalesce(w.relevance, nothing), "reason" => w.reason,
                           "nearest" => [Dict("id" => n.id, "slug" => page_slug(n.id), "title" => n.title, "score" => n.score)
                                         for n in w.nearest])
                      for w in watched(kb)]

"""
    watch_regrouped!(kb) -> Union{Job,Nothing}

A watch job (see [`start_watch`](@ref)) when the group has changed since the watched papers were
placed and judged, to place and judge them again (see [`replace_watched!`](@ref)), where they can be
embedded here; `nothing` otherwise.
"""
function watch_regrouped!(kb::KB)
    stored = scalar(kb, "SELECT value FROM kv WHERE key = 'watch_basis'")
    (ismissing(stored) || stored == watch_basis(kb.config)) && return nothing
    ismissing(scalar(kb, "SELECT 1 FROM watch WHERE taken IS NULL AND doc_id NOT IN (SELECT doc_id FROM papers) LIMIT 1")) && return nothing
    isempty(cannot_run(kb, "embed", String[])) || return nothing
    return start_watch(kb)
end

"""
    start_watch(kb) -> Job

Run [`watch!`](@ref) as a background job, or return the watch job already running.
"""
function start_watch(kb::KB)
    running = filter(j -> j.status == :running && j.name == "watch arXiv", list_jobs())
    isempty(running) || return first(running)
    # The papers it reads or records, and the watch's own page, change the site.
    return start_job("watch arXiv"; changes = changes_stamp(kb.config)) do job
        n = watch!(kb; progress = m -> report!(job, m), cancelled = () -> cancelled(job))
        # Every new paper is judged and taken in by its rating, and today gets its paper, where the judge can run here.
        judged, taken = 0, (; read = String[], recorded = String[])
        if isempty(cannot_run(kb, "classify", String[]))
            report!(job, "judging the new papers")
            judged = judge_watched!(kb)
            taken = take_watched!(kb; progress = m -> report!(job, m), cancelled = () -> cancelled(job))
            ismissing(scalar(kb, "SELECT 1 FROM daily WHERE day = ?", (utc_today(),))) && start_daily(kb; automatic = true)
        end
        "$n new paper(s) placed from $(join(kb.config.watch_categories, ", ")); $judged judged; " *
        "$(length(taken.read)) read in full and $(length(taken.recorded)) recorded."
    end
end

"How long the watch waits out arXiv being too busy to answer, in seconds (see [`arxiv_get`](@ref))."
const WATCH_PATIENCE = 900

"How soon a watch check that failed is tried again, in seconds."
const WATCH_RETRY = 1800

"""
    start_watch!(kb) -> Union{Task,Nothing}

`zemi`'s timer: every `watch_hours`, a [`start_watch`](@ref) job, the first once that long has
passed since the last check, so restarting `zemi` does not check again early; a check that fails is
tried again after [`WATCH_RETRY`](@ref). Nothing when `watch_hours` is 0, or where papers cannot be
embedded.
"""
function start_watch!(kb::KB)
    c = kb.config
    (c.watch_hours > 0 && !isempty(c.watch_categories)) || return nothing
    period = c.watch_hours * 3600
    return Threads.@spawn while !STOPPING[]
        try
            last = scalar(kb, "SELECT value FROM kv WHERE key = 'watch_checked_at'")
            since = ismissing(last) ? Inf : seconds_since(last)
            if since < period
                pause(max(60.0, period - since))
                continue
            end
            if !isempty(cannot_run(kb, "embed", String[]))
                @info "Not watching arXiv here: papers cannot be embedded on this machine"
                pause(period)
                continue
            end
            # A check that fails leaves the time of the last one; it is tried again soon, not a period later.
            job = start_watch(kb)
            while job.finished === nothing && !STOPPING[]
                sleep(10)
            end
            job.status == :done || pause(min(WATCH_RETRY, period))
        catch e
            (e isa InterruptException || STOPPING[]) && break
            @warn "Watching arXiv failed; trying again later" exception = e
            pause(period)
        end
    end
end
