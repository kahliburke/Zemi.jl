# Each saved selection belongs to a library member. Replacing it gives it a new ID so
# a result fetched before a change can never write into the new selection.
migration!(42, ["""CREATE TABLE personal_reading_sources (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    source TEXT NOT NULL, selection TEXT NOT NULL, checked TEXT, failed INTEGER NOT NULL DEFAULT 0,
    UNIQUE (user_id, source))"""])

function reading_settings(kb, uid, source)
    rows = query(kb, "SELECT selection, checked, failed FROM personal_reading_sources WHERE user_id = ? AND source = ?", (uid, source))
    isempty(rows) && return (; selection = String[], checked = nothing, failed = false)
    r = only(rows)
    return (; selection = json_list(r.selection), checked = coalesce(r.checked, nothing), failed = r.failed == 1)
end

function save_reading_settings!(kb, uid, source, values, normalize)
    values isa AbstractVector && length(values) <= 16 &&
        all(v -> v isa AbstractString && ncodeunits(v) <= 200, values) || error("Enter up to 16 identifiers")
    selection = normalize(strip.(values))
    lock(feed_lock(uid)) do
        transaction(kb) do
            reading_settings(kb, uid, source).selection == selection && return
            execute!(kb, "DELETE FROM personal_reading_sources WHERE user_id = ? AND source = ?", (uid, source))
            isempty(selection) || execute!(kb, "INSERT INTO personal_reading_sources (user_id, source, selection) VALUES (?, ?, ?)",
                                           (uid, source, JSON.json(selection)))
        end
    end
    return reading_settings(kb, uid, source)
end

# Only counters and already-public changes are reported to the group-wide source job.
function put_personal_items!(run, uid, items, item_key)
    kb, source = run.kb, run.source.name
    child = SourceRun(kb, run.source, run.job; holder = uid)
    try
        for item in items
            cancelled(run) && return false
            run.added + run.changed + child.added + child.changed < run.source.budget.records ||
                spend!(run, "record budget reached")
            key = bytes2hex(sha256("$uid\0$(item_key(item))"))
            date = item.date
            if date === nothing
                existing = scalar(kb, "SELECT happened FROM records WHERE source = ? AND key = ?", (source, key))
                date = coalesce(existing, utc_today())
            end
            put!(child, merge(item, (; key, date)))
        end
        return !cancelled(run)
    finally
        run.added += child.added
        run.changed += child.changed
        run.skipped += child.skipped
        run.dropped += child.dropped
        for id in child.touched
            isequal(scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,)), "open") && push!(run.touched, id)
        end
    end
end

function poll_personal_reading(run, fetch)
    kb, source = run.kb, run.source.name
    rows = query(kb, """SELECT s.* FROM personal_reading_sources s JOIN users u ON u.id = s.user_id
        WHERE s.source = ? AND u.disabled = 0 AND (s.checked IS NULL OR s.checked < ?) ORDER BY s.checked, s.id""",
        (source, iso_ago(Day(1))))
    for row in rows
        cancelled(run) && break
        uid = row.user_id
        "library" in user_permissions(kb, uid) || continue
        items = try
            fetch(kb.config, json_list(row.selection), () -> cancelled(run))
        catch e
            e isa InterruptException && rethrow()
            execute!(kb, "UPDATE personal_reading_sources SET checked = ?, failed = 1 WHERE id = ?", (now_iso(), row.id))
            continue
        end
        lock(feed_lock(uid)) do
            ismissing(scalar(kb, "SELECT id FROM personal_reading_sources WHERE id = ?", (row.id,))) && return
            "library" in user_permissions(kb, uid) || return
            put_personal_items!(run, uid, items, item -> item.key) || return
            execute!(kb, "UPDATE personal_reading_sources SET checked = ?, failed = 0 WHERE id = ?", (now_iso(), row.id))
        end
    end
end

function personal_reading_source!(source; label, about, normalize, fetch)
    record_source!(source; label, about, every = Minute(5), poll = run -> poll_personal_reading(run, fetch),
                   configured = true, summarized = false, api = PLUGIN_API,
                   used = kb -> !ismissing(scalar(kb, "SELECT 1 FROM personal_reading_sources WHERE source = ? LIMIT 1", (source,))))
    route!("POST", "/api/library/reading/$source"; need = "library") do c
        uid = feed_holder(c.caller)
        save_reading_settings!(c.kb, uid, source, get(json_body(c), "selection", nothing), normalize)
    end
end

function reading_item(key, title, authors, date, summary, url; doi = nothing, arxiv = nothing)
    people = first([first(String(a), RECORD_LIMITS.name) for a in authors if !isempty(strip(a))], RECORD_LIMITS.people)
    sections = Pair{String,String}[]
    isempty(summary) || push!(sections, "Abstract" => first(summary, 12000))
    doi === nothing || push!(sections, "DOI" => doi)
    arxiv === nothing || push!(sections, "arXiv" => arxiv)
    isempty(sections) && push!(sections, "Source" => url)
    return (; key, title = first(title, RECORD_LIMITS.title), date, people, sections, url)
end

function openalex_selection(values)
    return unique(map(values) do v
        occursin(r"^[AS][0-9]+$", v) && return v
        orcid = orcid_uri(v)
        orcid === nothing && error("Enter an OpenAlex author ID (A…), source ID (S…), or valid ORCID")
        return orcid
    end)
end

function followed_openalex(c, selection, cancelled; page = openalex_page)
    items = []
    since = Date(now(UTC)) - Day(14)
    for id in selection
        cancelled() && break
        field = startswith(id, "S") ? "primary_location.source.id" : startswith(id, "A") ? "author.id" : "author.orcid"
        params = ["filter" => "$field:$id,from_publication_date:$since", "sort" => "publication_date:desc",
                  "per_page" => "50", "select" => WATCH_WORK_FIELDS]
        for w in page(params; c.contact)["results"]
            url = something(get(w, "id", nothing), "")
            occursin(r"^https://openalex.org/W[0-9]+$", url) && is_paper(w) && !isempty(something(w["title"], "")) || continue
            r = work_record(w)
            ref = openalex_reference(w)
            push!(items, reading_item(url, r.title, r.authors, tryparse(Date, something(w["publication_date"], "")),
                                      something(r.abstract, ""), url; ref.doi, ref.arxiv))
        end
    end
    return unique(i -> i.key, items)
end

personal_reading_source!("openalex-follows"; label = "From a followed author or venue",
    about = "research from a person's OpenAlex follows", normalize = openalex_selection, fetch = followed_openalex)
